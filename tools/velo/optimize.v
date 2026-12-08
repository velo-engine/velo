module main

import os
import hash.fnv1a

// Image optimization of the shipped assets (see pngopt.v). `velo build` ships an optimized copy of every PNG
// (the files of assets/ are not touched); the copies are cached in build/.cache/png/, by content, so a build
// only optimizes the images that changed. `velo optimize` rewrites the PNGs of the project itself.
//
// velo.toml:
//   [build]
//   optimize_png = true     # false: ship the PNGs as they are
//   png_lossy = true        # false: lossless only (pixels stay exactly the same)
//   png_min_psnr = 40.0     # quality bar of the lossy palette, in dB; higher keeps more detail (45 ≈ invisible)

const png_cache_version = 'v1'

struct AssetOptimizer {
	enabled bool
	opts    PngOptions
	cache   string
mut:
	files   int // PNGs looked at
	smaller int // PNGs shipped optimized
	lossy   int // ... of which with a palette (newly optimized only; cached ones are not counted)
	before  i64
	after   i64
}

fn new_asset_optimizer(p Project, enabled bool) AssetOptimizer {
	return AssetOptimizer{
		enabled: enabled && p.optimize_png
		opts:    PngOptions{
			lossy:    p.png_lossy
			min_psnr: p.png_min_psnr
		}
		cache:   os.join_path(p.dir, 'build', '.cache', 'png')
	}
}

// shipped returns the file to ship for `src`: its optimized copy when that is smaller, otherwise `src`.
fn (mut a AssetOptimizer) shipped(src string) string {
	if !a.enabled || !src.to_lower().ends_with('.png') {
		return src
	}
	data := os.read_bytes(src) or { return src }
	a.files++
	a.before += data.len
	key := '${fnv1a.sum64(data).hex()}-${data.len}-${a.opts.key()}-${png_cache_version}'
	hit := os.join_path(a.cache, key + '.png')
	none_marker := os.join_path(a.cache, key + '.none')
	if os.is_file(hit) {
		a.smaller++
		a.after += os.file_size(hit)
		return hit
	}
	if os.is_file(none_marker) {
		a.after += data.len
		return src
	}
	os.mkdir_all(a.cache) or { fail(err.msg()) }
	res := optimize_png(data, a.opts) or {
		warn('${src}: not optimized (${err})')
		PngResult{}
	}
	if res.data.len == 0 {
		os.write_file(none_marker, '') or {}
		a.after += data.len
		return src
	}
	// write then rename, so an interrupted build never leaves a broken cache entry
	tmp := hit + '.tmp'
	os.write_file_array(tmp, res.data) or { fail(err.msg()) }
	os.mv(tmp, hit) or { fail(err.msg()) }
	a.smaller++
	if res.lossy {
		a.lossy++
	}
	a.after += res.data.len
	return hit
}

// optimize_in_place replaces a generated PNG (an atlas page) by its optimized copy.
fn (mut a AssetOptimizer) optimize_in_place(path string) {
	opt := a.shipped(path)
	if opt != path {
		os.cp(opt, path) or { fail('copy ${opt}: ${err}') }
	}
}

fn (a AssetOptimizer) report() {
	if !a.enabled || a.files == 0 {
		return
	}
	saved := a.before - a.after
	pct := if a.before > 0 { f64(saved) * 100.0 / f64(a.before) } else { 0.0 }
	lossy := if a.lossy > 0 { ', ${a.lossy} newly with a 256-color palette' } else { '' }
	step('PNG: ${a.smaller}/${a.files} files optimized${lossy}: ${human_size(a.before)} -> ${human_size(a.after)} (-${pct:.1f}%)')
}

fn human_size(b i64) string {
	if b >= 1024 * 1024 {
		return '${f64(b) / (1024.0 * 1024.0):.2f} MB'
	}
	if b >= 1024 {
		return '${f64(b) / 1024.0:.1f} KB'
	}
	return '${b} B'
}

// skip_optimize_path: hidden folders, the assets/library/ cache, and build output (a build/ folder that is not
// inside an assets/ folder: `velo optimize examples` must not rewrite examples/*/build/). `rel` is the path of a
// file found in the folder `root`.
fn skip_optimize_path(root string, rel string) bool {
	mut prev := os.file_name(os.real_path(root))
	mut in_assets := prev == 'assets'
	for part in rel.split('/').filter(it != '') {
		if part.starts_with('.') || (part == 'library' && prev == 'assets')
			|| (part == 'build' && !in_assets) {
			return true
		}
		if part == 'assets' {
			in_assets = true
		}
		prev = part
	}
	return false
}

// optimize_cmd: `velo optimize [paths...] [--lossless] [--min-psnr N] [--dry-run]` — rewrites PNG files in place
// when the optimized file is smaller. Paths are files or folders (searched recursively); none means the assets/
// of the project in the current folder. Hidden folders and the assets/library/ cache are skipped.
fn optimize_cmd(args []string) int {
	mut opts := PngOptions{}
	mut dry := false
	mut paths := []string{}
	mut psnr_set := false
	mut lossless_set := false
	mut i := 0
	for i < args.len {
		a := args[i]
		match a {
			'--lossless' {
				opts = PngOptions{
					...opts
					lossy: false
				}
				lossless_set = true
			}
			'--dry-run', '-n' {
				dry = true
			}
			'--min-psnr' {
				if i + 1 >= args.len {
					fail('--min-psnr needs a value in dB, e.g. 42')
				}
				v := args[i + 1].f64()
				if v < 20 || v > 99 {
					fail('--min-psnr must be between 20 and 99 (got "${args[i + 1]}")')
				}
				opts = PngOptions{
					...opts
					min_psnr: v
				}
				psnr_set = true
				i++
			}
			else {
				if a.starts_with('-') {
					fail('unknown option "${a}" for velo optimize')
				}
				paths << a
			}
		}

		i++
	}
	if paths.len == 0 {
		if !os.is_dir('assets') {
			fail('no assets/ here: run velo optimize in a project folder, or give files/folders')
		}
		paths << 'assets'
	}
	// the project's settings apply unless the command line says otherwise
	if os.is_file('velo.toml') && os.is_dir('assets') {
		p := load_project('.')
		if !lossless_set {
			opts = PngOptions{
				...opts
				lossy: p.png_lossy
			}
		}
		if !psnr_set {
			opts = PngOptions{
				...opts
				min_psnr: p.png_min_psnr
			}
		}
	}
	mut files := []string{}
	for p in paths {
		if os.is_dir(p) {
			for f in os.walk_ext(p, '') {
				rel := f.all_after(p).replace('\\', '/')
				if f.to_lower().ends_with('.png') && !skip_optimize_path(p, rel) {
					files << f
				}
			}
		} else if os.is_file(p) {
			files << p
		} else {
			fail('"${p}" not found')
		}
	}
	files.sort()
	mode := if opts.lossy {
		'lossless, or a 256-color palette at >= ${opts.min_psnr:.1f} dB'
	} else {
		'lossless only'
	}
	step('optimizing ${files.len} PNG files (${mode})${if dry { ', dry run' } else { '' }}')
	mut before := i64(0)
	mut after := i64(0)
	mut changed := 0
	for f in files {
		data := os.read_bytes(f) or {
			warn('${f}: ${err}')
			continue
		}
		before += data.len
		res := optimize_png(data, opts) or {
			warn('${f}: not optimized (${err})')
			after += data.len
			continue
		}
		if res.data.len == 0 {
			after += data.len
			continue
		}
		after += res.data.len
		changed++
		pct := f64(data.len - res.data.len) * 100.0 / f64(data.len)
		how := if res.lossy { 'palette, ${res.psnr:.1f} dB' } else { 'lossless' }
		println('  ${f}: ${human_size(data.len)} -> ${human_size(res.data.len)} (-${pct:.1f}%, ${how})')
		if !dry {
			tmp := f + '.velo-tmp'
			os.write_file_array(tmp, res.data) or { fail(err.msg()) }
			os.mv(tmp, f) or { fail(err.msg()) }
		}
	}
	pct := if before > 0 { f64(before - after) * 100.0 / f64(before) } else { 0.0 }
	verb := if dry { 'would shrink' } else { 'shrank' }
	step('${verb} ${changed}/${files.len} files: ${human_size(before)} -> ${human_size(after)} (-${pct:.1f}%)')
	return 0
}

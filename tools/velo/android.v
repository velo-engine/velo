module main

import os
import hash.fnv1a
import zztkm.vdotenv

// Android builds are compiled and packaged by vab (https://github.com/vlang/vab), V's Android tool:
// it cross-compiles for every ABI with the NDK, then packages, signs and deploys the APK/AAB.
// velo adds the game settings from velo.toml, the module path for `import velo.*`, and velo_assets.txt:
// the list of files that app.new copies out of the APK on first launch (see app/platform.v).

fn find_vab() string {
	if path := os.find_abs_path_of_executable('vab') {
		return path
	}
	src := os.join_path(os.vmodules_dir(), 'vab')
	exe := os.join_path(src, 'vab')
	if os.is_file(exe) {
		return exe
	}
	if os.is_file(os.join_path(src, 'vab.v')) {
		step('building vab')
		must(vexe(), ['-prod', src, '-o', exe])
		return exe
	}
	fail('vab is not installed. Install it with:\n  v install vab && v -prod ~/.vmodules/vab\nthen check the Android setup with `velo doctor`')
}

const vactivity_template = 'package io.v.android;

import android.app.NativeActivity;
import android.os.Build;
import android.os.Bundle;
import android.view.View;
import android.view.Window;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;

public class VActivity extends NativeActivity {
	static { System.loadLibrary("v"); }
	private static VActivity thiz;

	public VActivity() { thiz = this; }
	public static VActivity getVActivity() {
		return thiz;
	}

	@Override
	protected void onCreate(Bundle savedInstanceState) {
		super.onCreate(savedInstanceState);
		hideSystemUI();
	}

	@Override
	protected void onResume() {
		super.onResume();
		hideSystemUI();
	}

	@Override
	public void onWindowFocusChanged(boolean hasFocus) {
		super.onWindowFocusChanged(hasFocus);
		if (hasFocus) {
			hideSystemUI();
		}
	}

	public void hideSystemUI() {
		Window window = getWindow();
		if (window == null) return;

		if (Build.VERSION.SDK_INT >= 28) {
			WindowManager.LayoutParams lp = window.getAttributes();
			lp.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
			window.setAttributes(lp);
		}

		if (Build.VERSION.SDK_INT >= 30) {
			window.setDecorFitsSystemWindows(false);
			WindowInsetsController controller = window.getInsetsController();
			if (controller != null) {
				controller.hide(WindowInsets.Type.navigationBars() | WindowInsets.Type.statusBars());
				controller.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
			}
		}

		View decorView = window.getDecorView();
		if (decorView != null) {
			decorView.setSystemUiVisibility(
				View.SYSTEM_UI_FLAG_LAYOUT_STABLE
				| View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
				| View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
				| View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
				| View.SYSTEM_UI_FLAG_FULLSCREEN
				| View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
			);
		}
	}
}
'

fn ensure_vactivity(vab_exe string) {
	vab_dir := os.dir(vab_exe)
	candidates := [
		os.join_path(vab_dir, 'platforms', 'android', 'src', 'io', 'v', 'android', 'VActivity.java'),
		os.join_path(os.vmodules_dir(), 'vab', 'platforms', 'android', 'src', 'io', 'v', 'android',
			'VActivity.java'),
	]
	for path in candidates {
		if os.is_file(path) {
			src := os.read_file(path) or { continue }
			if src != vactivity_template {
				os.write_file(path, vactivity_template) or {}
			}
		}
	}
}

// ensure_screen_orientation sets android:screenOrientation on the VActivity in vab's base AndroidManifest.xml from
// app.orientation in velo.toml (landscape | portrait | any), so Android locks the game like iOS does. vab copies that
// file into every package it builds, so it is rewritten before each build; "any" keeps the device's choice
// (unspecified), the value the manifest had before.
fn ensure_screen_orientation(vab_exe string, orientation string) {
	screen := match orientation {
		'portrait' { 'portrait' }
		'landscape' { 'landscape' }
		else { 'unspecified' }
	}
	vab_dir := os.dir(vab_exe)
	candidates := [
		os.join_path(vab_dir, 'platforms', 'android', 'AndroidManifest.xml'),
		os.join_path(os.vmodules_dir(), 'vab', 'platforms', 'android', 'AndroidManifest.xml'),
	]
	activity := '<activity android:name="io.v.android.VActivity"'
	for path in candidates {
		if !os.is_file(path) {
			continue
		}
		src := os.read_file(path) or { continue }
		mut lines := src.split_into_lines()
		for i, line in lines {
			if line.contains(activity) {
				// drop any screenOrientation a previous build wrote, then set the one for this project
				head := line.all_before(' android:screenOrientation=')
				lines[i] = head.replace(activity, '${activity} android:screenOrientation="${screen}"')
			}
		}
		out := lines.join('\n') + if src.ends_with('\n') { '\n' } else { '' }
		if out != src {
			os.write_file(path, out) or { fail('cannot write ${path}: ${err}') }
		}
	}
}

// ensure_back_key keeps Android delivering Back as a key press. Apps targeting API 33+ otherwise get the
// predictive-back callback (on by default from Android 16), which finishes a NativeActivity without the game
// seeing anything.
fn ensure_back_key(vab_exe string) {
	vab_dir := os.dir(vab_exe)
	candidates := [
		os.join_path(vab_dir, 'platforms', 'android', 'AndroidManifest.xml'),
		os.join_path(os.vmodules_dir(), 'vab', 'platforms', 'android', 'AndroidManifest.xml'),
	]
	attr := 'android:enableOnBackInvokedCallback="false"'
	for path in candidates {
		if !os.is_file(path) {
			continue
		}
		src := os.read_file(path) or { continue }
		if !src.contains(attr) {
			os.write_file(path, src.replace('<application\n', '<application\n\t\t${attr}\n')) or {
				fail('cannot write ${path}: ${err}')
			}
		}
	}
}

// ensure_java_home points JAVA_HOME at a JDK for vab (keytool, jarsigner, ...), falling back to the one bundled
// with Android Studio. vab runs the JDK tools through a shell without quoting, so a path with spaces (like
// "Android Studio.app") is replaced by a space-free symlink in the user cache directory.
fn ensure_java_home() {
	mut jdk := os.getenv('JAVA_HOME')
	if jdk == '' {
		for dir in ['/Applications/Android Studio.app/Contents/jbr/Contents/Home',
			os.join_path(os.home_dir(), 'Applications', 'Android Studio.app', 'Contents', 'jbr',
				'Contents', 'Home'),
			'/opt/android-studio/jbr', os.join_path(os.home_dir(), 'android-studio', 'jbr')] {
			if os.is_dir(dir) {
				jdk = dir
				break
			}
		}
	}
	if jdk.contains(' ') {
		link := os.join_path(os.cache_dir(), 'velo', 'jdk')
		if os.real_path(link) != os.real_path(jdk) {
			os.mkdir_all(os.dir(link)) or {}
			os.rm(link) or {}
			os.symlink(jdk, link) or {}
		}
		if !link.contains(' ') && os.is_dir(link) {
			jdk = link
		}
	}
	if jdk != '' {
		os.setenv('JAVA_HOME', jdk, true)
		// vab takes javac/keytool from PATH first
		os.setenv('PATH', os.join_path(jdk, 'bin') + os.path_delimiter + os.getenv('PATH'), true)
	}
}

// load_android_env reads <project>/.env (variables already set in the shell win) for vab's settings such as
// AAPT2, and maps the documented VAB_KS_PASS / VAB_KS_ALIAS_PASS to the KEYSTORE_PASSWORD /
// KEYSTORE_ALIAS_PASSWORD names that vab reads. Keep the file out of version control: it holds passwords.
fn load_android_env(p Project) {
	env_file := os.join_path(p.dir, '.env')
	if os.is_file(env_file) {
		vdotenv.load(env_file) or { fail('cannot read ${env_file}: ${err.msg()}') }
	}
	for from, to in {
		'VAB_KS_PASS':       'KEYSTORE_PASSWORD'
		'VAB_KS_ALIAS_PASS': 'KEYSTORE_ALIAS_PASSWORD'
	} {
		if os.getenv(from) != '' && os.getenv(to) == '' {
			os.setenv(to, os.getenv(from), true)
		}
	}
}

// v_mod_dependencies lists the module names in the `dependencies: [...]` field of the project's v.mod.
fn v_mod_dependencies(p Project) []string {
	text := os.read_file(os.join_path(p.dir, 'v.mod')) or { return [] }
	start := text.index('dependencies') or { return [] }
	open := text.index_after('[', start) or { return [] }
	close := text.index_after(']', open) or { return [] }
	mut deps := []string{}
	for part in text[open + 1..close].split(',') {
		name := part.trim_space().trim('\'"').trim_space()
		if name != '' {
			deps << name
		}
	}
	return deps
}

// install_module_android_glue runs `tools/install.py android --project <game>` of every v.mod dependency
// that ships one, before each Android build. These scripts copy the module's Java bridge and manifest
// entries into android/deps, which other modules' dependency scripts (AdMob's fetch_deps.py) wipe and
// rebuild: without this, a missing bridge builds fine and only fails silently at run time.
// The scripts are idempotent; a failing one stops the build with its own message.
fn install_module_android_glue(p Project) {
	deps := v_mod_dependencies(p)
	if deps.len == 0 {
		return
	}
	python := os.find_abs_path_of_executable('python3') or { '' }
	for name in deps {
		script := os.join_path(os.vmodules_dir(), name, 'tools', 'install.py')
		if !os.is_file(script) {
			continue
		}
		if python == '' {
			fail('python3 not found: it is needed to run ${script}')
		}
		step('installing the Android glue of module ${name}')
		code := run(python, [script, 'android', '--project', p.dir])
		if code != 0 {
			fail('${script} failed (exit code ${code}); fix the problem above, then build again')
		}
	}
}

fn build_android(home string, p Project, o MobileOptions) {
	vab := find_vab()
	ensure_vactivity(vab)
	ensure_screen_orientation(vab, p.orientation)
	ensure_back_key(vab)
	load_android_env(p)
	ensure_java_home()
	mut opt := new_asset_optimizer(p, o.optimize)
	gen := prepare_mobile_build(home, p, mut opt)
	install_module_android_glue(p)

	build_dir := p.build_dir('android')
	extra := os.join_path(build_dir, 'apk_assets')
	os.rmdir_all(extra) or {}
	os.mkdir_all(extra) or { fail(err.msg()) }
	// vab packages the assets/ folder of its working directory. With optimized PNGs that is a staged copy of the
	// packaged assets (build/android/stage/assets/), otherwise the project's own folder.
	mut workdir := p.dir
	stage := os.join_path(build_dir, 'stage')
	os.rmdir_all(stage) or {}
	if opt.enabled {
		workdir = stage
	}
	mut manifest := []string{}
	for rel in packaged_assets(p) {
		src := opt.shipped(os.join_path(p.assets_dir(), rel))
		if opt.enabled {
			dst := os.join_path(stage, 'assets', rel)
			os.mkdir_all(os.dir(dst)) or { fail(err.msg()) }
			os.cp(src, dst) or { fail('copy ${rel}: ${err}') }
		}
		// the hash makes the manifest (and so the app's re-extraction check) change whenever any file does
		data := os.read_bytes(src) or { fail(err.msg()) }
		manifest << '${data.len} ${fnv1a.sum64(data).hex()} ${rel}'
	}
	opt.report()
	// the texture atlases are not in the project's assets/: they go into the APK from the extra folder
	copy_gen_files(gen, extra)
	for g in gen {
		data := os.read_bytes(g.src) or { fail(err.msg()) }
		manifest << '${data.len} ${fnv1a.sum64(data).hex()} ${g.rel}'
	}
	os.write_file(os.join_path(extra, 'velo_assets.txt'), manifest.join('\n') + '\n') or {
		fail(err.msg())
	}

	ext := if o.aab { 'aab' } else { 'apk' }
	output := if o.output != '' { o.output } else { os.join_path(build_dir, '${p.bin}.${ext}') }
	mut args := [
		'--name',
		p.name,
		'--package-id',
		p.id,
		'--version-code',
		p.build.str(),
		'--version-name',
		p.version,
		'--package',
		ext,
		// vab runs `v` through a shell, hence the quotes around the `|`-separated path.
		'-f',
		"-path '${v_path(home)}'",
		// vab passes `-apk`, which not every V version turns into `$if apk` (reading assets depends on it)
		'-f',
		'-d apk',
		// ... and gg picks desktop GLSL, which phones cannot compile, unless told it runs on GLES 3
		'-f',
		'-d sokol_gles3',
		'-a',
		extra,
		'-o',
		output,
		// Boehm GC, like desktop/iOS/web. `-gc none` never frees anything: every string built per frame leaked
		// (~50 MB/min in gameplay), so phones froze under memory pressure and the OS killed and restarted the game.
		'-gc',
		'boehm',
	]
	if o.release {
		args << '-prod'
	}
	if verbose() {
		args << ['-v', '3']
	}
	if p.icon != '' {
		args << ['--icon', p.icon]
	}
	// sokol_audio uses AAudio, which the NDK only declares from API 26 (Android 8)
	min_sdk := if p.min_sdk > 26 { p.min_sdk } else { 26 }
	args << ['--min-sdk-version', min_sdk.str()]
	if p.keystore != '' {
		args << ['--keystore', p.keystore]
		if p.keystore_alias != '' {
			args << ['--keystore-alias', p.keystore_alias]
		}
	}
	if o.run {
		// `vab ... run <dir>` installs, launches and then streams the device log until Ctrl+C.
		args << ['--device', if o.device != '' { o.device } else { 'auto' }, '--log', 'run']
	}
	args << p.dir
	step('building ${p.name} for Android (${if o.release { 'release' } else { 'debug' }})')
	// vab also packages an assets/ folder found in the working directory (see workdir above).
	os.chdir(workdir) or { fail(err.msg()) }
	if run(vab, args) != 0 {
		fail('Android build failed — `velo doctor` checks the SDK/NDK/Java setup')
	}
	if !o.run {
		step('built ${output}')
	}
}

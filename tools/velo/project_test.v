module main

import os

// Tests of project.v: `v test tools/velo/project_test.v` (from the engine repo).

fn test_info_plist_entries() {
	dir := os.join_path(os.vtmp_dir(), 'velo_project_test')
	os.mkdir_all(os.join_path(dir, 'assets'))!
	defer {
		os.rmdir_all(dir) or {}
	}
	cfg := os.join_path(dir, 'velo.toml')

	os.write_file(cfg, '[ios]\nmin_version = "15.0"\n')!
	assert load_project(dir).ios_info_plist.len == 0

	os.write_file(cfg, '[ios]\nmin_version = "16.0"\n\n[ios.info_plist]\nNSCameraUsageDescription = "Quét mã <QR> & ghép"\n')!
	p := load_project(dir)
	assert p.ios_min == '16.0'
	assert plist_strings(p.ios_info_plist) == [
		'\t<key>NSCameraUsageDescription</key>\n\t<string>Quét mã &lt;QR&gt; &amp; ghép</string>',
	]
}

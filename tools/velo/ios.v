module main

import os
import hash.fnv1a
import x.json2

// iOS builds: V generates C for `-os ios`, then velo compiles it with the Xcode toolchain itself
// (V's own iOS compile step targets 32-bit ARM, which current SDKs no longer ship), bundles an .app
// (executable + Info.plist + assets/), signs it, and optionally installs and launches it.

struct IosBuild {
	p       Project
	sim     bool
	release bool
	sdk     string // iphonesimulator | iphoneos
	xcrun   string
	clang   string
	target  []string // -target/-isysroot flags for every clang call
	dir     string   // build/ios or build/ios-sim
}

fn build_ios(home string, p Project, o MobileOptions, sim bool) {
	$if !macos {
		fail('iOS builds need macOS with Xcode')
	}
	xcrun := os.find_abs_path_of_executable('xcrun') or {
		fail('xcrun not found — install Xcode and run `xcode-select --install`')
	}
	sdk := if sim { 'iphonesimulator' } else { 'iphoneos' }
	arch := if sim && os.uname().machine == 'x86_64' { 'x86_64' } else { 'arm64' }
	b := IosBuild{
		p:       p
		sim:     sim
		release: o.release
		sdk:     sdk
		xcrun:   xcrun
		clang:   capture(xcrun, ['--sdk', sdk, '-f', 'clang'])
		target:  ['-target', '${arch}-apple-ios${p.ios_min}${if sim { '-simulator' } else { '' }}',
			'-isysroot', capture(xcrun, ['--sdk', sdk, '--show-sdk-path'])]
		dir:     p.build_dir(if sim { 'ios-sim' } else { 'ios' })
	}
	mut opt := new_asset_optimizer(p, o.optimize)
	gen := prepare_mobile_build(home, p, mut opt)
	os.mkdir_all(os.join_path(b.dir, 'obj')) or { fail(err.msg()) }

	step('building ${p.name} for ${if sim { 'the iOS Simulator' } else { 'iOS' }} (${if o.release {
		'release'
	} else {
		'debug'
	}})')
	app := if sim && o.output != '' { o.output } else { os.join_path(b.dir, '${p.bin}.app') }
	b.compile(home, os.join_path(app, p.bin))
	b.bundle(app, gen, mut opt)
	opt.report()
	if sim {
		must('codesign', ['--force', '--sign', '-', '--timestamp=none', app])
		step('built ${app}')
		if o.run {
			b.run_simulator(app, o.device)
		}
		return
	}
	b.sign_device(app)
	ipa := if o.output != '' { o.output } else { os.join_path(b.dir, '${p.bin}.ipa') }
	make_ipa(app, ipa)
	step('built ${app}\nvelo: built ${ipa}')
	if o.run {
		b.run_device(app, o.device)
	}
}

// ---------- compile ----------

// compile turns the game into an iOS executable at `exe`.
fn (b IosBuild) compile(home string, exe string) {
	// V generates the C and a build script listing the C sources and flags of every imported module.
	project_dir := os.join_path(b.dir, 'cproject')
	os.rmdir_all(project_dir) or {}
	// sokol_metal: gg.render picks its Metal shaders by itself on macOS only.
	mut gen := ['-os', 'ios', '-gc', 'vgc', '-d', 'sokol_metal']
	if b.release {
		gen << '-prod'
	}
	gen << ['-generate-c-project', project_dir, b.p.dir]
	if v_cmd(home, gen, []) != 0 {
		fail('V compilation failed')
	}
	c_file, f := read_c_project(project_dir)

	patch_generated_c(c_file, b.p.orientation)

	fpaths, fnames, extra_ld := b.find_ios_frameworks()

	mut common := b.target.clone()
	common << ['-std=gnu11', '-D_DEFAULT_SOURCE', '-DSOKOL_NO_ENTRY', '-Wno-incompatible-function-pointer-types',
		'-Wno-typedef-redefinition', '-Wno-int-conversion', '-w']
	common << if b.release { ['-O2', '-DNDEBUG'] } else { ['-O0', '-g'] }
	common << f.cflags
	for fp in fpaths {
		common << ['-F', fp]
	}

	mut objs := []string{}
	for src in f.sources {
		objs << b.compile_cached(src, common)
	}
	step('compiling C')
	main_o := os.join_path(b.dir, 'obj', '${b.p.bin}.o')
	mut args := common.clone()
	args << ['-fobjc-arc', '-x', 'objective-c', '-c', c_file, '-o', main_o]
	must(b.clang, args)

	os.mkdir_all(os.dir(exe)) or { fail(err.msg()) }
	mut link := b.target.clone()
	link << main_o
	link << objs
	link << f.ldflags
	for fp in fpaths {
		link << ['-F', fp]
	}
	for fnm in fnames {
		link << ['-framework', fnm]
	}
	link << extra_ld
	link << ['-o', exe]
	must(b.clang, link)
}

// find_ios_frameworks inspects <project>/ios/frameworks for .xcframework bundles and returns
// framework search paths, framework names, and any additional linker flags.
fn (b IosBuild) find_ios_frameworks() ([]string, []string, []string) {
	fw_dir := os.join_path(b.p.dir, 'ios', 'frameworks')
	if !os.is_dir(fw_dir) {
		return []string{}, []string{}, []string{}
	}
	mut fpaths := []string{}
	mut fnames := []string{}
	mut extra_ld := []string{}
	mut has_gma := false

	entries := os.ls(fw_dir) or { return []string{}, []string{}, []string{} }
	for entry in entries {
		if !entry.ends_with('.xcframework') {
			continue
		}
		xc_path := os.join_path(fw_dir, entry)
		slices := os.ls(xc_path) or { continue }
		mut chosen_slice := ''
		for slice in slices {
			if !os.is_dir(os.join_path(xc_path, slice)) {
				continue
			}
			if b.sim {
				if slice.contains('simulator') {
					chosen_slice = slice
					break
				}
			} else {
				if slice.starts_with('ios-arm64') && !slice.contains('simulator') {
					chosen_slice = slice
					break
				}
			}
		}
		if chosen_slice == '' {
			continue
		}
		slice_dir := os.join_path(xc_path, chosen_slice)
		fpaths << slice_dir
		for f in os.ls(slice_dir) or { [] } {
			if f.ends_with('.framework') {
				name := f.all_before_last('.framework')
				fnames << name
				if name == 'GoogleMobileAds' {
					has_gma = true
				}
			}
		}
	}

	if has_gma {
		extra_ld << ['-ObjC', '-lc++', '-framework', 'JavaScriptCore', '-framework', 'WebKit', '-framework', 'StoreKit',
			'-Wl,-rpath,/usr/lib/swift', '-Wl,-rpath,@executable_path/Frameworks']
		if b.sim {
			// The simulator slice of GoogleMobileAds does not autolink the Swift runtime: link it from the SDK's .tbd
			// stubs, searched before the toolchain dirs (whose copies lack _swift_unknownObjectRetain/Release).
			sdk_swift := os.join_path(b.target[b.target.len - 1], 'usr', 'lib', 'swift')
			extra_ld << ['-L', sdk_swift, '-lswiftCore', '-lswift_Concurrency']
		}
		xcode_dev := capture('xcode-select', ['-p'])
		for sub in ['swift', 'swift-5.0'] {
			swift_lib := os.join_path(xcode_dev, 'Toolchains', 'XcodeDefault.xctoolchain', 'usr', 'lib', sub, b.sdk)
			if os.is_dir(swift_lib) {
				extra_ld << ['-L', swift_lib]
			}
		}
	}
	return fpaths, fnames, extra_ld
}

// compile_cached compiles a C dependency (libgc, stb_image, ...) once per set of flags.
fn (b IosBuild) compile_cached(src string, args []string) string {
	key := fnv1a.sum64_string(src + args.join(' ')).hex()
	obj := os.join_path(b.dir, 'obj', '${os.file_name(src).all_before_last('.')}-${key}.o')
	if os.is_file(obj) && os.file_last_mod_unix(obj) >= os.file_last_mod_unix(src) {
		return obj
	}
	step('compiling ${os.file_name(src)}')
	mut all := args.clone()
	all << ['-c', src, '-o', obj]
	must(b.clang, all)
	return obj
}

struct CFlags {
mut:
	cflags  []string
	ldflags []string
	sources []string // C/Objective-C files of V's modules, compiled next to the generated C
}

// read_c_project finds the generated C file and the flags in a `-generate-c-project` directory. Its build.sh
// ends with the compiler command, every argument in single quotes.
fn read_c_project(dir string) (string, CFlags) {
	script := os.join_path(dir, 'build.sh')
	lines := os.read_lines(script) or { fail('V did not write ${script}') }
	for line in lines {
		if line.starts_with("'") {
			return parse_c_command(dir, split_quoted(line))
		}
	}
	fail('no compiler command in ${script}')
}

// split_quoted splits `'a' 'b c'` into its arguments.
fn split_quoted(line string) []string {
	return line.trim_space().trim_string_left("'").trim_string_right("'").split("' '").map(it.replace("'\\''",
		"'"))
}

// parse_c_command sorts the arguments of V's compiler command; velo sets the target, the optimization and the
// C standard itself.
fn parse_c_command(dir string, args []string) (string, CFlags) {
	mut c_file := ''
	mut f := CFlags{}
	mut i := 1 // skip the compiler
	for i < args.len {
		arg := args[i]
		next := if i + 1 < args.len { args[i + 1] } else { '' }
		i++
		if arg in ['-o', '-x', '-arch', '-isysroot', '-target'] {
			i++
		} else if arg in ['-I', '-D'] {
			f.cflags << arg + next
			i++
		} else if arg == '-framework' {
			f.ldflags << [arg, next]
			i++
		} else if arg in ['-L', '-F', '-l'] {
			f.ldflags << arg + next
			i++
		} else if arg.starts_with('-l') || arg.starts_with('-L') || arg.starts_with('-Wl,')
			|| arg.starts_with('-F') {
			f.ldflags << arg
		} else if arg.starts_with('-std=') || arg.starts_with('-fobjc') || arg.starts_with('-O')
			|| arg.starts_with('-flto') || arg.starts_with('-m') || arg.starts_with('--target') {
			// set by velo
		} else if arg.starts_with('-') {
			f.cflags << arg
		} else if os.file_ext(arg) in ['.c', '.m', '.S'] {
			if os.dir(os.real_path(arg)) == os.real_path(dir) {
				c_file = arg
			} else if arg !in f.sources {
				f.sources << arg
			}
		} else {
			fail('cannot use "${arg}" in an iOS build: it was built for macOS and has no C source')
		}
	}
	if c_file == '' {
		fail('no generated C file in ${dir}')
	}
	return c_file, f
}

// patch_generated_c works around V 0.5.3 issues with `-os ios` in the generated C:
//   * it includes <mach/mach_vm.h>, which the iOS SDK replaces with an #error, and uses nothing from it;
//   * it calls WrappedNSLog (thirdparty/ios/ios.m) without declaring it;
//   * sokol.sapp only passes the Metal device and drawable to sokol_gfx on macOS (not iOS), so rendering
//     setup asserts. Each patch is skipped when the generated code no longer needs it.
fn patch_generated_c(c_file string, orientation string) {
	mut src := os.read_file(c_file) or { fail(err.msg()) }
	src = src.replace_once('#include <mach/mach_vm.h>', '// #include <mach/mach_vm.h>')
	if !src.contains('void WrappedNSLog(') {
		src = 'void WrappedNSLog(const char *message, ...);\n' + src
	}
	src = insert_before_return(src, 'sapp__glue_environment(void) {', '\treturn env;',
		'\tenv.metal.device = sapp_env.metal.device;\n')
	src = insert_before_return(src, 'sapp__glue_swapchain(void) {', '\treturn swapchain;',
		'\tswapchain.metal.current_drawable = sapp_sc.metal.current_drawable;\n' +
		'\tswapchain.metal.depth_stencil_texture = sapp_sc.metal.depth_stencil_texture;\n' +
		'\tswapchain.metal.msaa_color_texture = sapp_sc.metal.msaa_color_texture;\n')
	orient_code := match orientation {
		'portrait' {
			'if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) { return UIInterfaceOrientationMaskPortrait | UIInterfaceOrientationMaskPortraitUpsideDown; } return UIInterfaceOrientationMaskPortrait;'
		}
		'landscape' {
			'return UIInterfaceOrientationMaskLandscape;'
		}
		else {
			'return UIInterfaceOrientationMaskAll;'
		}
	}
	status_bar_patch := '
#if defined(__APPLE__)
#import <UIKit/UIKit.h>
@implementation UIViewController (VeloStatusBar)
- (BOOL)prefersStatusBarHidden {
    return YES;
}
- (BOOL)prefersHomeIndicatorAutoHidden {
    return YES;
}
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    ${orient_code}
}
- (BOOL)shouldAutorotate {
    return YES;
}
@end
#endif
'
	if !src.contains('UIViewController (VeloStatusBar)') {
		src += status_bar_patch
	}
	if !src.contains('@interface ${ios_scene_delegate}') {
		src += ios_scene_patch
	}
	os.write_file(c_file, src) or { fail(err.msg()) }
}

// ios_scene_delegate is the class UIKit creates for the app's window scene (named in Info.plist).
const ios_scene_delegate = 'VeloSceneDelegate'

// ios_scene_patch adopts the UIScene life cycle: apps built with the iOS 27 SDK are killed at launch without it.
// sokol_app still creates its window in the app delegate, before any scene exists, so the scene delegate attaches
// that window to the scene. With scenes UIKit no longer calls the app delegate's applicationWillResignActive /
// applicationDidBecomeActive, which sokol turns into its SUSPENDED / RESUMED events: forward them.
const ios_scene_patch = '
#if defined(__APPLE__)
#import <UIKit/UIKit.h>
@interface ${ios_scene_delegate} : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation ${ios_scene_delegate}
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    if (![scene isKindOfClass:[UIWindowScene class]] || _sapp.ios.window == nil) { return; }
    self.window = _sapp.ios.window;
    self.window.windowScene = (UIWindowScene *)scene;
    [self.window makeKeyAndVisible];
}
- (void)sceneWillResignActive:(UIScene *)scene {
    UIApplication *app = [UIApplication sharedApplication];
    [app.delegate applicationWillResignActive:app];
}
- (void)sceneDidBecomeActive:(UIScene *)scene {
    UIApplication *app = [UIApplication sharedApplication];
    [app.delegate applicationDidBecomeActive:app];
}
@end
#endif
'

fn insert_before_return(src string, fn_head string, ret string, code string) string {
	start := src.index(fn_head) or { fail('cannot patch the generated C: no `${fn_head}`') }
	end := src.index_after(ret, start) or { fail('cannot patch the generated C: no `${ret}` in `${fn_head}`') }
	if src[start..end].contains(code.all_before('=').trim_space()) {
		return src
	}
	return src[..end] + code + src[end..]
}

// ---------- bundle ----------

fn (b IosBuild) bundle(app string, gen []GenFile, mut opt AssetOptimizer) {
	p := b.p
	assets := os.join_path(app, 'assets')
	os.rmdir_all(assets) or {}
	for rel in packaged_assets(p) {
		dst := os.join_path(assets, rel)
		os.mkdir_all(os.dir(dst)) or { fail(err.msg()) }
		os.cp(opt.shipped(os.join_path(p.assets_dir(), rel)), dst) or { fail(err.msg()) }
	}
	copy_gen_files(gen, assets)
	// The privacy manifest of the project (required by the App Store) goes at the root of the bundle.
	manifest := os.join_path(p.dir, 'ios', 'PrivacyInfo.xcprivacy')
	bundled := os.join_path(app, 'PrivacyInfo.xcprivacy')
	os.rm(bundled) or {}
	if os.is_file(manifest) {
		os.cp(manifest, bundled) or { fail(err.msg()) }
	}
	plist := os.join_path(app, 'Info.plist')
	os.write_file(plist, b.info_plist()) or { fail(err.msg()) }
	if p.icon != '' {
		b.compile_icon(app, plist)
	}
}

struct XcodeInfo {
	xcode_code  string
	xcode_build string
	sdk_version string
	sdk_build   string
	macos_build string
}

fn (b IosBuild) query_xcode_info() XcodeInfo {
	sdk_ver := capture(b.xcrun, ['--sdk', b.sdk, '--show-sdk-version'])
	sdk_build := capture(b.xcrun, ['--sdk', b.sdk, '--show-sdk-build-version'])
	macos_build := capture('sw_vers', ['-buildVersion'])

	mut xcode_ver := ''
	mut xcode_build := ''
	xcode_dev := capture('xcode-select', ['-p'])
	version_plist := os.join_path(os.dir(xcode_dev), 'version.plist')
	if os.is_file(version_plist) {
		xcode_ver = capture('/usr/libexec/PlistBuddy', ['-c', 'Print :CFBundleShortVersionString',
			version_plist])
		xcode_build = capture('/usr/libexec/PlistBuddy', ['-c', 'Print :ProductBuildVersion',
			version_plist])
	} else {
		res := os.execute('xcodebuild -version')
		if res.exit_code == 0 {
			for line in res.output.split_into_lines() {
				if line.starts_with('Xcode ') {
					xcode_ver = line.all_after('Xcode ').trim_space()
				} else if line.starts_with('Build version ') {
					xcode_build = line.all_after('Build version ').trim_space()
				}
			}
		}
	}

	parts := xcode_ver.split('.')
	major := if parts.len > 0 { parts[0].int() } else { 0 }
	minor := if parts.len > 1 { parts[1].int() } else { 0 }
	patch := if parts.len > 2 { parts[2].int() } else { 0 }
	dt_xcode := '${major:02d}${minor}${patch}'

	return XcodeInfo{
		xcode_code:  dt_xcode
		xcode_build: xcode_build
		sdk_version: sdk_ver
		sdk_build:   sdk_build
		macos_build: macos_build
	}
}

// plist_strings returns the lines of text entries, for inside a <dict>.
fn plist_strings(entries map[string]string) []string {
	mut s := []string{}
	for k, v in entries {
		s << '\t<key>${xml_escape(k)}</key>\n\t<string>${xml_escape(v)}</string>'
	}
	return s
}

fn (b IosBuild) info_plist() string {
	p := b.p
	xc := b.query_xcode_info()
	orientations := match p.orientation {
		'portrait' {
			['UIInterfaceOrientationPortrait']
		}
		'landscape' {
			['UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight']
		}
		else {
			['UIInterfaceOrientationPortrait', 'UIInterfaceOrientationPortraitUpsideDown',
				'UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight']
		}
	}

	platform := if b.sim { 'iPhoneSimulator' } else { 'iPhoneOS' }
	mut s := []string{}
	s << '<?xml version="1.0" encoding="UTF-8"?>'
	s << '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
	s << '<plist version="1.0">\n<dict>'
	for k, v in {
		'CFBundleExecutable':            p.bin
		'CFBundleIdentifier':            p.id
		'CFBundleName':                  p.name
		'CFBundleDisplayName':           p.name
		'CFBundlePackageType':           'APPL'
		'CFBundleShortVersionString':    p.version
		'CFBundleVersion':               p.build.str()
		'CFBundleInfoDictionaryVersion': '6.0'
		'CFBundleDevelopmentRegion':     'en'
		'MinimumOSVersion':              p.ios_min
		'DTPlatformName':                b.sdk
		'DTPlatformVersion':             xc.sdk_version
		'DTSDKName':                     '${b.sdk}${xc.sdk_version}'
		'DTSDKBuild':                    xc.sdk_build
		'DTPlatformBuild':               xc.sdk_build
		'DTXcode':                       xc.xcode_code
		'DTXcodeBuild':                  xc.xcode_build
		'DTCompiler':                    'com.apple.compilers.llvm.clang.1_0'
		'BuildMachineOSBuild':           xc.macos_build
	} {
		s << '\t<key>${k}</key>\n\t<string>${xml_escape(v)}</string>'
	}
	s << '\t<key>CFBundleSupportedPlatforms</key>\n\t<array><string>${platform}</string></array>'
	s << '\t<key>LSRequiresIPhoneOS</key>\n\t<true/>'
	if !b.sim || os.uname().machine == 'arm64' {
		s << '\t<key>UIRequiredDeviceCapabilities</key>\n\t<array><string>arm64</string></array>'
	}
	s << '\t<key>ITSAppUsesNonExemptEncryption</key>\n\t<false/>'
	// Without a launch screen iOS runs the app in a letterboxed compatibility mode.
	s << '\t<key>UILaunchScreen</key>\n\t<dict/>'
	// The scene life cycle is mandatory with the iOS 27 SDK (see ios_scene_patch).
	s << '\t<key>UIApplicationSceneManifest</key>\n\t<dict>'
	s << '\t\t<key>UIApplicationSupportsMultipleScenes</key>\n\t\t<false/>'
	s << '\t\t<key>UISceneConfigurations</key>\n\t\t<dict>'
	s << '\t\t\t<key>UIWindowSceneSessionRoleApplication</key>\n\t\t\t<array>\n\t\t\t\t<dict>'
	s << '\t\t\t\t\t<key>UISceneConfigurationName</key>\n\t\t\t\t\t<string>Default Configuration</string>'
	s << '\t\t\t\t\t<key>UISceneDelegateClassName</key>\n\t\t\t\t\t<string>${ios_scene_delegate}</string>'
	s << '\t\t\t\t</dict>\n\t\t\t</array>\n\t\t</dict>\n\t</dict>'
	s << '\t<key>UIRequiresFullScreen</key>\n\t<true/>'
	s << '\t<key>UIStatusBarHidden</key>\n\t<true/>'
	s << '\t<key>UIViewControllerBasedStatusBarAppearance</key>\n\t<false/>'
	s << '\t<key>UIDeviceFamily</key>\n\t<array><integer>1</integer><integer>2</integer></array>'
	s << '\t<key>UISupportedInterfaceOrientations</key>\n\t<array>' +
		orientations.map('<string>${it}</string>').join('') + '</array>'
	ipad_orientations := match p.orientation {
		'portrait' {
			['UIInterfaceOrientationPortrait', 'UIInterfaceOrientationPortraitUpsideDown']
		}
		'landscape' {
			['UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight']
		}
		else {
			['UIInterfaceOrientationPortrait', 'UIInterfaceOrientationPortraitUpsideDown',
				'UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight']
		}
	}
	s << '\t<key>UISupportedInterfaceOrientations~ipad</key>\n\t<array>' +
		ipad_orientations.map('<string>${it}</string>').join('') + '</array>'
	if p.admob_app_id_ios != '' {
		s << '\t<key>GADApplicationIdentifier</key>\n\t<string>${xml_escape(p.admob_app_id_ios)}</string>'
		s << '\t<key>SKAdNetworkItems</key>\n\t<array>\n\t\t<dict>\n\t\t\t<key>SKAdNetworkIdentifier</key>\n\t\t\t<string>cstr6suwn9.skadnetwork</string>\n\t\t</dict>\n\t</array>'
	}
	s << plist_strings(p.ios_info_plist)
	s << '</dict>\n</plist>\n'
	return s.join('\n')
}

// compile_icon builds the app icon from one PNG with actool (Xcode generates the other sizes).
fn (b IosBuild) compile_icon(app string, plist string) {
	set := os.join_path(b.dir, 'Assets.xcassets', 'AppIcon.appiconset')
	os.rmdir_all(os.dir(set)) or {}
	os.mkdir_all(set) or { fail(err.msg()) }
	os.cp(b.p.icon, os.join_path(set, 'icon.png')) or { fail(err.msg()) }
	os.write_file(os.join_path(set, 'Contents.json'),
		'{"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"},{"filename":"icon.png","idiom":"ios-marketing","scale":"1x","size":"1024x1024"}],"info":{"author":"xcode","version":1}}') or {
		fail(err.msg())
	}
	partial := os.join_path(b.dir, 'icon-info.plist')
	capture(b.xcrun, ['actool', os.dir(set), '--compile', app, '--platform', b.sdk,
		'--minimum-deployment-target', b.p.ios_min, '--app-icon', 'AppIcon', '--target-device',
		'iphone', '--target-device', 'ipad', '--output-partial-info-plist', partial])
	capture('/usr/libexec/PlistBuddy', ['-c', 'Merge ${partial}', plist])
}

fn xml_escape(s string) string {
	return s.replace_each(['&', '&amp;', '<', '&lt;', '>', '&gt;', '"', '&quot;'])
}

// ---------- signing (device) ----------

fn (b IosBuild) sign_device(app string) {
	identity := if b.p.ios_identity != '' { b.p.ios_identity } else { default_identity(b.release) }
	profile := if b.p.ios_profile != '' { b.p.ios_profile } else { find_profile(b.p.id, b.release) }
	decoded := os.join_path(b.dir, 'profile.plist')
	os.write_file(decoded, capture('security', ['cms', '-D', '-i', profile])) or { fail(err.msg()) }
	ents := os.join_path(b.dir, 'entitlements.plist')
	xml := capture('/usr/libexec/PlistBuddy', ['-x', '-c', 'Print :Entitlements', decoded])
	os.write_file(ents, expand_wildcard_entitlements(xml, b.p.id)) or { fail(err.msg()) }
	os.cp(profile, os.join_path(app, 'embedded.mobileprovision')) or { fail(err.msg()) }
	step('signing with "${identity}" and ${os.file_name(profile)}')
	mut sign_args := ['--force', '--sign', identity, '--entitlements', ents]
	if b.release || identity.contains('Distribution') {
		sign_args << '--timestamp'
	} else {
		sign_args << '--timestamp=none'
	}
	sign_args << app
	must('codesign', sign_args)
}

// expand_wildcard_entitlements replaces the wildcard app ID of a profile ("TEAMID.*") with "TEAMID.<id>"
// everywhere it appears. A profile only states what it allows; the signature must name the app itself,
// or the App Store rejects the upload (error 90046).
fn expand_wildcard_entitlements(xml string, id string) string {
	app_id :=
		xml.all_after('<key>application-identifier</key>').all_after('<string>').all_before('</string>')
	if !app_id.ends_with('*') {
		return xml
	}
	team := app_id.all_before('.')
	return xml.replace('<string>${app_id}</string>', '<string>${team}.${id}</string>')
}

fn default_identity(release bool) string {
	out := capture('security', ['find-identity', '-v', '-p', 'codesigning'])
	if release {
		for line in out.split_into_lines() {
			if line.contains('"Apple Distribution') || line.contains('"iPhone Distribution') {
				return line.all_after('"').all_before('"')
			}
		}
	}
	for line in out.split_into_lines() {
		if line.contains('"Apple Development') || line.contains('"iPhone Developer') {
			return line.all_after('"').all_before('"')
		}
	}
	fail('no signing identity found — sign in to your Apple ID in Xcode (Settings > Accounts), or set ios.identity in velo.toml')
}

// find_profile looks for an installed provisioning profile for `id` (exact match first, then wildcards).
fn find_profile(id string, release bool) string {
	home := os.home_dir()
	mut best := ''
	mut best_score := -1
	for dir in [
		os.join_path(home, 'Library', 'Developer', 'Xcode', 'UserData', 'Provisioning Profiles'),
		os.join_path(home, 'Library', 'MobileDevice', 'Provisioning Profiles'),
	] {
		for f in os.ls(dir) or { [] } {
			if !f.ends_with('.mobileprovision') {
				continue
			}
			path := os.join_path(dir, f)
			res := os.execute('security cms -D -i ${os.quoted_path(path)}')
			if res.exit_code != 0 {
				continue
			}
			app_id :=
				res.output.all_after('<key>application-identifier</key>').all_after('<string>').all_before('</string>')
			pattern := app_id.all_after('.') // strip the team ID
			matched := if pattern.ends_with('*') {
				id.starts_with(pattern#[..-1])
			} else {
				pattern == id
			}
			if matched {
				is_dist := !res.output.contains('<key>ProvisionedDevices</key>')
				score := pattern.len + if release == is_dist { 1000 } else { 0 }
				if score > best_score {
					best, best_score = path, score
				}
			}
		}
	}
	if best == '' {
		fail('no provisioning profile for "${id}" found — create one in Xcode (or at developer.apple.com) and set ios.provisioning_profile in velo.toml')
	}
	return best
}

fn make_ipa(app string, ipa string) {
	staging := os.join_path(os.dir(app), 'ipa')
	os.rmdir_all(staging) or {}
	payload := os.join_path(staging, 'Payload')
	os.mkdir_all(payload) or { fail(err.msg()) }
	must('cp', ['-R', app, payload])
	os.rm(ipa) or {}
	must('ditto', ['-c', '-k', '--keepParent', '--norsrc', payload, ipa])
	os.rmdir_all(staging) or {}
}

// ---------- run ----------

fn (b IosBuild) run_simulator(app string, device string) {
	udid := pick_simulator(if device != '' { device } else { b.p.ios_simulator })
	os.execute('xcrun simctl boot ${udid}') // fails harmlessly when already booted
	capture(b.xcrun, ['simctl', 'bootstatus', udid, '-b'])
	os.execute('open -a Simulator')
	step('installing on simulator ${udid}')
	must(b.xcrun, ['simctl', 'install', udid, app])
	step('launching ${b.p.id} (Ctrl+C to stop)')
	run(b.xcrun, ['simctl', 'launch', '--console-pty', '--terminate-running-process', udid, b.p.id])
}

// pick_simulator returns the UDID of the simulator named/identified by `want`, else a booted one,
// else the first available iPhone of the newest runtime.
fn pick_simulator(want string) string {
	out := capture('xcrun', ['simctl', 'list', 'devices', 'available', '-j'])
	root := json2.decode[json2.Any](out) or { fail('cannot parse `simctl list`: ${err}') }
	runtimes := root.as_map()['devices'] or { json2.Any(map[string]json2.Any{}) }.as_map()
	mut keys := runtimes.keys()
	keys.sort(a > b) // newest runtime first
	mut first_iphone := ''
	for k in keys {
		for d in runtimes[k] or { continue }.as_array() {
			m := d.as_map()
			name := (m['name'] or { '' }).str()
			udid := (m['udid'] or { '' }).str()
			if want != '' {
				if want == name || want == udid {
					return udid
				}
				continue
			}
			if (m['state'] or { '' }).str() == 'Booted' {
				return udid
			}
			if first_iphone == '' && name.starts_with('iPhone') {
				first_iphone = udid
			}
		}
	}
	if want != '' {
		fail('simulator "${want}" not found (see `xcrun simctl list devices available`)')
	}
	if first_iphone == '' {
		fail('no iPhone simulator found — add one in Xcode (Window > Devices and Simulators)')
	}
	return first_iphone
}

fn (b IosBuild) run_device(app string, device string) {
	id := if device != '' { device } else { pick_device(b.xcrun) }
	step('installing on device ${id}')
	must(b.xcrun, ['devicectl', 'device', 'install', 'app', '--device', id, app])
	step('launching ${b.p.id} (Ctrl+C to stop)')
	run(b.xcrun, ['devicectl', 'device', 'process', 'launch', '--console', '--terminate-existing',
		'--device', id, b.p.id])
}

fn pick_device(xcrun string) string {
	json_file := os.join_path(os.temp_dir(), 'velo-devices.json')
	capture(xcrun, ['devicectl', 'list', 'devices', '--quiet', '--json-output', json_file])
	text := os.read_file(json_file) or { fail(err.msg()) }
	os.rm(json_file) or {}
	root := json2.decode[json2.Any](text) or {
		fail('cannot parse `devicectl list devices`: ${err}')
	}
	result := (root.as_map()['result'] or { json2.Any(map[string]json2.Any{}) }).as_map()
	devices := (result['devices'] or { json2.Any([]json2.Any{}) }).as_array()
	// Real hardware first; simulators (also platform 'iOS', reality 'simulated') only if none is connected.
	for want in ['physical', 'simulated'] {
		for d in devices {
			m := d.as_map()
			hw := (m['hardwareProperties'] or { json2.Any(map[string]json2.Any{}) }).as_map()
			if (hw['platform'] or { '' }).str() == 'iOS' && (hw['reality'] or { '' }).str() == want {
				return (m['identifier'] or { '' }).str()
			}
		}
	}
	fail('no iOS device found — connect one (and enable Developer Mode), or pass --device <id>')
}

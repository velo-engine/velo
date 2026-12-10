# AdMob module (`admob`)

Google AdMob ads for Velo games: rewarded videos and interstitial ads on Android and iOS.

- **Android:** JNI plus a Java bridge (`AdBridge.java`) using Google Play Services Ads.
- **iOS:** an Objective-C bridge with ARC (`admob_ios.h`) using the Google Mobile Ads SDK (`GADMobileAds`, `GADRewardedAd`, `GADInterstitialAd`). Works on devices (arm64) and the iOS Simulator.
- **Desktop, web and tests:** mock mode. It is enabled automatically, so gameplay and reward flows can be tested without ads.

Repository: [velo-engine/velo-admob](https://github.com/velo-engine/velo-admob). Module import: `admob`.

## Setup

### Install the module

See [Installing a module](README.md#installing-a-module). Add `'admob'` to `dependencies` in `v.mod`.

### Android

1. Fetch the libraries and install the bridge into the game:

   ```bash
   python3 tools/fetch_deps.py android
   ```

2. Create `android/deps.json` in the game:

   ```json
   {
     "dependencies": ["com.google.android.gms:play-services-ads:25.5.0"],
     "admob_app_id": "ca-app-pub-xxxxxxxxxxxxxxxx~yyyyyyyyyy"
   }
   ```

3. The script fills `android/deps/`:
   - `jars/`: the Play Services Ads library
   - `res/`: resources from the AAR
   - `src/io/velo/admob/AdBridge.java`: the Java controller
   - `manifest_permissions.xml` and `manifest_application.xml`: the `com.google.android.gms.ads.APPLICATION_ID` entry is filled in for you

### iOS

1. Fetch the Google Mobile Ads xcframework:

   ```bash
   python3 tools/fetch_deps.py ios
   ```

2. Add `GADApplicationIdentifier` and `SKAdNetworkItems` to `Info.plist`, or to `velo.toml`:

   ```xml
   <key>GADApplicationIdentifier</key>
   <string>ca-app-pub-xxxxxxxxxxxxxxxx~yyyyyyyyyy</string>
   <key>SKAdNetworkItems</key>
   <array>
       <dict>
           <key>SKAdNetworkIdentifier</key>
           <string>cstr6suwn9.skadnetwork</string>
       </dict>
   </array>
   ```

If the iOS Simulator or a build without the GoogleMobileAds framework is used, the bridge detects this and switches to mock mode. The app does not crash.

## Initialize

Call this once when the game starts, such as in the loading screen or main menu:

```v
import admob

// full configuration for Android and iOS
admob.init(admob.Config{
	app_id_android:            'ca-app-pub-xxxxxxxxxxxxxxxx~yyyyyyyyyy'
	app_id_ios:                'ca-app-pub-xxxxxxxxxxxxxxxx~yyyyyyyyyy'
	rewarded_unit_android:     'ca-app-pub-xxxxxxxxxxxxxxxx/xxxxxxxxxx'
	rewarded_unit_ios:         'ca-app-pub-xxxxxxxxxxxxxxxx/xxxxxxxxxx'
	interstitial_unit_android: 'ca-app-pub-xxxxxxxxxxxxxxxx/yyyyyyyyyy'
	interstitial_unit_ios:     'ca-app-pub-xxxxxxxxxxxxxxxx/yyyyyyyyyy'
})

// or only rewarded videos:
admob.init_rewarded('ca-app-pub-xxxxxxxxxxxxxxxx/xxxxxxxxxx')
```

Use Google's test ad unit IDs while developing, and switch to your own IDs before release.

## Rewarded video

Ads load and play asynchronously, so the 60 FPS loop is never blocked. Call `show_rewarded()` when the player asks for the reward, and read the outcome with `poll_rewarded()` every frame:

```v
import admob

// 1. when the player taps "watch ad"
pub fn on_click_watch_ad() {
	if !admob.is_rewarded_ready() {
		println('The ad is still loading, please try again later...')
		admob.retry_rewarded()
		return
	}
	if admob.show_rewarded() {
		println('Playing the video...')
	}
}

// 2. every frame, in update()
pub fn (mut g MyGame) update(dt f32) {
	match admob.poll_rewarded() {
		.rewarded { g.give_reward() }                       // the player watched the whole video
		.closed   { println('Closed early: no reward') }
		.failed   { println('The video could not be shown') }
		.none     {}
	}
}
```

## Interstitial ads

Show interstitials between levels, not during play:

```v
if admob.is_interstitial_ready() {
	admob.show_interstitial()
}

match admob.poll_interstitial() {
	.closed { println('Interstitial closed, continue to the next level') }
	.failed { println('Interstitial failed to show') }
	.none   {}
}
```

## API

| Function | Returns | Description |
|---|---|---|
| `admob.init(cfg Config)` | `void` | Initialize the SDK with Android and iOS IDs |
| `admob.init_rewarded(unit string)` | `void` | Quick setup with a rewarded ad unit only |
| `admob.config()` | `Config` | The current configuration |
| `admob.is_initialized()` | `bool` | Whether the SDK is initialized |
| `admob.is_mock()` | `bool` | `true` in mock mode (desktop and web) |
| `admob.is_rewarded_ready()` | `bool` | Whether a rewarded video has loaded |
| `admob.show_rewarded()` | `bool` | Start playing a rewarded video |
| `admob.retry_rewarded()` | `void` | Request a new rewarded video after a failure |
| `admob.poll_rewarded()` | `AdResult` | `.none`, `.rewarded`, `.closed` or `.failed` |
| `admob.is_interstitial_ready()` | `bool` | Whether an interstitial has loaded |
| `admob.show_interstitial()` | `bool` | Start showing an interstitial |
| `admob.retry_interstitial()` | `void` | Request a new interstitial after a failure |
| `admob.poll_interstitial()` | `AdResult` | `.none`, `.closed` or `.failed` |

## Testing

```bash
v test .
```

## Limitations

- Ad IDs in examples are placeholders. Use Google's test IDs while developing.
- Ad content and policy rules are controlled by Google. Follow the AdMob policies and the rules for rewarded ads.
- The iOS framework must be fetched with `fetch_deps.py ios`; without it the bridge runs in mock mode.

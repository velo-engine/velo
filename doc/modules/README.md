# Official modules

Velo modules are separate V packages in the [velo-engine](https://github.com/velo-engine) GitHub organization. They add platform features that the engine does not provide itself, mainly for **Android and iOS**: ads, in-app review, sharing, leaderboards and locale detection.

| Module | Import | Repository | What it does | Android | iOS | Page |
|---|---|---|---|---|---|---|
| AdMob | `admob` | [velo-admob](https://github.com/velo-engine/velo-admob) | Rewarded and interstitial ads (Google AdMob) | Play Services Ads (JNI + Java bridge) | Google Mobile Ads SDK (Objective-C) | [admob.md](admob.md) |
| Rating | `rating` | [velo-rating](https://github.com/velo-engine/velo-rating) | In-app review, store page, smart review prompts | Play In-App Review, with a Play Store intent fallback | StoreKit | [rating.md](rating.md) |
| Facebook share | `fbshare` | [velo-facebook-share](https://github.com/velo-engine/velo-facebook-share) | Share images and text to Facebook, with no Facebook SDK | Share intent to the Facebook app | Share sheet (`UIActivityViewController`) | [facebook-share.md](facebook-share.md) |
| Game services | `gameservices` | [velo-game-services](https://github.com/velo-engine/velo-game-services) | Leaderboards | Google Play Games Services v2 | Game Center (GameKit) | [game-services.md](game-services.md) |
| Locale | `locale` | [velo-locale](https://github.com/velo-engine/velo-locale) | Device language detection and a code-defined translation catalog | `AConfiguration` (NativeActivity) | `CFLocaleCopyPreferredLanguages` | [locale.md](locale.md) |

Every module also works on desktop and in tests. On those platforms it runs in **mock mode**: calls are recorded and return a successful result, so gameplay code runs unchanged.

## Installing a module

A module is a normal V dependency. Three steps:

1. **Make it available to V.** Clone the repository, then run `v link` inside it. This creates a symlink in `~/.vmodules/`, so `import admob` works in any project. You can also symlink it yourself.

   ```bash
   git clone https://github.com/velo-engine/velo-admob
   cd velo-admob
   v link
   ```

2. **Declare it in your game's `v.mod`:**

   ```v
   Module {
   	name: 'my_game'
   	version: '1.0.0'
   	dependencies: ['admob', 'rating']
   }
   ```

3. **Run the platform setup.** Some modules need native SDKs, manifest entries or Info.plist keys. Each module page lists its steps. Modules that ship `tools/install.py` are run by `velo` before an Android build, so you normally do not need to run them by hand.

## Order of setup

Some modules edit the same Android files, so their install steps can overwrite each other:

- `velo-admob`'s `fetch_deps.py` **rewrites the manifest files** and recreates `android/deps/`. Run it first.
- `velo-rating`'s `fetch_deps.py` also writes the review library and bridge.
- `velo-facebook-share`'s and `velo-game-services`' `install.py` scripts add their entries between `<!-- velo-…:begin/end -->` markers. They can be run again safely, so run them **after** `fetch_deps.py`.

When in doubt, run each module's install script again after any `fetch_deps.py` run.

## Using modules with the engine

- Call `init` once, early in the game (for example in the loading or title scene). Call the other functions only after `init`.
- Read results with the `poll_*` functions, for example every frame from `update`.
- Save counters and state in `scene.store` when they must survive a restart (see [Scenes and saved data](../guide/scenes-and-saves.md)).

## Other repositories in the organization

- [velo](https://github.com/velo-engine/velo): the engine (this repository).
- [dragon-war](https://github.com/velo-engine/dragon-war): a demo game (Python).
- [v](https://github.com/velo-engine/v): a fork of the V compiler.

## Limitations shared by the modules

- Check each module's page for what has been verified on real devices.
- Mock mode does not validate store or SDK configuration. Test on a device before release.
- Store and ad policies change over time. Follow the current policy of Google and Apple for ads, review prompts and sharing.

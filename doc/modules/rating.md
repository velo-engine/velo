# Rating module (`rating`)

App rating and in-app review for Android and iOS, with smart prompting so players are asked at the right moment.

- **iOS:** StoreKit (`SKStoreReviewController`). Uses `requestReviewInScene:` on iOS 14+ and `requestReview` on iOS 10.3+. The write-review page opens through the `itms-apps://` URL scheme, with a web URL fallback. Works on devices and the Simulator without extra Pods or libraries.
- **Android:**
  - Google Play In-App Review API through the Java bridge `RatingBridge.java` and JNI. It uses reflection and a dynamic proxy, so it compiles independently of the Play SDK.
  - A **pure JNI intent fallback** opens the Play Store listing (`market://details?id=...` or `https://play.google.com/store/apps/details?id=...`) when the review SDK is not present.
- **Desktop, web and tests:** mock mode. It records the state, completes the flow, and builds the correct URLs.
- **Smart prompting:** conditions (minimum sessions, minimum positive events, and a cooldown between prompts) prevent annoying players and respect Apple and Google policy.

Repository: [velo-engine/velo-rating](https://github.com/velo-engine/velo-rating). Module import: `rating`.

## Setup

### Install the module

See [Installing a module](README.md#installing-a-module). Add `'rating'` to `dependencies` in `v.mod`.

### iOS

Nothing extra is needed. StoreKit ships with the iOS SDK, and `velo build ios` links the framework through `#flag -framework StoreKit`.

### Android

There are two modes:

1. **Standard (no extra library):** the module opens the app's Play Store page through an intent. It works with no dependencies.
2. **In-app review (Play In-App Review API):** shows the review dialog inside the app. Run the install script for the review library:

   ```bash
   python3 tools/fetch_deps.py android --project /path/to/your/game
   ```

   The script:
   - downloads `com.google.android.play:review:2.0.2` into `<project>/android/deps/jars/`
   - installs `RatingBridge.java` into `<project>/android/deps/src/io/velo/rating/`

## Initialize

Call this once, when the game starts:

```v
import rating

rating.init(rating.Config{
	app_id_ios:           '6738912345'          // App Store ID of the app
	package_name_android: 'com.example.mygame'  // Android package ID (leave empty to detect it)
	fallback_to_store:    true                  // open the store if the in-app review is not available
	min_sessions:         3                     // game launches before the first automatic request
	min_events:           5                     // completed levels before the first automatic request
	cooldown_days:        30                    // days between two requests
	debug:                true                  // debug logging
})
```

## A manual "Rate us" button

When the player chooses to rate the game in the settings menu, open the write-review page directly:

```v
rating.open_write_review()   // the review page of the App Store or Google Play
// rating.open_store()       // the app's information page in the store
```

## Automatic prompts

To keep the rating high and avoid asking too often (Apple allows three requests per year), prompt only after positive moments:

```v
// 1. each time the game starts
rating.record_session()

// 2. when a level is completed or a record is set
rating.record_event()

// 3. check the conditions; show the review if they are met
if rating.prompt_review_if_ready() {
	println('The review dialog was triggered')
}
```

### Keep the counters between launches

Save the counters in `core.Store` so they survive a restart:

```v
// save (the timestamp is stored as a float, because store has no 64-bit integer type)
sess, evts, prmpts, ts, rated := rating.export_state()
store.set_int('rating_sessions', sess)
store.set_int('rating_events', evts)
store.set_int('rating_prompts', prmpts)
store.set_f64('rating_last_ts', f64(ts))
store.set_bool('rating_has_rated', rated)
store.save() or {}

// restore, once at startup
rating.restore_state(
	store.get_int('rating_sessions', 0),
	store.get_int('rating_events', 0),
	store.get_int('rating_prompts', 0),
	i64(store.get_f64('rating_last_ts', 0)),
	store.get_bool('rating_has_rated', false),
)
```

## API

| Function | Description |
|---|---|
| `rating.init(cfg Config)` | Initialize with the platform configuration |
| `rating.request_review()` | Show the native in-app review dialog (StoreKit or Play In-App Review) |
| `rating.open_store()` | Open the app's information page in the store |
| `rating.open_write_review()` | Open the page to write a review and give stars directly |
| `rating.is_available()` | Whether in-app review is supported on this device |
| `rating.poll_result()` | Result of the last asynchronous review request: `.none`, `.completed` or `.failed` |
| `rating.record_session()` | Increase the session counter |
| `rating.record_event()` | Increase the positive-event counter (level won, record set) |
| `rating.should_prompt_review()` | Whether the player meets all conditions for a prompt |
| `rating.prompt_review_if_ready()` | Show the review if the conditions are met; returns whether it was shown |
| `rating.mark_rated()` | Mark the player as rated, so it is not asked again |
| `rating.export_state()` | Counters and timestamp, to save in the store |
| `rating.restore_state(...)` | Restore the counters from the store |

## Limitations

- Apple and Google decide whether the review dialog actually appears; a request may be silently ignored.
- The Android in-app review needs the review library from the install script. Without it, the module uses the store intent.
- The review result is not reported back on every platform: check `poll_result()` for what was reported.

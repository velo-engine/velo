# Game services module (`gameservices`)

Leaderboards for Velo games, so players can compare high scores.

- **Android:** Google Play Games Services v2 (`com.google.android.gms:play-services-games-v2`). Play Games signs in most players automatically, so no "Sign in with Google" button is needed.
- **iOS:** Game Center (GameKit). No external SDK.
- **Desktop and tests:** mock mode. The best score of each leaderboard is kept in memory.

Scores submitted before the player signs in are kept (the best score of each leaderboard) and sent automatically after sign-in. Both services keep only each player's best score, so submitting every result is safe.

Repository: [velo-engine/velo-game-services](https://github.com/velo-engine/velo-game-services). Module import: `gameservices`.

## Setup

### Install the module

See [Installing a module](README.md#installing-a-module). Add `'gameservices'` to `dependencies` in `v.mod`:

```v
dependencies: ['admob', 'rating', 'fbshare', 'gameservices']
```

### Create the leaderboards in the consoles

**Google Play Console**: your app → *Play Games Services* → *Setup and management*.

1. *Configuration*: create a Play Games project and link it to the app. Note the **Project ID** (a number such as `123456789012`).
2. *Credentials*: add an Android credential with the package name and the **SHA-1 of the signing key**. Add both the upload key and Google Play's App Signing key. Without this, sign-in always fails.
3. *Leaderboards*: create a leaderboard and note its **Leaderboard ID** (a string such as `CgkI...EAIQAQ`).
4. *Testers*: add test accounts while the project is not published.

**App Store Connect**: your app → *Services* (or *Features*) → *Game Center*.

1. Enable the **Game Center** capability for the App ID at developer.apple.com, then recreate the provisioning profile. Velo takes the entitlement from the profile.
2. Create a leaderboard (*Classic*, *Best score*, sorted *High to Low*) and set its **Leaderboard ID**, for example `gold_digger.best_level`.

### Android

```bash
python3 tools/install.py android --project /path/to/your/game --app-id 123456789012
```

`--app-id` can be omitted if `velo.toml` contains `app_id_android` in the `[game_services]` table.

The first run adds `play-services-games-v2` to `android/deps.json` and then stops. It asks you to run `fetch_deps.py` from `velo-admob` (which downloads every library listed in `deps.json`), and then run `install.py` again. After that the script:

- copies `GameServicesBridge.java` into `<game>/android/deps/src/io/velo/gameservices/`
- writes the Project ID as a string resource in `android/deps/res/zz_velo_gameservices/`
- adds `<meta-data android:name="com.google.android.gms.games.APP_ID" …/>` to `manifest_application.xml`, between the `<!-- velo-gameservices:begin/end -->` markers

> **Note:** `fetch_deps.py` from `velo-admob` **deletes and recreates** `android/deps/`. Before an Android build, `velo` runs the `tools/install.py` of the modules in `v.mod` (this module and `fbshare`), so you normally do not need to run these scripts by hand. If `app_id_android` is not set, the script skips the setup and leaderboards are off on Android.

Without this step, `auth_state()` returns `.failed`, and logcat shows `GameServicesBridge not found` or `Play Games SDK could not start`.

### iOS

Only the Game Center capability described above is needed. The module links `GameKit` itself.

## Usage

```v
import gameservices

// at startup
gameservices.init(gameservices.Config{
	auto_sign_in: true   // Android: silent sign-in check; iOS: show the Game Center sheet if not signed in
	debug:        false
})

// at the end of a level: submit the score (the service keeps only the best)
gameservices.submit_score('CgkIxxxxxxxxEAIQAQ', 12)

// open a leaderboard, or the list of all leaderboards
gameservices.show_leaderboard('CgkIxxxxxxxxEAIQAQ')
gameservices.show_all_leaderboards()

// status
if gameservices.is_signed_in() {
	println('Hello ${gameservices.player_name()}')
}
```

The leaderboard screen belongs to the system (Play Games or Game Center). It shows the player's rank, the global top list, friends, and filters for today, this week or all time.

## API

| Function | Returns | Description |
|---|---|---|
| `init(cfg Config)` | – | Configure and start the sign-in check |
| `sign_in()` | – | Show the sign-in UI if the player is not signed in |
| `auth_state()` | `AuthState` | `.unknown`, `.signing_in`, `.signed_in`, `.signed_out` or `.failed` |
| `is_signed_in()` | `bool` | Whether the player is signed in |
| `player_name()` | `string` | Display name (Play Games) or alias (Game Center) |
| `submit_score(id, score i64)` | `bool` | Submit a score; if not signed in, it is kept and sent after sign-in |
| `show_leaderboard(id)` | `bool` | Open one leaderboard (use `''` for all); signs in first if needed |
| `show_all_leaderboards()` | `bool` | Open the list of all leaderboards |
| `is_mock()` | `bool` | `true` on desktop and in tests |

On iOS, if the player has dismissed the Game Center sheet, iOS does not show a new one during the same run of the game. The player then signs in from *Settings > Game Center*.

## Testing

```bash
v test .
```

## Limitations

- Sign-in depends on the platform. The player must be signed in to Play Games or Game Center.
- Leaderboards must exist in the consoles before the IDs work.
- Android needs the Project ID and the SHA-1 credentials set up in the Play Console.

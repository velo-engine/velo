# Facebook share module (`fbshare`)

Share images and text to Facebook from a Velo game. The module does **not** need the Facebook SDK, an App ID or a client token.

- **Android:** sends an `Intent.ACTION_SEND` straight to the Facebook app (`com.facebook.katana`, or `com.facebook.lite`). If Facebook is not installed, it can open the system share chooser. Images are copied to `cache/fbshare/` and served through `ShareFileProvider`, a read-only ContentProvider that does not depend on androidx.
- **iOS:** opens the system share sheet (`UIActivityViewController`) with the image and text. If the Facebook app is installed, Facebook appears in the sheet. iPad (popover) and Simulator are supported.
- **Desktop and tests:** mock mode. It records what was shared and returns `.completed`.

Repository: [velo-engine/velo-facebook-share](https://github.com/velo-engine/velo-facebook-share). Module import: `fbshare`.

## Facebook's text rules

Facebook's [Platform Policy](https://developers.facebook.com/policy/) does not allow apps to pre-fill a post. The Facebook app, and the Facebook SDK, **drop the text when an image is shared**. The module handles this:

1. Text is **copied to the clipboard** (`copy_text_to_clipboard: true`, on by default), so the player can paste it into the post. Show a message such as "Text copied, paste it into your post".
2. If only a link is shared (`share_text('', url)`, or text with a `url`), Facebook keeps the link and shows a preview.
3. Other apps in the share chooser (Messenger, Zalo, Telegram, ...) receive the full text.

## Setup

### Install the module

See [Installing a module](README.md#installing-a-module). Add `'fbshare'` to `dependencies` in `v.mod`.

### Android

Copy the Java classes and the manifest entries into the game:

```bash
python3 tools/install.py android --project /path/to/your/game
```

The script:

- copies `FbShareBridge.java` and `ShareFileProvider.java` into `<game>/android/deps/src/io/velo/fbshare/`
- adds a `<queries>` entry to `manifest_permissions.xml`, so Android 11+ can see the Facebook app
- adds a `<provider … android:authorities="${applicationId}.fbshare">` entry to `manifest_application.xml`

These entries are kept between `<!-- velo-fbshare:begin/end -->` markers, so the script can run any number of times.

> **Note:** `fetch_deps.py` from `velo-admob` and `velo-rating` **overwrites** both manifest files. Run `tools/install.py` again after running those scripts.

Without this step, `share()` returns `false` and logcat shows `FbShareBridge not found`.

### iOS

Nothing extra is needed for sharing. To make `is_facebook_installed()` return the correct value, `Info.plist` must contain:

```xml
<key>LSApplicationQueriesSchemes</key>
<array><string>fb</string></array>
```

Velo does not yet provide a way to add this key. Without it, `is_facebook_installed()` always returns `false` on iOS. Sharing still works.

## Usage

```v
import fbshare

// at startup
fbshare.init(fbshare.Config{
	copy_text_to_clipboard: true       // copy the text to the clipboard (Facebook drops pre-filled text)
	fallback_to_chooser:    true       // Android: open the share chooser if Facebook is not installed
	chooser_title:          'Share'    // Android: the chooser title
	focus_share_sheet:      true       // iOS: hide Print, Assign to contact, Reading List, ...
	debug:                  true
})

// share an image file (absolute path, or a path relative to the game's assets/)
fbshare.share_image('images/share_card.png', 'I just dug up 1000 gold in Gold Digger!')

// share image bytes (PNG or JPEG), e.g. a screenshot
fbshare.share_image_data(png_bytes, 'New record!')

// share text with a link (Facebook shows a preview of the link)
fbshare.share_text('Play Gold Digger with me', 'https://play.google.com/store/apps/details?id=com.example.golddigger')

// everything together
fbshare.share(fbshare.ShareContent{
	text:       'Level 12 complete!'
	url:        'https://apps.apple.com/app/id6738912345'
	image_path: 'images/level_clear.png'
})
```

### Reading the result

Call `poll_result()` every frame, or when the game returns to the foreground:

```v
match fbshare.poll_result() {
	.opened    { /* Android: the Facebook app or the chooser was opened */ }
	.completed { /* iOS: the player shared, so a reward can be given */ }
	.cancelled { /* iOS: the player closed the sheet */ }
	.failed    { /* could not open: bad image, missing bridge, no app */ }
	.none      {}
}
```

> Android **does not report** whether the player actually posted. The Facebook app returns nothing. If you reward sharing, reward on `.opened`. Facebook's policy forbids requiring or rewarding shares (*incentivized sharing*), so check that policy before doing this.

## API

| Function | Returns | Description |
|---|---|---|
| `init(cfg Config)` | – | Configure the module |
| `share(c ShareContent)` | `bool` | Open the share UI; `false` if it could not open |
| `share_image(path, text)` | `bool` | Share a PNG or JPEG file |
| `share_image_data(data []u8, text)` | `bool` | Share PNG or JPEG bytes |
| `share_text(text, url)` | `bool` | Share text and/or a link |
| `poll_result()` | `ShareResult` | Result of the last share; returns `.none` after it has been read |
| `is_facebook_installed()` | `bool` | Whether the Facebook or Facebook Lite app is installed |
| `is_mock()` | `bool` | `true` on desktop and in tests |

## Testing

```bash
v test .
```

## Limitations

- Android cannot confirm that a post was made.
- On iOS, `is_facebook_installed()` needs the `LSApplicationQueriesSchemes` key, which Velo does not add yet.
- Pre-filled post text is not supported by Facebook; use the clipboard.

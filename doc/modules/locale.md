# Locale module (`locale`)

The `locale` module reads the **device language** and translates text from a table. It complements the engine's built-in [localization](../guide/localization.md) (`locales/*.txt` files): use this module when you want the catalog in code and device-language detection for each platform.

- **Android:** `AConfiguration` of NativeActivity, for example `vi-VN` or `ja-JP`.
- **iOS and macOS:** `CFLocaleCopyPreferredLanguages()` (the first preferred language).
- **Web, Linux and Windows:** `core.system_language()` (browser language, `LANG`, ...).

No Java bridge and no external library are needed. `#flag -framework CoreFoundation` is added automatically on Apple platforms.

Repository: [velo-engine/velo-locale](https://github.com/velo-engine/velo-locale). Module import: `locale`.

## Setup

Link the module into V's module path, then add `'locale'` to `dependencies` in your game's `v.mod`:

```bash
cd velo-locale
v link                 # or: ln -s /path/to/velo-locale ~/.vmodules/locale
```

## Usage

```v
import locale

const catalog = locale.Catalog{
	languages: [
		locale.Language{ code: 'en', name: 'English', flag: 'flag_en' }, // index 0 = the source language
		locale.Language{ code: 'es', name: 'Español', flag: 'flag_es', table: {
			'PLAY':     'JUGAR'
			'Level {}': 'Nivel {}'
		} },
	]
}

// at startup: store the device language in the store under 'device_lang'
catalog.detect_device(mut scene.store)

// current language: the player's choice ('lang'), otherwise the device language
i := catalog.current_index(scene.store)
catalog.translate(i, 'PLAY')                // 'JUGAR' when Spanish is current
catalog.translate_f(i, 'Level {}', ['5'])   // 'Nivel 5'
catalog.localize_labels(i, scene.root)      // re-translate every Label whose text is a known key, in any language
catalog.choose(mut scene.store, 1)          // the player picks Español
```

Other helpers:

- `locale.device_language()` returns e.g. `'ja-JP'`.
- `locale.device_base_language()` returns e.g. `'ja'`.
- `locale.normalize('pt_BR.UTF-8')` returns `'pt-br'`.
- `locale.base_language(code)` returns the base language of a code.

`index_of(code)` prefers an exact match (`pt-br`), then the base language (`pt`), and returns `0` if neither exists. The store keys can be changed with `lang_key` and `device_key`. In tests, `catalog.missing_keys()` lists keys without a translation.

## Module or engine localization?

| | Engine (`locales/*.txt`) | `locale` module |
|---|---|---|
| Where the text lives | Asset files | V source code (`const`) |
| Labels | `text_key` on a Label updates automatically | `localize_labels` after a language change |
| Device language | From `LC_ALL`/`LANG` on desktop; `app.new` language on phones and web | Per platform, through the native API |
| Plurals | Yes (`.one`, `.other`, ...) | No (use `translate_f`) |

You can use either or both.

## Testing

```bash
VFLAGS="-path @vlib|$(dirname "$(velo home)")|@vmodules" v test .
```

## Limitations

- No per-language font. The font must contain the glyphs of every language (for example, CJK needs a font that has them).
- No plural rules. Put plural forms in the table as separate keys.

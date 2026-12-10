# Localization

Translations live in one text file per language, in the assets: `locales/<code>.txt`, with a lower-case code such as `en`, `vi` or `pt-br`.

```
# comment
menu.play = Play
greeting = Hello, {name}!\nWelcome back
coins.one = {n} coin
coins.other = {n} coins
```

## Language selection

At startup the app picks the first of these that exists:

1. The saved choice (`language` in `scene.store`).
2. The system language (`LC_ALL` / `LANG` on desktop; on phones and the web, the `language` option of `app.new`, default `en`).
3. Any available table.

A key missing from the current language falls back to `en`. For `pt-br`, the fallback is `pt` first. A key missing everywhere shows the key itself and is reported once on stderr.

## Using translations in code

```v
mut loc := c.scene().locale
loc.tr('menu.play')                          // "Play"
loc.tr_args('greeting', {'name': 'An'})      // fills {name} placeholders
loc.tr_n('coins', 3)                         // plural form for the language (.one .few .many .other); {n} = the number
loc.set_language('vi')                       // switches at once and saves the choice; false if there is no such table
loc.languages()                              // ['en', 'vi'], for a language menu
```

A `Label` with `text_key = "menu.play"` shows the translation and updates by itself when the language changes. Its `text` is kept as a placeholder for an unknown key, and in the editor.

Editing a `locales/*.txt` file reloads it while the game runs.

## Limitations

- There is no per-language font. The default font must contain the glyphs you need. For example, CJK text needs a `font_path` that includes them.
- Plural rules cover the common languages only (`core.plural_category`).

For a catalog defined in code, with device-language detection, see the [velo-locale module](../modules/locale.md).

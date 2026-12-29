# Localizing Haru

Haru uses the system app language and English as the development language. Localization is partial. The catalog includes untranslated strings so a translator can see work remaining. An English sentence appearing as a key does not mean that the sentence has been translated. Code that passes runtime strings verbatim still requires a source audit.

## Locale policy

The starting list comes from [capture language fixtures](../../crates/haru-input/tests/languages.tsv). The UI distinguishes two Chinese scripts and two Portuguese variants. These choices do not limit the user's region, keyboard, search language, calendar or time zone.

| Apple | Browser | Language |
| --- | --- | --- |
| en, ko, ja | same | English, Korean, Japanese |
| zh-Hans, zh-Hant | zh_CN, zh_TW | Simplified and Traditional Chinese |
| pt-BR, pt-PT | pt_BR, pt_PT | Brazilian and European Portuguese |
| es, fr, de, it, nl | same | Spanish, French, German, Italian, Dutch |
| ru, ar, hi | same | Russian, Arabic, Hindi |
| vi, th, tr, id | same | Vietnamese, Thai, Turkish, Indonesian |

Keep passing the user's regional locale and time zone to Rust. For example, US and British users can both select English and have different interpretations of 03/04. Keep identifiers, action names, JSON, URL routes and stored dates stable. Display a separate label for enum values. User-written titles, tags, search terms and imported content stay verbatim.

## Apple workflow

Open the workspace and edit [Localizable.xcstrings](../../apple/Localization/Localizable.xcstrings) in Xcode. All apps and extensions compile the shared sources into their own executables. Each therefore needs the table in its own main bundle.

- Use SwiftUI literals for controls and `String(localized:)` where a plain string is required. Prefer `LocalizedStringResource` for reusable UI that can defer resolution to the view. For ambiguous words, supply a distinct key with a readable English default and a translator comment.
- Interpolate values into a complete sentence. For counts, choose **Vary by Plural** in Xcode. Preserve placeholder types and use positional arguments to reorder them. Use native date and number format styles for display.
- The shared starter translations are manually managed so a build of one target cannot retire a key used by another. Xcode extracts new literals during builds. To merge compiler output from separate builds, run `./scripts/sync-localization.sh <Mac intermediates> <phone intermediates>` on Haru-only build directories containing .stringsdata files. The command preserves keys absent from a partial build. Review obsolete keys separately. Review diffs for debug UI, symbols and format strings before translation.
- Keep permission text in the matching InfoPlist catalog. The three iPhone apps have different usage descriptions. The Mac targets share a plist. Check the purpose against the actual feature before translating. Keep English text in sync with the plist.
- AppShortcuts catalogs separate Tasks from the two writing apps. Preserve exactly one `${applicationName}` per phrase. Test phrases with Product > App Shortcuts Preview and on supported Siri devices. The language list alone does not imply Siri availability.
- For translator handoff, use Xcode’s Export Localizations and Import Localizations, review shared entries once and resolve conflicting translations before importing another target’s changes.

## Browser workflow

The [clipper](../../browser/haru-clip) uses WebExtension messages, English fallback, and the browser’s writing direction. Keep message IDs aligned across locale directories. Preserve the English menu names in the import hint until those menus have matching translations. Captured text and URLs retain their original content.

## Verification

Run from the repository root with Xcode selected. Browser behavior tests use a current Node.js release.

```sh
python3 scripts/check-localization.py
node tests/localization/clip.mjs
node tests/platform/clip.mjs
node browser/haru-clip/task.test.mjs
```

The Python check is part of scripts/check.sh. It inspects target membership and locales, compiles the catalogs, and launches a temporary Foundation bundle for each language. The browser test mocks extension APIs. Neither check evaluates translation quality or layout.

Before release, have native speakers review translations in context, including permission prompts. Test an expanded pseudolanguage, right-to-left pseudolanguage and Arabic with mixed Latin titles, numbers and links. Check narrow windows, the largest accessibility text size, VoiceOver labels, notification text, widgets and Watch. Exercise CJK composition and compare US and British date entry. Test the installed clipper on an RTL page and an LTR page.

## References

- [Apple string catalogs and plurals](https://developer.apple.com/documentation/xcode/localizing-and-varying-text-with-a-string-catalog)
- [Apple purpose strings](https://developer.apple.com/documentation/uikit/requesting-access-to-protected-resources)
- [Apple right-to-left guidance](https://developer.apple.com/videos/play/wwdc2022/10107/)
- [Apple App Shortcuts phrase testing](https://developer.apple.com/forums/thread/804784)
- [Unicode CLDR plural categories](https://unicode.org/cldr/charts/latest/supplemental/language_plural_rules.html)
- [Chrome extension internationalization](https://developer.chrome.com/docs/extensions/reference/api/i18n)

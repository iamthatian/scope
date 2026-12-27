# Intelligent capture

In Tasks, type a title followed by details. For example, enter
`출시 검토 ~Haru #개발 !높음 내일 오후 3시 45분 동안 10분 전 알림`.
The project and tag must exist. A misspelled or ambiguous name stays in the
title. Use `~"Personal Projects"` and `#"Deep Work"` for spaces. Tap a
recognition chip to keep that phrase in the title. The separate draft
composer requires **Apply task details** and interprets only the first line.
The remaining lines stay in the task body.

| Input | Meaning |
| --- | --- |
| `!1`, `!high`, `!높음` | High |
| `!2`, `!medium`, `!보통` | Medium |
| `!3`, `!low`, `!낮음` | Low |
| `!0`, `!none`, `!없음` | Clear priority |
| `45분`, `45 min`, `45分`, `45分钟`, `45 minutos` | 45-minute duration |
| `1시간30분`, `1h 30min`, `1時間30分` | 90-minute duration |
| `10분 전 알림`, `remind me 10 minutes before` | Reminder relative to a schedule or deadline |
| `tomorrow at 3pm`, `내일 오후 3시` | Planned time |
| `by Friday` | Deadline |
| `every Monday`, `매주 월요일` | Weekly recurrence |
| `last Friday of every month`, `매월 마지막 금요일` | Monthly recurrence |
| `/blocked:"Review release"` | Prerequisite with a unique task title |

In Korean, `내일 오후 3시 45분` sets the clock to 3:45 PM tomorrow.
Use `내일 오후 3시 45분 동안` for a 45-minute task starting at 3 PM.
Durations support whole minutes and hours up to 24 hours. The unit vocabulary
covers Korean, English, Japanese, Chinese, Spanish, Portuguese, French, Italian,
German, Dutch, Russian, Arabic, Hindi, Vietnamese, Thai, Turkish and Indonesian.
Date and recurrence phrases remain English and Korean.

Existing task titles require **Apply details**. In writing surfaces, choose
a completion explicitly. Use `[[` to insert a reference, `/` for formatting,
`#` for a tag and `~` for a destination. Person suggestions come from
mentions already in local item names. They do not access Contacts.
Cross-app suggestions use identities already linked to local records.
Journal never participates in this cross-app lookup. Related items are
ranked by shared words. Duplicate suggestions use normalized title equality.

Search for `tomorrow with files` or `내일 #개발` and choose **Apply filters**.
The local model tag button appears only on supported Tasks installations.
It runs on explicit request and can only offer an existing tag for review.

## Integration

The common command registry exposes the following operations to native
clients and automation. Dates in results are seconds from Apple's 2001
reference epoch. Text offsets are UTF-16 units in the original text.

- `input` previews a string with a caller-provided candidate list, surface,
  optional caret, composition flag, dismissed offsets and IANA zone.
- `capturePreview` resolves against the authorized Tasks library without
  writing. `captureTask` creates a task from the same arguments. These require
  library-wide access. Preview and creation resolve dates independently.
- `quickAdd` with a stable requestID and parseZone is the retry-safe path.
  Receipts are checked before resolving relative dates. Omit parseZone
  for literal text. Parsed capture cannot be combined with append, batch,
  or explicit task metadata.

Run `cargo test --workspace --offline` for engine, storage and CLI/MCP tests.
Run `cargo test -p haru-input --release --test latency -- --ignored --nocapture`
for the Rust analysis benchmarks. These exclude UI, serialization and storage.
The native smoke mode `intelligentInput` uses a temporary Tasks library.

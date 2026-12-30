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
| `45분`, `45 min`, `45分`, `45分钟`, `45 minutos` | 45-minute estimate |
| `1시간30분`, `1h 30min`, `1時間30分` | 90-minute estimate |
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
The same languages work for dates, times, reminders and recurrence. The
parser runs locally and allows mixed-language entries.

## Scheduling examples

Combine the first two phrases in each row for a task due at 15:30
tomorrow with an alert at 15:20. The last two columns show separate examples.

| Language | Tomorrow at 15:30 | Alert 10 minutes before | Every Monday | Due Friday |
| --- | --- | --- | --- | --- |
| English | tomorrow at 3:30 pm | remind me 10 minutes before | every Monday | by Friday |
| Korean | 내일 오후 3시 30분 | 10분 전 알림 | 매주 월요일 | 금요일까지 |
| Japanese | 明日午後3時30分 | 10分前に通知 | 毎週月曜日 | 金曜日まで |
| Chinese | 明天下午3点30分 | 提前10分钟提醒 | 每周一 | 周五前截止 |
| Spanish | mañana a las 15:30 | recuérdame 10 minutos antes | cada lunes | para el viernes |
| Portuguese | amanhã às 15:30 | lembre-me 10 minutos antes | toda segunda-feira | até sexta-feira |
| French | demain à 15h30 | rappelle-moi 10 minutes avant | chaque lundi | avant le vendredi |
| German | morgen um 15:30 Uhr | erinnere mich 10 Minuten vorher | jeden Montag | bis Freitag |
| Italian | domani alle 15:30 | ricordami 10 minuti prima | ogni lunedì | entro venerdì |
| Dutch | morgen om 15:30 | herinner me 10 minuten van tevoren | elke maandag | voor vrijdag |
| Russian | завтра в 15:30 | напомни за 10 минут | каждый понедельник | до пятницы |
| Arabic | غدًا الساعة ٣:٣٠ مساءً | ذكرني قبل ١٠ دقائق | كل يوم الاثنين | بحلول الجمعة |
| Hindi | कल शाम ३:३० बजे | १० मिनट पहले याद दिलाना | हर सोमवार | शुक्रवार तक |
| Vietnamese | ngày mai lúc 15:30 | nhắc tôi trước 10 phút | mỗi thứ hai | trước thứ sáu |
| Thai | พรุ่งนี้เวลา ๑๕:๓๐ น. | เตือนล่วงหน้า ๑๐ นาที | ทุกวันจันทร์ | ภายในวันศุกร์ |
| Turkish | yarın saat 15:30 | 10 dakika önce hatırlat | her pazartesi | cuma gününe kadar |
| Indonesian | besok pukul 15.30 | ingatkan saya 10 menit sebelumnya | setiap hari Senin | paling lambat Jumat |

### How Haru resolves dates

- `45분` is an estimate. `45분 후` schedules the task 45 minutes from now.
  `45분 후 알림` sets a reminder. An offset such as `10분 전 알림` needs a
  task date. The offset is relative to the resolved start.
- A date alone is all-day. An explicit midnight is timed. A time alone uses its next occurrence.
  Weeks start on Monday. A bare weekday includes today. Next week starts
  on the following Monday. A month and day with no year use the next
  matching Gregorian date, including leap days.
- Use `2027-04-03` for unambiguous dates. For `03/04/2027`, the optional
  `locale` region selects March 4 in `en-US` and April 3 in `en-GB`.
  Without a region, ambiguous numeric dates stay in the title.
- Calendar dates use the supplied IANA time zone. A missing local time
  during a daylight-saving change returns an error. Repeated times use
  the earlier occurrence. Minute offsets count elapsed time.
- Try `every other Sunday`, `every Monday and Friday`, `매월 마지막 금요일`,
  `every month on the 15th`, or `every weekday at 9am for 5 times`.
  An end date such as `until January 15 2027` includes that day.
  Multiple selected weekdays use a one-week interval.
- Recognition uses a finite vocabulary and grammar. Use one date or range,
  reminder and recurrence per task. Check the preview for
  ambiguous words, unsupported expressions or overlapping instructions.

### Conversational capture

| Phrase | Result |
| --- | --- |
| `Remind me to call Dad tomorrow at half past three pm` | Call Dad, due and alerted at 15:30 tomorrow |
| `Review code for 45m` | Estimate of 45 minutes, no date |
| `Review code tomorrow 9-10am` | Timed range from 09:00 to 10:00 |
| `Canvas migration Jan 4-8 for 6h` | January 4 through 8 inclusive, six-hour estimate |
| `Review code tomorrow at 9am for 45m` | Timed range from 09:00 to 09:45 |
| `내일 점심 먹고` | Tomorrow at 13:00 |
| `dans une demi-heure` | 30 minutes from now |
| `by end of day` | Deadline at 17:00, using the next occurrence for a bare clock |
| `3 days before Christmas` | Three calendar days before the next December 25 |
| `다음 영업일` | Next business day in the device region |
| `US: 다음 공휴일` | Next US holiday, even on a device set to Korea |
| `매년 음력 1월 1일` | Korean lunar New Year, recalculated each year |

The implicit times for after lunch and end of day are 13:00 and 17:00.
Use an explicit time if those defaults do not match your schedule.

### Regional calendars

Supply a region in `locale` or put a two-letter prefix before a holiday or
business-day phrase. With neither, regional expressions stay in the title.
The language of the typed phrase is independent of the region. For example,
`US: Thanksgiving Day 2028` gives November 23, 2028. Named holidays use the
national calendar's local and English names. Some common festivals have
additional aliases. A festival date can differ from the public day off.

National data spans 2020–2035 for AE, AU, BR, CA, CN, DE, EG, ES, FR, GB,
HK, ID, IN, IT, JP, KR, MX, NL, PT, RU, SA, SG, TH, TR, TW, US and VN.
Weekend masks, recorded substitute holidays and exceptional working
weekends come from the offline snapshot. Future dates are projections.
Regional, school, employer and personal closures are outside this data.
A weekly weekday rule still selects Monday to Friday, including holidays.

### Explicit calendar dates

Use a calendar marker with a numeric year-month-day. Examples include
`hijri 1448-10-01`, `islamic civil 1448-10-01`, `solar hijri 1406-01-01`,
`hebrew 5788-01-01`, `शक 1949-01-01`, `พ.ศ. 2570-01-01`,
`令和9年1月1日` and `民國116年1月1日`. The Japanese eras supported are
Shōwa, Heisei and Reiwa. Modern Buddhist years start in 1941 CE here.
The Hebrew numbering follows ICU with Tishri as 1, 6 reserved for Adar I,
7 for Adar or Adar II and 8 for Nisan. `1 رمضان 1448` uses Umm al-Qura.
This calendar covers AH 1343–1500. Local religious observances may differ.

Korean `음력` selects Dangi. Chinese `农历` and generic `lunar` select the
Chinese calendar. Include a leap marker before a leap month, as in
`农历2023年闰2月1日`. Omitting the year in `음력 8월 15일` selects the next
occurrence. These tables and the Hebrew, Indian, Persian and Islamic civil
tables cover Gregorian 1900–2100. The stored instant uses the task time
zone. Annual rules retain the original calendar and skip a missing month
or day. The ordinary monthly rule uses Gregorian months. A date beyond
the available data cannot be advanced indefinitely.

### Updating and checking calendar data

Install the pinned Python dependencies in `scripts/calendar-requirements.txt`
in a development environment. Run `scripts/calendar-tables.py` on macOS
and `scripts/holiday-tables.py` with the same Python interpreter.
Then run `scripts/check-calendars.py` and
`cargo test --offline --locked -p haru-calendar -p haru-input -p haru-core`.
The application reads checked-in data. It needs neither Python nor a
network connection. ICU provides civil month starts, HijriDate provides
Umm al-Qura and python-holidays supplies the national calendars.
`scripts/test-calendar-phone.sh` installs the signed Debug Tasks app and
runs a read-only capture probe on an unlocked iPhone.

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

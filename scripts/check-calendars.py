"""Compare month boundaries with independent calendars used only by tests."""
from datetime import date, timedelta
from pathlib import Path
import struct
from convertdate import hebrew, indian_civil, islamic, persian
from korean_lunar_calendar import KoreanLunarCalendar
from lunardate import LunarDate

root = Path(__file__).resolve().parents[1] / 'crates/haru-calendar/src/data'
epoch = date(1970, 1, 1)
korean = KoreanLunarCalendar()


def korean_date(y, m):
    assert korean.setLunarDate(y, m % 128, 1, m >= 128)
    return date.fromisoformat(korean.SolarIsoFormat())


def hebrew_date(y, m):
    # ICU's Tishri-first month numbers reserve 6 for Adar I.
    if m == 7:
        m = 13 if hebrew.leap(y) else 12
    else:
        m = m + 6 if m < 7 else m - 7
    return date(*hebrew.to_gregorian(y, m, 1))


checks = {
    'dangi': (1900, 2049, korean_date),
    'chinese': (2020, 2035, lambda y, m: LunarDate(y, m % 128, 1, m >= 128).to_solar_date()),
    'hebrew': (5600, 6000, hebrew_date),
    'indian': (1941, 1957, lambda y, m: date(*indian_civil.to_gregorian(y, m, 1))),
    'islamic-civil': (1441, 1457, lambda y, m: date(*islamic.to_gregorian(y, m, 1))),
    'persian': (1398, 1414, lambda y, m: date(*persian.to_gregorian(y, m, 1))),
}
for name, (first, last, reference) in checks.items():
    count = 0
    data = (root / (name + '.bin')).read_bytes()
    for y, m, length, offset in struct.iter_unpack('<HBBi', data):
        if first <= y <= last:
            actual = epoch + timedelta(days=offset)
            expected = reference(y, m)
            assert actual == expected, (name, y, m, actual, expected)
            count += 1
    assert count
    print(name, count, 'month starts passed')

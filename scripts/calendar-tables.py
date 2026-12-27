"""Regenerate monthly boundaries from macOS ICU. No ICU symbols ship in Haru."""
import ctypes as c
import datetime as dt
from pathlib import Path
import struct

out = Path(__file__).resolve().parents[1] / "crates/haru-calendar/src/data"
out.mkdir(exist_ok=True)
icu = c.CDLL("/usr/lib/libicucore.dylib")
icu.ucal_open.restype = c.c_void_p
icu.ucal_getType.restype = c.c_char_p
epoch = dt.date(1970, 1, 1)


def generate(name):
    status = c.c_int()
    err = c.byref(status)
    cal = c.c_void_p(icu.ucal_open("UTC".encode("utf-16-le"), 3,
                                   f"en@calendar={name}".encode(), 0, err))
    assert cal and status.value <= 0 and icu.ucal_getType(cal, err).decode() == name

    def get(field):
        value = icu.ucal_get(cal, field, err)
        assert status.value <= 0
        return value

    def set_day(day):
        icu.ucal_setMillis(cal, c.c_double(day * 86400000 + 43200000), err)
        assert status.value <= 0

    data = bytearray()
    lunar_year = 1899
    day = (dt.date(1900, 1, 1) - epoch).days
    set_day(day)
    day -= get(5) - 1
    while day < (dt.date(2101, 1, 1) - epoch).days:
        set_day(day)
        assert get(5) == 1
        year = get(1)
        month = get(2) + 1
        if name in ("chinese", "dangi"):
            # Name the lunar year by the Gregorian year of its first month.
            year = (epoch + dt.timedelta(days=day + 60)).year if month == 1 else lunar_year
            lunar_year = year
            month += get(22) * 128
        icu.ucal_add(cal, 2, 1, err)
        end = round((icu.ucal_getMillis(cal, err) - 43200000) / 86400000)
        assert 28 <= end - day <= 31
        data.extend(struct.pack("<HBBi", year, month, end - day, day))
        day = end
    icu.ucal_close(cal)
    (out / (name + ".bin")).write_bytes(data)
    print(name, len(data) // 8)


icu.ucal_getMillis.restype = c.c_double
for kind in ["chinese", "dangi", "islamic-civil", "hebrew", "persian", "indian"]:
    generate(kind)

# Use the published Saudi month series rather than ICU's extrapolation.
from hijridate import Hijri
from importlib.metadata import version
assert version('hijridate') == '2.7.0'
data = bytearray()
for year in range(1343, 1501):
    for month in range(1, 13):
        start = Hijri(year, month, 1)
        data.extend(struct.pack("<HBBi", year, month, start.month_length(),
                                (start.to_gregorian() - epoch).days))
(out / "islamic-umalqura.bin").write_bytes(data)

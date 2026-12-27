"""Generate the offline national holiday index with python-holidays 0.111."""
import datetime as dt
import unicodedata
from collections import defaultdict
from pathlib import Path
import holidays

assert holidays.__version__ == '0.111'
root = Path(__file__).resolve().parents[1] / 'crates/haru-calendar/src/data'
epoch = dt.date(1970, 1, 1)
regions = 'US GB CA AU KR JP CN TW HK SG ES MX PT BR FR DE IT NL RU AE SA EG IN VN TH TR ID'.split()
names = defaultdict(set)
with (root / 'holidays.txt').open('w') as out:
    for country in regions:
        for year in range(2020, 2036):
            native = holidays.country_holidays(country, years=year, expand=False)
            assert native, (country, year)
            def offsets(days):
                return ','.join(str((d - epoch).days) for d in sorted(days) if d.year == year)
            mask = sum(1 << d for d in native.weekend)
            if country == 'AE' and year < 2022:
                mask = 48
            print(country, year, mask, offsets(native), offsets(native.weekend_workdays), sep='|', file=out)
            for h in (native, holidays.country_holidays(country, years=year, language='en_US', expand=False)):
                for d in h:
                    if d.year != year:
                        continue
                    for name in h.get_list(d):
                        name = unicodedata.normalize('NFKC',name).lower().replace('’',"'").replace(' (estimated)','')
                        if len(name) >= 3 and '(' not in name and '|' not in name:
                            names[name, country].add((d - epoch).days)
with (root / 'names.txt').open('w') as out:
    for (name, country), days in sorted(names.items()):
        print(name, country, ','.join(map(str,sorted(days))), sep='|', file=out)

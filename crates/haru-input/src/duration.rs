//! Duration expressions are local to task capture. Return the number of original
//! words consumed so dismissal and highlighting preserve the user's spelling.

fn scale(unit: &str) -> Option<u32> {
    Some(match unit {
        "min" | "mins" | "minute" | "minutes" | "분" | "分" | "分間" | "分钟" | "分鐘"
        | "minuto" | "minutos" | "minuti" | "minuten" | "minuut" | "мин" | "минута" | "минуты"
        | "минут" | "دقيقة" | "دقائق" | "मिनट" | "phút" | "นาที" | "dakika" | "menit" => {
            1
        }
        "h"
        | "hr"
        | "hrs"
        | "hour"
        | "hours"
        | "시간"
        | "時間"
        | "小时"
        | "小時"
        | "hora"
        | "horas"
        | "ora"
        | "ore"
        | "heure"
        | "heures"
        | "std"
        | "stunde"
        | "stunden"
        | "uur"
        | "uren"
        | "ч"
        | "час"
        | "часа"
        | "часов"
        | "ساعة"
        | "ساعات"
        | "घंटा"
        | "घंटे"
        | "giờ"
        | "ชั่วโมง"
        | "saat"
        | "jam" => 60,
        _ => return None,
    })
}

fn digit(c: char) -> Option<u32> {
    match c {
        '０'..='９' => Some(c as u32 - '０' as u32),
        '٠'..='٩' => Some(c as u32 - '٠' as u32),
        '۰'..='۹' => Some(c as u32 - '۰' as u32),
        '०'..='९' => Some(c as u32 - '०' as u32),
        '๐'..='๙' => Some(c as u32 - '๐' as u32),
        _ => c.to_digit(10),
    }
}

fn number(s: &str) -> Option<(u32, &str)> {
    let end = s.find(|c| digit(c).is_none()).unwrap_or(s.len());
    if end == 0 {
        return None;
    }
    let n = s[..end]
        .chars()
        .try_fold(0u32, |n, c| n.checked_mul(10)?.checked_add(digit(c)?))?;
    Some((n, &s[end..]))
}

// One component may be "45분", "45 분", or the first half of "1시간30분".
fn component<'a>(s: &'a str, following: &[&'a str]) -> Option<(u32, u32, usize, &'a str)> {
    let (value, suffix) = number(s)?;
    let (unit, extra) = if suffix.is_empty() {
        (*following.first()?, 1)
    } else {
        (suffix, 0)
    };
    let end = unit.find(|c| digit(c).is_some()).unwrap_or(unit.len());
    let (name, rest) = unit.split_at(end);
    let factor = if name == "m" && extra == 0 {
        1
    } else {
        scale(name)?
    };
    Some((value, factor, extra, rest))
}

fn amount(w: &[&str]) -> Option<(u32, usize)> {
    let (v, factor, extra, rest) = component(w.first()?, &w[1..])?;
    let mut total = v.checked_mul(factor)?;
    let mut count = 1 + extra;
    if factor == 60 {
        let connector = usize::from(matches!(
            w.get(count),
            Some(&("and" | "et" | "y" | "und" | "e"))
        ));
        let next = count + connector;
        let second = if !rest.is_empty() {
            Some((component(rest, &w[count..])?, count))
        } else {
            w.get(next)
                .and_then(|s| component(s, &w[next + 1..]))
                .map(|c| (c, next + 1))
        };
        if let Some(((m, 1, used, ""), end)) = second {
            // A following reminder is a separate expression, e.g. "1시간 10분 전 알림".
            if !rest.is_empty() || !relative(&w[end + used..]) {
                if m >= 60 {
                    return None;
                }
                count = end + used;
                total = total.checked_add(m)?;
            }
        } else if !rest.is_empty() {
            return None;
        }
    } else if !rest.is_empty() {
        return None;
    }
    (1..=1440).contains(&total).then_some((total, count))
}

fn relative(w: &[&str]) -> bool {
    matches!(
        w.first(),
        Some(
            &("전"
                | "후"
                | "뒤"
                | "전에"
                | "후에"
                | "뒤에"
                | "before"
                | "after"
                | "ago"
                | "later"
                | "avant"
                | "antes"
                | "prima"
                | "vor"
                | "раньше"
                | "前"
                | "后"
                | "後")
        )
    )
}

pub fn parse(words: &[&str]) -> Option<(u32, usize, bool)> {
    let prefix = match words {
        ["remind", "me", ..] => 2,
        ["for" | "durante" | "pendant" | "für" | "per", ..] => 1,
        _ => 0,
    };
    let w = &words[prefix..];
    let first = *w.first()?;
    digit(first.chars().next()?)?;
    // Strip Korean, Chinese and Japanese particles only when the complete
    // expression matches, keeping an orphaned relative time literal.
    for (suffix, following, alarm) in [
        ("前に通知", None, true),
        ("前提醒", None, true),
        ("전알림", None, true),
        ("전", Some("알림"), true),
        ("전에", Some("알림"), true),
        ("동안", None, false),
    ] {
        if let Some(stem) = first.strip_suffix(suffix) {
            if following.is_some() && w.get(1).copied() != following {
                return None;
            }
            let (value, _) = amount(&[stem])?;
            return Some((value, prefix + 1 + usize::from(following.is_some()), alarm));
        }
    }
    let (value, used) = amount(w)?;
    let n = prefix + used;
    let tail = &words[n..];
    if prefix == 2 {
        return tail
            .starts_with(&["before"])
            .then_some((value, n + 1, true));
    }
    match tail {
        ["전" | "전에", "알림", ..] | ["前", "提醒" | "通知", ..] => {
            Some((value, n + 2, true))
        }
        ["전알림" | "前提醒" | "前に通知", ..] => Some((value, n + 1, true)),
        ["동안", ..] => Some((value, n + 1, false)),
        _ if relative(tail) => None,
        _ => Some((value, n, false)),
    }
}

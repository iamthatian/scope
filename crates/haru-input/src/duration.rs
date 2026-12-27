//! Duration expressions are local to task capture. Return the number of original
//! words consumed so dismissal and highlighting preserve the user's spelling.

pub(crate) fn scale(unit: &str) -> Option<u32> {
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

pub(crate) fn digit(c: char) -> Option<u32> {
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

pub(crate) fn amount(w: &[&str]) -> Option<(u32, usize)> {
    let (v, factor, extra, rest) = component(w.first()?, &w[1..])?;
    let mut total = v.checked_mul(factor)?;
    let mut count = 1 + extra;
    if factor == 60 {
        let connector = usize::from(matches!(w.get(count), Some(&"JOIN")));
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
    matches!(w.first(), Some(&("BEFORE" | "LATER" | "LEAD" | "ago")))
}

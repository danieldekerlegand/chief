//! Times, as seconds since 1970.

use std::time::{SystemTime, UNIX_EPOCH};

/// A time this far ahead of the reader's clock was written by a wrong one.
pub const SKEW: i64 = 5 * 60;

pub fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
}

/// Read an RFC 3339 time, or a bare date as its midnight in UTC. Trackers are
/// written by scripts and by hand, so anything else is no time at all.
pub fn parse(text: &str) -> Option<i64> {
    let b = text.trim().as_bytes();
    let num = |from: usize, to: usize| -> Option<i64> {
        let digits = b.get(from..to)?;
        digits.iter().all(u8::is_ascii_digit).then(|| digits.iter().fold(0, |n, d| n * 10 + i64::from(d - b'0')))
    };
    let is = |at: usize, wanted: &[u8]| b.get(at).is_some_and(|c| wanted.contains(c));
    let (year, month, day) = (num(0, 4)?, num(5, 7)?, num(8, 10)?);
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    let days = match month {
        2 if leap => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        1..=12 => 31,
        _ => return None,
    };
    if !is(4, b"-") || !is(7, b"-") || !(1..=days).contains(&day) {
        return None;
    }
    // Howard Hinnant's days_from_civil: years start in March, so a leap day is last.
    let y = if month <= 2 { year - 1 } else { year };
    let of_year = (153 * ((month + 9) % 12) + 2) / 5 + day - 1;
    let era = y.div_euclid(400);
    let of_era = y.rem_euclid(400);
    let date = (era * 146_097 + of_era * 365 + of_era / 4 - of_era / 100 + of_year - 719_468) * 86_400;
    if b.len() == 10 {
        return Some(date);
    }
    let (hour, minute, second) = (num(11, 13)?, num(14, 16)?, num(17, 19)?);
    if !is(10, b"Tt ") || !is(13, b":") || !is(16, b":") || hour > 23 || minute > 59 || second > 60 {
        return None;
    }
    let mut at = 19;
    if is(at, b".") {
        at += 1;
        let fraction = b[at..].iter().take_while(|c| c.is_ascii_digit()).count();
        if fraction == 0 {
            return None;
        }
        at += fraction;
    }
    let offset = match b.get(at)? {
        b'Z' | b'z' if b.len() == at + 1 => 0,
        sign @ (b'+' | b'-') if b.len() == at + 6 && is(at + 3, b":") => {
            let (h, m) = (num(at + 1, at + 3)?, num(at + 4, at + 6)?);
            if h > 23 || m > 59 {
                return None;
            }
            (h * 3600 + m * 60) * if *sign == b'-' { -1 } else { 1 }
        }
        _ => return None,
    };
    Some(date + hour * 3600 + minute * 60 + second - offset)
}

#[cfg(test)]
mod tests {
    use super::parse;

    #[test]
    fn reads_the_times_trackers_and_chief_write() {
        for (text, want) in [
            ("1970-01-01T00:00:00Z", 0),
            ("2026-12-25T01:31:31+00:00", 1_798_162_291),
            ("2026-12-25T01:31:31.123456Z", 1_798_162_291),
            ("2026-12-24T17:31:31-08:00", 1_798_162_291),
            ("2026-12-25T07:01:31+05:30", 1_798_162_291),
            ("2024-02-29", 1_709_164_800),
            ("2000-03-01T00:00:00Z", 951_868_800),
        ] {
            assert_eq!(parse(text), Some(want), "{text}");
        }
    }

    #[test]
    fn anything_else_is_no_time() {
        for text in [
            "", "soon", "2026", "2026-13-01", "2026-02-29", "2026-12-25T", "2026-12-25T01:31:31",
            "2026-12-25T25:00:00Z", "2026-12-25T01:31:31.Z", "2026-12-25T01:31:31Zjunk", "2026-12-25T01:31:31+0000",
            "２０２６-12-25", "-026-12-25", "2026/12/25",
        ] {
            assert_eq!(parse(text), None, "{text:?}");
        }
    }
}

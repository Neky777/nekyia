//! Dependency-free parsing of explicit rate-limit retry signals.

/// Returns the retry delay in whole seconds, or `None` when the message does
/// not contain a recognized, valid retry signal.
///
/// A valid timestamp that is not in the future produces a zero-second delay.
pub fn retry_delay_secs(message: &str, now: u64) -> Option<u64> {
    let lower = message.to_ascii_lowercase();

    for (index, _) in lower.match_indices("retry-after") {
        if !has_left_boundary(&lower, index) {
            continue;
        }
        if let Some(delay) = retry_after_at(message, &lower, index, now) {
            return Some(delay);
        }
    }

    for (index, _) in lower.match_indices("try again at ") {
        if !has_left_boundary(&lower, index) {
            continue;
        }
        let value_start = index + "try again at ".len();
        if let Some(delay) = agentastic_delay(&message[value_start..], now) {
            return Some(delay);
        }
    }

    for key in [
        "retry-after",
        "retry_after",
        "retry_at",
        "retryat",
        "retry at",
    ] {
        for (index, _) in lower.match_indices(key) {
            if !has_left_boundary(&lower, index)
                || !has_key_right_boundary(&lower, index + key.len())
            {
                continue;
            }
            if let Some(delay) = iso_delay_after_key(&message[index + key.len()..], now) {
                return Some(delay);
            }
        }
    }

    None
}

fn retry_after_at(message: &str, lower: &str, index: usize, now: u64) -> Option<u64> {
    let lower_bytes = lower.as_bytes();
    let mut cursor = index + "retry-after".len();
    while matches!(lower_bytes.get(cursor), Some(b' ' | b'\t')) {
        cursor += 1;
    }
    if lower_bytes.get(cursor) != Some(&b':') {
        return None;
    }
    cursor += 1;

    let line_end = message[cursor..]
        .find('\n')
        .map_or(message.len(), |offset| cursor + offset);
    let value = message[cursor..line_end].trim();
    if value.is_empty() {
        return None;
    }

    if value.bytes().all(|byte| byte.is_ascii_digit()) {
        return value.parse::<u64>().ok();
    }

    let target = parse_imf_fixdate(value).or_else(|| parse_iso_z(value))?;
    delay_from_target(target, now)
}

fn agentastic_delay(value: &str, now: u64) -> Option<u64> {
    let bytes = value.as_bytes();
    if bytes.len() >= 23 && bytes[19] == b' ' && &bytes[20..23] == b"UTC" {
        let target = parse_datetime_bytes(&bytes[..19], b' ')?;
        if !is_sentence_boundary(bytes.get(23)) {
            return None;
        }
        return delay_from_target(target, now);
    }

    if bytes.len() >= 20 {
        let target = parse_iso_z(&value[..20])?;
        if !is_value_boundary(bytes.get(20)) {
            return None;
        }
        return delay_from_target(target, now);
    }

    None
}

fn iso_delay_after_key(value: &str, now: u64) -> Option<u64> {
    let bytes = value.as_bytes();
    let mut cursor = 0;
    while matches!(
        bytes.get(cursor),
        Some(b' ' | b'\t' | b':' | b'=' | b'"' | b'\'')
    ) {
        cursor += 1;
    }
    let candidate = value.get(cursor..cursor.checked_add(20)?)?;
    let target = parse_iso_z(candidate)?;
    if !is_value_boundary(bytes.get(cursor + 20)) {
        return None;
    }
    delay_from_target(target, now)
}

fn parse_imf_fixdate(value: &str) -> Option<i128> {
    if !value.is_ascii() {
        return None;
    }
    let bytes = value.as_bytes();
    if bytes.len() != 29
        || bytes[3] != b','
        || bytes[4] != b' '
        || bytes[7] != b' '
        || bytes[11] != b' '
        || bytes[16] != b' '
        || bytes[19] != b':'
        || bytes[22] != b':'
        || bytes[25] != b' '
        || &bytes[26..29] != b"GMT"
    {
        return None;
    }

    let weekday = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        .iter()
        .position(|name| bytes[..3] == *name.as_bytes())?;
    let day = decimal(&bytes[5..7])?;
    let month = match &bytes[8..11] {
        b"Jan" => 1,
        b"Feb" => 2,
        b"Mar" => 3,
        b"Apr" => 4,
        b"May" => 5,
        b"Jun" => 6,
        b"Jul" => 7,
        b"Aug" => 8,
        b"Sep" => 9,
        b"Oct" => 10,
        b"Nov" => 11,
        b"Dec" => 12,
        _ => return None,
    };
    let year = decimal(&bytes[12..16])?;
    let hour = decimal(&bytes[17..19])?;
    let minute = decimal(&bytes[20..22])?;
    let second = decimal(&bytes[23..25])?;
    let timestamp = timestamp(year, month, day, hour, minute, second)?;

    let days = days_from_civil(year, month, day)?;
    let actual_weekday = (days + 4).rem_euclid(7) as usize;
    (weekday == actual_weekday).then_some(timestamp)
}

fn parse_iso_z(value: &str) -> Option<i128> {
    if !value.is_ascii() {
        return None;
    }
    let bytes = value.as_bytes();
    if bytes.len() != 20
        || bytes[4] != b'-'
        || bytes[7] != b'-'
        || bytes[10] != b'T'
        || bytes[13] != b':'
        || bytes[16] != b':'
        || bytes[19] != b'Z'
    {
        return None;
    }
    parse_datetime_bytes(&bytes[..19], b'T')
}

fn parse_datetime_bytes(bytes: &[u8], separator: u8) -> Option<i128> {
    if bytes.len() != 19
        || bytes[4] != b'-'
        || bytes[7] != b'-'
        || bytes[10] != separator
        || bytes[13] != b':'
        || bytes[16] != b':'
    {
        return None;
    }
    timestamp(
        decimal(&bytes[0..4])?,
        decimal(&bytes[5..7])?,
        decimal(&bytes[8..10])?,
        decimal(&bytes[11..13])?,
        decimal(&bytes[14..16])?,
        decimal(&bytes[17..19])?,
    )
}

fn timestamp(year: i64, month: i64, day: i64, hour: i64, minute: i64, second: i64) -> Option<i128> {
    if !(1..=9999).contains(&year)
        || !(1..=days_in_month(year, month)).contains(&day)
        || !(0..=23).contains(&hour)
        || !(0..=59).contains(&minute)
        || !(0..=59).contains(&second)
    {
        return None;
    }
    let days = days_from_civil(year, month, day)?;
    let seconds = days
        .checked_mul(86_400)?
        .checked_add(hour * 3_600 + minute * 60 + second)?;
    Some(i128::from(seconds))
}

fn delay_from_target(target: i128, now: u64) -> Option<u64> {
    let difference = target.checked_sub(i128::from(now))?;
    if difference <= 0 {
        return Some(0);
    }
    u64::try_from(difference).ok()
}

fn decimal(bytes: &[u8]) -> Option<i64> {
    if bytes.is_empty() || bytes.iter().any(|byte| !byte.is_ascii_digit()) {
        return None;
    }
    bytes.iter().try_fold(0_i64, |value, byte| {
        value.checked_mul(10)?.checked_add(i64::from(byte - b'0'))
    })
}

fn days_in_month(year: i64, month: i64) -> i64 {
    match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) => 29,
        2 => 28,
        _ => 0,
    }
}

// Count complete Gregorian years, then the months before the requested date.
// The validated year range keeps these day counts comfortably inside i64.
fn days_from_civil(year: i64, month: i64, day: i64) -> Option<i64> {
    fn before_year(y: i64) -> i64 {
        let n = y - 1;
        365 * n + n / 4 - n / 100 + n / 400
    }
    if !(1..=9999).contains(&year) || !(1..=days_in_month(year, month)).contains(&day) {
        return None;
    }
    let months: i64 = (1..month).map(|m| days_in_month(year, m)).sum();
    Some(before_year(year) - before_year(1970) + months + day - 1)
}

fn has_left_boundary(value: &str, index: usize) -> bool {
    index == 0
        || value.as_bytes()[index - 1].is_ascii_whitespace()
        || matches!(
            value.as_bytes()[index - 1],
            b'(' | b'[' | b'{' | b'"' | b'\'' | b':' | b';' | b',' | b'>'
        )
}

fn has_key_right_boundary(value: &str, index: usize) -> bool {
    value
        .as_bytes()
        .get(index)
        .is_none_or(|byte| !byte.is_ascii_alphanumeric() && *byte != b'_')
}

fn is_value_boundary(byte: Option<&u8>) -> bool {
    byte.is_none_or(|byte| {
        matches!(
            byte,
            b' ' | b'\t' | b'\r' | b'\n' | b'.' | b',' | b';' | b')' | b']' | b'}' | b'"' | b'\''
        )
    })
}

fn is_sentence_boundary(byte: Option<&u8>) -> bool {
    byte.is_none_or(|byte| byte.is_ascii_whitespace() || *byte == b'.')
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn calendar_matches_epoch_and_gregorian_centuries() {
        assert_eq!(days_from_civil(1, 1, 1), Some(-719_162));
        assert_eq!(days_from_civil(1969, 12, 31), Some(-1));
        assert_eq!(days_from_civil(1970, 1, 1), Some(0));
        assert_eq!(days_from_civil(1900, 2, 29), None);
        assert_eq!(days_from_civil(2000, 2, 29), Some(11_016));
        assert_eq!(days_from_civil(2100, 2, 29), None);
        assert_eq!(days_from_civil(9999, 12, 31), Some(2_932_896));
        assert_eq!(days_from_civil(2026, 13, 1), None);
        let mut next = 0;
        for year in 1970..2370 {
            for month in 1..=12 {
                for day in 1..=days_in_month(year, month) {
                    assert_eq!(days_from_civil(year, month, day), Some(next));
                    next += 1;
                }
            }
        }
        assert_eq!(next, 146_097);
    }

    const TARGET: u64 = 1_798_471_396;
    const NOW: u64 = TARGET - 60;

    #[test]
    fn parses_retry_after_seconds_without_matching_other_numbers() {
        assert_eq!(
            retry_delay_secs("HTTP 429\nRetry-After: 30\n", NOW),
            Some(30)
        );
        assert_eq!(retry_delay_secs("HTTP 429, retry-after: 0", NOW), Some(0));
        assert_eq!(
            retry_delay_secs("HTTP 429: requests exceeded 30", NOW),
            None
        );
        assert_eq!(retry_delay_secs("Retry-After: 12 seconds", NOW), None);
        assert_eq!(
            retry_delay_secs("Retry-After: 18446744073709551616", NOW),
            None
        );
    }

    #[test]
    fn parses_rfc1123_gmt_date() {
        let message = "429 Too Many Requests\nRetry-After: Mon, 28 Dec 2026 15:23:16 GMT\n";
        assert_eq!(retry_delay_secs(message, NOW), Some(60));
    }

    #[test]
    fn validates_rfc1123_weekday_and_calendar_date() {
        assert_eq!(
            retry_delay_secs("Retry-After: Tue, 28 Dec 2026 15:23:16 GMT", NOW),
            None
        );
        assert_eq!(
            retry_delay_secs("Retry-After: Mon, 30 Feb 2026 15:23:16 GMT", NOW),
            None
        );
        assert_eq!(
            retry_delay_secs("Retry-After: Mon, 29 Feb 2026 15:23:16 GMT", NOW),
            None
        );
    }

    #[test]
    fn parses_agentastic_message_with_trailing_newline() {
        let message = "429 Too Many Requests. Try again at 2026-12-28 15:23:16 UTC.\n";
        assert_eq!(retry_delay_secs(message, NOW), Some(60));
    }

    #[test]
    fn parses_iso_z_only_with_an_explicit_retry_context() {
        assert_eq!(
            retry_delay_secs("Retry-After: 2026-12-28T15:23:16Z", NOW),
            Some(60)
        );
        assert_eq!(
            retry_delay_secs("Rate limited; retry at 2026-12-28T15:23:16Z.", NOW),
            Some(60)
        );
        assert_eq!(
            retry_delay_secs(r#"{"retry_at":"2026-12-28T15:23:16Z"}"#, NOW),
            Some(60)
        );
        assert_eq!(
            retry_delay_secs(r#"{"retry_after": "2026-12-28T15:23:16Z"}"#, NOW),
            Some(60)
        );
        assert_eq!(
            retry_delay_secs("Observed at 2026-12-28T15:23:16Z", NOW),
            None
        );
    }

    #[test]
    fn past_dates_produce_zero_delay() {
        assert_eq!(
            retry_delay_secs("Retry-After: Mon, 28 Dec 2026 15:23:16 GMT", TARGET),
            Some(0)
        );
        assert_eq!(
            retry_delay_secs("Try again at 2026-12-28 15:23:16 UTC.", TARGET + 1),
            Some(0)
        );
        assert_eq!(
            retry_delay_secs("retry_at=2026-12-28T15:23:16Z", TARGET),
            Some(0)
        );
    }

    #[test]
    fn invalid_dates_do_not_fall_back_to_embedded_numbers() {
        assert_eq!(
            retry_delay_secs(
                "429 Too Many Requests. Try again at 2026-02-29 15:23:16 UTC.",
                NOW
            ),
            None
        );
        assert_eq!(
            retry_delay_secs("Try again at 2026-12-28 25:23:16 UTC.", NOW),
            None
        );
        assert_eq!(retry_delay_secs("retry_at=2026-13-28T15:23:16Z", NOW), None);
        assert_eq!(
            retry_delay_secs("Retry-After: not-a-date (2026-12-28 15:23:16)", NOW),
            None
        );
    }

    #[test]
    fn far_future_dates_use_checked_conversion() {
        assert_eq!(
            retry_delay_secs("Retry-After: 9999-12-31T23:59:59Z", u64::MAX),
            Some(0)
        );
        assert_eq!(
            retry_delay_secs("Retry-After: Fri, 31 Dec 9999 23:59:59 GMT", 0),
            Some(253_402_300_799)
        );
    }
}

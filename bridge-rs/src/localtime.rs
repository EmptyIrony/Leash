//! This computer's clock in local time, as JavaScript's Date sees it (schedules run "at 08:30 here"). The standard
//! library has no time zones, so this asks chrono's `Local` (this computer's zone: $TZ, /etc/localtime, or the
//! Windows time zone), which is safe Rust throughout.

use chrono::{Datelike, LocalResult, TimeZone, Timelike};

/// A moment broken down in local time (month 0-11 and weekday 0 = Sunday, as in JS).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Local { pub year: i32, pub month: u32, pub day: u32, pub hour: u32, pub minute: u32, pub second: u32, pub weekday: u32 }

/// `new Date(ms)` read in local time.
pub fn local(ms: u64) -> Local {
    let secs = (ms / 1000) as i64;
    match chrono::Local.timestamp_opt(secs, 0).earliest() {
        Some(t) => Local { year: t.year(), month: t.month0(), day: t.day(), hour: t.hour(), minute: t.minute(), second: t.second(),
            weekday: t.weekday().num_days_from_sunday() },
        None => Local { year: 1970, month: 0, day: 1, hour: 0, minute: 0, second: 0, weekday: 4 },
    }
}

/// `d.setDate(d.getDate() + days); d.setHours(h, m, 0, 0)` for d = new Date(ms): the local time h:m, `days` days on.
pub fn at_local(ms: u64, days: i32, h: u32, m: u32) -> u64 {
    let Some(base) = chrono::Local.timestamp_opt((ms / 1000) as i64, 0).earliest() else { return ms };
    let Some(naive) = chrono::Duration::try_days(days as i64)
        .and_then(|d| base.date_naive().and_hms_opt(0, 0, 0)?.checked_add_signed(d))
        .and_then(|d| d.checked_add_signed(chrono::Duration::try_hours(h as i64)?))
        .and_then(|d| d.checked_add_signed(chrono::Duration::try_minutes(m as i64)?))
    else { return ms };
    let secs = match chrono::Local.from_local_datetime(&naive) {
        LocalResult::Single(t) => t.timestamp(),
        // the hour happens twice when DST ends: take the earlier one
        LocalResult::Ambiguous(earliest, _) => earliest.timestamp(),
        // skipped by a DST jump (spring forward): read the wall clock with the offset in effect just before, as mktime does
        LocalResult::None => {
            let Some(before) = chrono::Local.from_local_datetime(&(naive - chrono::Duration::hours(24))).earliest() else { return ms };
            naive.and_utc().timestamp() - before.offset().local_minus_utc() as i64
        }
    };
    if secs < 0 { 0 } else { secs as u64 * 1000 }
}

/// Local midnight of the day of ms.
pub fn day_start(ms: u64) -> u64 { at_local(ms, 0, 0, 0) }

/// The IANA name of this computer's time zone (Intl's timeZone), when it can be told: $TZ, or where /etc/localtime
/// points. Empty when it cannot (Windows names its zones differently).
pub fn zone_name() -> String {
    if let Ok(tz) = std::env::var("TZ") {
        let tz = tz.trim_start_matches(':');
        if tz.contains('/') && !tz.starts_with('/') { return tz.to_string(); }
    }
    #[cfg(unix)]
    if let Ok(p) = std::fs::read_link("/etc/localtime") {
        let p = p.to_string_lossy().to_string();
        if let Some(i) = p.find("zoneinfo/") { return p[i + 9..].to_string(); }
    }
    #[cfg(unix)]
    if let Ok(s) = std::fs::read_to_string("/etc/timezone") { let s = s.trim(); if !s.is_empty() { return s.to_string(); } }
    String::new()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn round_trip() {
        let now = crate::rt::now_ms();
        let l = local(now);
        let slot = at_local(now, 0, l.hour, l.minute);
        assert!(now - slot < 60_000, "{} {}", now, slot);
        let tomorrow = local(at_local(now, 1, 8, 30));
        assert_eq!((tomorrow.hour, tomorrow.minute, tomorrow.weekday), (8, 30, (l.weekday + 1) % 7));
        assert_eq!(local(day_start(now)).hour, 0);
    }
}

// HTTP byte ranges have an inclusive last byte. Keep upper bounds exclusive internally.
fn decimal(s: &str) -> Option<i64> {
    if !s.as_bytes().iter().all(u8::is_ascii_digit) {
        return None;
    }
    s.parse().ok()
}

fn usable_validator(raw: &str) -> bool {
    let b = raw.as_bytes();
    // A strong ETag includes both quotation marks. Never use a weak tag for If-Range.
    if b.len() >= 2 && b[0] == b'"' && b[b.len() - 1] == b'"' {
        return b[1..b.len() - 1]
            .iter()
            .all(|&c| c >= 0x21 && c != b'"' && c != 0x7f);
    }
    // Also accept a matching IMF-fixdate from Last-Modified.
    if b.len() != 29 || !raw.is_ascii() {
        return false;
    }
    let number = |i: usize| decimal(&raw[i..i + 2]).unwrap_or(-1);
    matches!(
        &raw[..3],
        "Mon" | "Tue" | "Wed" | "Thu" | "Fri" | "Sat" | "Sun"
    ) && &raw[3..5] == ", "
        && (1..=31).contains(&number(5))
        && b[7] == b' '
        && matches!(
            &raw[8..11],
            "Jan"
                | "Feb"
                | "Mar"
                | "Apr"
                | "May"
                | "Jun"
                | "Jul"
                | "Aug"
                | "Sep"
                | "Oct"
                | "Nov"
                | "Dec"
        )
        && b[11] == b' '
        && decimal(&raw[12..16]).is_some()
        && b[16] == b' '
        && (0..24).contains(&number(17))
        && b[19] == b':'
        && (0..60).contains(&number(20))
        && b[22] == b':'
        && (0..=60).contains(&number(23))
        && &raw[25..] == " GMT"
}

fn parse_range(range: &str) -> Option<(i64, i64, i64)> {
    let (unit, spec) = range.split_once(' ')?;
    if !unit.eq_ignore_ascii_case("bytes") {
        return None;
    }
    let (window, size) = spec.split_once('/')?;
    let (start, end) = window.split_once('-')?;
    Some((
        decimal(start)?,
        decimal(end)?.checked_add(1)?,
        decimal(size)?,
    ))
}

pub fn matches_range(range: &str, start: i64, end: i64, total: i64, length: i64) -> bool {
    start >= 0
        && start < end
        && end <= total
        && (length == -1 || length == end - start)
        && parse_range(range) == Some((start, end, total))
}

pub fn plan(
    status: i32,
    offset: i64,
    length: i64,
    range: &str,
    saved: &str,
    received: &str,
) -> Option<(i32, i64)> {
    if offset < 0 || length < -1 {
        return None;
    }
    if status == 200 && range.is_empty() {
        // The server may have ignored Range, or the object changed. Never append.
        return Some((1, length));
    }
    if status != 206 || (offset > 0 && (saved != received || !usable_validator(saved))) {
        return None;
    }
    let (start, end, total) = parse_range(range)?;
    if start != offset
        || total <= offset
        || end != total
        || (length != -1 && length != total - offset)
    {
        return None;
    }
    Some((if offset == 0 { 1 } else { 2 }, total))
}

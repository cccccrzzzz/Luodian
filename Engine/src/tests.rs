use super::*;
use plan::plan;
use std::{
    ffi::CString,
    os::unix::fs::symlink,
    os::unix::io::FromRawFd,
    path::PathBuf,
    sync::atomic::{AtomicUsize, Ordering},
};

const TAG: &str = r#""v1""#;
const DATE: &str = "Sun, 06 Nov 1994 08:49:37 GMT";
const RANGE: &str = "bytes 4-9/10";

#[test]
fn full_response_restarts_even_after_a_range_request() {
    assert_eq!(plan(200, 0, 0, "", "", ""), Some((1, 0)));
    assert_eq!(plan(200, 4, -1, "", TAG, DATE), Some((1, -1)));
    assert_eq!(plan(200, 4, 10, "", "", ""), Some((1, 10)));
    assert_eq!(plan(206, 0, 10, "bytes 0-9/10", "", ""), Some((1, 10)));
}

#[test]
fn resume_requires_a_matching_validator() {
    for tag in [TAG, DATE] {
        for len in [-1, 6] {
            assert_eq!(plan(206, 4, len, RANGE, tag, tag), Some((2, 10)));
        }
    }
    for tag in [
        "",
        "etag",
        "W/\"abc\"",
        "\"a b\"",
        "Sun, 06 Nov 1994 08:49:37 XYZ",
    ] {
        assert_eq!(plan(206, 4, 6, RANGE, tag, tag), None);
    }
    for tag in ["", DATE, r#""v2""#] {
        assert_eq!(plan(206, 4, 6, RANGE, TAG, tag), None);
    }
}

#[test]
fn invalid_status_or_length_never_appends() {
    for status in [0, 204, 302, 404, 416, 500] {
        assert_eq!(plan(status, 4, 6, RANGE, TAG, TAG), None);
    }
    assert_eq!(plan(200, 4, 6, RANGE, TAG, TAG), None);
    assert_eq!(plan(200, -1, 10, "", TAG, TAG), None);
    for len in [-2, 0, 5, 7] {
        assert_eq!(plan(206, 4, len, RANGE, TAG, TAG), None);
    }
}

#[test]
fn reject_malformed_truncated_or_overflow_ranges() {
    for bad in [
        "",
        "bits 4-9/10",
        "bytes 4-8/10",
        "bytes 5-9/10",
        "bytes 4-10/10",
        "bytes +4-9/10",
        "bytes 4-9/*",
        "bytes 4-9/10, 0-3/10",
        "bytes 4-9/0",
        "bytes 4-9223372036854775807/9223372036854775808",
    ] {
        assert_eq!(plan(206, 4, 6, bad, TAG, TAG), None, "{bad}");
    }
}

#[test]
fn bounded_ranges_match_every_boundary() {
    let good = "bytes 2-4/10";
    assert!(plan::matches_range(good, 2, 5, 10, 3));
    assert!(plan::matches_range("BYTES 2-4/10", 2, 5, 10, -1));
    assert!(!plan::matches_range(good, 2, 5, 10, 4));
    assert!(!plan::matches_range(good, 2, 5, 10, -2));
    assert!(!plan::matches_range(good, 2, 5, 11, 3));
    assert!(!plan::matches_range("bytes 0-9/8", 0, 10, 8, 10));
    assert!(!plan::matches_range("bytes 2-1/10", 2, 2, 10, 0));
    for bad in [
        "bytes 2-5/10",
        "bytes 1-4/10",
        "bytes 2-4/*",
        "bytes 2-4/10, 7-8/10",
        "bytes 2-9223372036854775807/10",
    ] {
        assert!(!plan::matches_range(bad, 2, 5, 10, 3));
    }
    unsafe {
        assert_eq!(ld_match_range(ptr::null(), 2, 5, 10, 3), 0);
        let header = CString::new(good).unwrap();
        assert_eq!(ld_match_range(header.as_ptr(), 2, 5, 10, 3), 1);
    }
}

#[test]
fn c_api_rejects_invalid_arguments() {
    unsafe {
        let mut total = 9;
        let nil = ptr::null();
        assert_eq!(ld_plan(416, 4, -1, nil, nil, nil, &mut total), 0);
        assert_eq!(total, -1);
        assert_eq!(ld_plan(200, 4, 6, nil, nil, nil, &mut total), 1);
        assert_eq!(total, 6);
        assert_eq!(ld_plan(200, 4, 6, nil, nil, nil, ptr::null_mut()), 0);
        assert!(ld_open(nil, 0).is_null());
        assert_eq!(ld_write(ptr::null_mut(), ptr::null(), 0), 1);
        assert_eq!(ld_write_at(ptr::null_mut(), 0, ptr::null(), 0), 1);
        assert_eq!(ld_checkpoint_fd(ptr::null_mut()), -1);
        assert!(ld_open_ranges(nil, 10, ptr::null_mut()).is_null());
        assert_eq!(ld_close(ptr::null_mut()), 1);
        assert_eq!(ld_publish(nil, nil, -1), 1);
    }
}

#[test]
fn positional_writes_resume_without_appending_or_extending() {
    let temp = Temp::new();
    let part = temp.child(".range.part");
    let mut inode = 0;
    unsafe {
        let file = ld_open_ranges(part.as_ptr(), 8, &mut inode);
        assert!(!file.is_null());
        assert_ne!(inode, 0);
        assert_eq!(ld_write(file, b"X".as_ptr(), 1), 1);
        assert_eq!(ld_write_at(file, 4, b"efgh".as_ptr(), 4), 0);
        assert_eq!(ld_write_at(file, 7, b"yz".as_ptr(), 2), 1);
        assert_eq!(ld_write_at(file, i64::MAX, b"a".as_ptr(), 1), 1);
        assert_eq!(ld_write_at(file, -1, b"a".as_ptr(), 1), 1);
        assert_eq!(ld_write_at(file, 0, ptr::null(), 1), 1);
        let fd = ld_checkpoint_fd(file);
        assert!(fd >= 0);
        let checkpoint = File::from_raw_fd(fd);
        assert_eq!(checkpoint.metadata().unwrap().ino(), inode);
        assert_eq!(ld_close(file), 0);
        checkpoint.sync_all().unwrap();
        drop(checkpoint);
        assert_eq!(fs::read(path(&part)).unwrap(), b"\0\0\0\0efgh");
        assert!(ld_open_ranges(part.as_ptr(), 7, &mut inode).is_null());
        let mut other = inode + 1;
        assert!(ld_open_ranges(part.as_ptr(), 8, &mut other).is_null());
        let file = ld_open_ranges(part.as_ptr(), 8, &mut inode);
        assert!(!file.is_null());
        assert_eq!(ld_write_at(file, 0, b"abcd".as_ptr(), 4), 0);
        assert_eq!(ld_close(file), 0);
        assert_eq!(fs::read(path(&part)).unwrap(), b"abcdefgh");
    }
}

struct Temp(PathBuf);
impl Temp {
    fn new() -> Self {
        static N: AtomicUsize = AtomicUsize::new(0);
        let dir = std::env::temp_dir().join(format!(
            "落点-test-{}-{}",
            std::process::id(),
            N.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&dir).unwrap();
        Self(dir)
    }
    fn child(&self, name: &str) -> CString {
        CString::new(self.0.join(name).as_os_str().as_bytes()).unwrap()
    }
}
impl Drop for Temp {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn partial_restart_append_and_publish() {
    let temp = Temp::new();
    let part = temp.child(".test.part");
    let target = temp.child("落点 test.bin");
    fs::write(path(&part), b"stale content").unwrap();
    unsafe {
        for (offset, data) in [(0, b"abcd"), (4, b"efgh")] {
            let file = ld_open(part.as_ptr(), offset);
            assert!(!file.is_null());
            assert_eq!(ld_write(file, ptr::null(), 0), 0);
            assert_eq!(ld_write(file, ptr::null(), 1), 1);
            assert_eq!(ld_write(file, data.as_ptr(), data.len()), 0);
            assert_eq!(ld_close(file), 0);
        }
        assert!(ld_open(part.as_ptr(), 7).is_null());
        assert!(ld_open(part.as_ptr(), -1).is_null());
        assert_eq!(ld_publish(part.as_ptr(), target.as_ptr(), 9), 1);
        assert_eq!(ld_publish(part.as_ptr(), target.as_ptr(), 8), 0);
    }
    assert_eq!(fs::read(path(&target)).unwrap(), b"abcdefgh");
    assert!(!path(&part).exists());
}

#[test]
fn conflict_never_clobbers_and_allows_retry() {
    let temp = Temp::new();
    let part = temp.child(".test.part");
    let dest = temp.child("file");
    let other = temp.child("file (2)");
    let outside = temp.child("../unexpected");
    fs::write(path(&part), b"new").unwrap();
    fs::write(path(&dest), b"old").unwrap();
    unsafe {
        assert_eq!(ld_publish(part.as_ptr(), dest.as_ptr(), -1), 2);
        assert_eq!(ld_publish(part.as_ptr(), outside.as_ptr(), -1), 1);
        assert_eq!(ld_publish(part.as_ptr(), other.as_ptr(), -1), 0);
    }
    assert_eq!(fs::read(path(&dest)).unwrap(), b"old");
    assert_eq!(fs::read(path(&other)).unwrap(), b"new");
}

#[test]
fn symlinks_and_hardlinks_are_not_writable_parts() {
    let temp = Temp::new();
    let orig = temp.child("original");
    let dest = temp.child("unused");
    let soft = temp.child("soft");
    let hard = temp.child("hard");
    fs::write(path(&orig), b"keep").unwrap();
    symlink(path(&orig), path(&soft)).unwrap();
    fs::hard_link(path(&orig), path(&hard)).unwrap();
    for link in [&soft, &hard] {
        unsafe {
            assert!(ld_open(link.as_ptr(), 0).is_null());
            assert!(ld_open(link.as_ptr(), 4).is_null());
            assert!(ld_open_ranges(link.as_ptr(), 4, &mut 0).is_null());
            assert_eq!(ld_publish(link.as_ptr(), dest.as_ptr(), 4), 1);
        }
    }
    assert_eq!(fs::read(path(&orig)).unwrap(), b"keep");
}

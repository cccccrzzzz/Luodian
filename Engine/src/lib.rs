//! Small macOS transfer engine. The caller supplies a private, per-task
//! temporary path and serializes requests, writes and publication.
mod plan;
#[cfg(test)]
mod tests;

use std::{
    ffi::{c_char, c_void, CStr, OsStr},
    fs::{self, File, OpenOptions},
    io::{self, Write},
    os::unix::{
        ffi::OsStrExt,
        fs::{FileExt, MetadataExt, OpenOptionsExt},
        io::IntoRawFd,
    },
    path::Path,
    ptr, slice,
};

// Darwin <sys/fcntl.h>, <sys/stdio.h>.
const O_NONBLOCK: i32 = 0x04;
const O_NOFOLLOW: i32 = 0x100;
const RENAME_EXCL: u32 = 0x04;
extern "C" {
    fn renamex_np(from: *const c_char, to: *const c_char, flags: u32) -> i32;
}

#[no_mangle]
unsafe extern "C" fn ld_plan(
    status: i32,
    offset: i64,
    content_length: i64,
    range: *const c_char,
    expected: *const c_char,
    response: *const c_char,
    total: *mut i64,
) -> i32 {
    if total.is_null() {
        return 0;
    }
    *total = -1;
    let text = |p: *const c_char| {
        if p.is_null() {
            Some("")
        } else {
            CStr::from_ptr(p).to_str().ok()
        }
    };
    let (Some(range), Some(expected), Some(response)) =
        (text(range), text(expected), text(response))
    else {
        return 0;
    };
    if let Some((code, size)) =
        plan::plan(status, offset, content_length, range, expected, response)
    {
        *total = size;
        code
    } else {
        0
    }
}

fn path(s: &CStr) -> &Path {
    Path::new(OsStr::from_bytes(s.to_bytes()))
}

#[no_mangle]
unsafe extern "C" fn ld_match_range(
    content_range: *const c_char,
    start: i64,
    end: i64,
    total: i64,
    length: i64,
) -> i32 {
    if content_range.is_null() {
        return 0;
    }
    CStr::from_ptr(content_range)
        .to_str()
        .is_ok_and(|r| plan::matches_range(r, start, end, total, length)) as i32
}

fn verify(meta: &fs::Metadata, expected: i64) -> io::Result<()> {
    if !meta.is_file() || meta.nlink() != 1 || (expected >= 0 && meta.len() != expected as u64) {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(())
}

fn open_part(part: &Path, offset: i64, append: bool) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options
        .write(true)
        .append(append)
        .mode(0o600)
        .custom_flags(O_NOFOLLOW | O_NONBLOCK);
    if offset == 0 {
        // Do not truncate an existing inode. Refuse links and let O_EXCL
        // protect against a replacement appearing after removal.
        match fs::symlink_metadata(part) {
            Ok(meta) => {
                verify(&meta, -1)?;
                fs::remove_file(part)?;
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(e),
        }
        return options.create_new(true).open(part);
    }
    let meta = fs::symlink_metadata(part)?;
    verify(&meta, offset)?;
    let file = options.open(part)?;
    let actual = file.metadata()?;
    verify(&actual, offset)?;
    if (meta.dev(), meta.ino()) != (actual.dev(), actual.ino()) {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(file)
}

struct Writer {
    file: File,
    // Only a positional writer may seek inside the already sized part.
    limit: Option<i64>,
}

#[no_mangle]
unsafe extern "C" fn ld_open(name: *const c_char, offset: i64) -> *mut c_void {
    if name.is_null() || offset < 0 {
        return ptr::null_mut();
    }
    match open_part(path(CStr::from_ptr(name)), offset, true) {
        Ok(file) => Box::into_raw(Box::new(Writer { file, limit: None })).cast(),
        Err(_) => ptr::null_mut(),
    }
}

#[no_mangle]
unsafe extern "C" fn ld_write(handle: *mut c_void, bytes: *const u8, size: usize) -> i32 {
    let Some(Writer { file, limit: None }) = handle.cast::<Writer>().as_mut() else {
        return 1;
    };
    if size == 0 {
        return 0;
    }
    if bytes.is_null() || size > isize::MAX as usize {
        return 1;
    }
    file.write_all(slice::from_raw_parts(bytes, size)).is_err() as i32
}

#[no_mangle]
unsafe extern "C" fn ld_open_ranges(
    name: *const c_char,
    total: i64,
    inode: *mut u64,
) -> *mut c_void {
    if name.is_null() || inode.is_null() || total <= 0 {
        return ptr::null_mut();
    }
    let expected = *inode;
    let existing_size = if expected == 0 { 0 } else { total };
    let Ok(file) = open_part(path(CStr::from_ptr(name)), existing_size, false) else {
        return ptr::null_mut();
    };
    let Ok(metadata) = file.metadata() else {
        return ptr::null_mut();
    };
    if metadata.ino() == 0 || (expected != 0 && expected != metadata.ino()) {
        return ptr::null_mut();
    }
    if expected == 0 && file.set_len(total as u64).is_err() {
        return ptr::null_mut();
    }
    *inode = metadata.ino();
    Box::into_raw(Box::new(Writer {
        file,
        limit: Some(total),
    }))
    .cast()
}

#[no_mangle]
unsafe extern "C" fn ld_write_at(
    handle: *mut c_void,
    offset: i64,
    bytes: *const u8,
    size: usize,
) -> i32 {
    let Some(Writer {
        file,
        limit: Some(total),
    }) = handle.cast::<Writer>().as_ref()
    else {
        return 1;
    };
    if offset < 0
        || offset > *total
        || size > (*total - offset) as usize
        || size > isize::MAX as usize
    {
        return 1;
    }
    if size == 0 {
        return 0;
    }
    if bytes.is_null() {
        return 1;
    }
    let mut remaining = slice::from_raw_parts(bytes, size);
    let mut at = offset as u64;
    while !remaining.is_empty() {
        match file.write_at(remaining, at) {
            Ok(0) => return 1,
            Ok(written) => {
                at += written as u64;
                remaining = &remaining[written..];
            }
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(_) => return 1,
        }
    }
    0
}

#[no_mangle]
unsafe extern "C" fn ld_checkpoint_fd(handle: *mut c_void) -> i32 {
    let Some(Writer {
        file,
        limit: Some(_),
    }) = handle.cast::<Writer>().as_ref()
    else {
        return -1;
    };
    // Keep this exact inode open while the network queue continues positional writes.
    file.try_clone().map(IntoRawFd::into_raw_fd).unwrap_or(-1)
}

#[no_mangle]
unsafe extern "C" fn ld_close(handle: *mut c_void) -> i32 {
    if handle.is_null() {
        return 1;
    }
    let writer = Box::from_raw(handle.cast::<Writer>());
    writer.file.sync_all().is_err() as i32
}

#[no_mangle]
unsafe extern "C" fn ld_publish(part: *const c_char, dest: *const c_char, expected: i64) -> i32 {
    if part.is_null() || dest.is_null() || expected < -1 {
        return 1;
    }
    let from = path(CStr::from_ptr(part));
    let to = path(CStr::from_ptr(dest));
    if from.parent() != to.parent() || from.file_name().is_none() || to.file_name().is_none() {
        return 1;
    }
    if fs::symlink_metadata(from)
        .and_then(|m| verify(&m, expected))
        .is_err()
    {
        return 1;
    }
    if from == to {
        return 2;
    }
    // One no-replace rename, including when another process creates the destination.
    if renamex_np(part, dest, RENAME_EXCL) == 0 {
        return 0;
    }
    if io::Error::last_os_error().kind() == io::ErrorKind::AlreadyExists {
        2
    } else {
        1
    }
}

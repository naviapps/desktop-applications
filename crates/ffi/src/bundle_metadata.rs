//! Bounded macOS bundle metadata reads that bypass the NSBundle cache.

use objc2::rc::autoreleasepool;
use objc2_foundation::{
    NSData, NSDictionary, NSPropertyListMutabilityOptions, NSPropertyListSerialization, NSString,
};
use std::{
    collections::BTreeMap,
    ffi::OsStr,
    fs::OpenOptions,
    io::Read,
    os::unix::{ffi::OsStrExt, fs::OpenOptionsExt},
    path::Path,
};

const MAX_METADATA_BYTES: u64 = 4 * 1024 * 1024;
const METADATA_KEYS: [&str; 4] = [
    "CFBundleIdentifier",
    "CFBundleDisplayName",
    "CFBundleName",
    "CFBundleIconFile",
];

pub(super) type Metadata = BTreeMap<&'static str, String>;

pub(super) fn read(path: &[u8]) -> Metadata {
    let path = Path::new(OsStr::from_bytes(path));
    let Ok(file) = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK | libc::O_NOCTTY | libc::O_CLOEXEC)
        .open(path)
    else {
        return Metadata::new();
    };
    // Inspect the opened descriptor before reading, and bound growth after that check.
    if !file
        .metadata()
        .is_ok_and(|metadata| metadata.is_file() && metadata.len() <= MAX_METADATA_BYTES)
    {
        return Metadata::new();
    }
    let mut bytes = Vec::new();
    if !file
        .take(MAX_METADATA_BYTES + 1)
        .read_to_end(&mut bytes)
        .is_ok_and(|count| count as u64 <= MAX_METADATA_BYTES)
    {
        return Metadata::new();
    }
    autoreleasepool(|_| parse(&bytes).unwrap_or_default())
}

fn parse(bytes: &[u8]) -> Option<Metadata> {
    let data = NSData::with_bytes(bytes);
    // No format output is requested, and the parser returns a retained object.
    let plist = unsafe {
        NSPropertyListSerialization::propertyListWithData_options_format_error(
            &data,
            NSPropertyListMutabilityOptions::Immutable,
            std::ptr::null_mut(),
        )
    }
    .ok()?
    .downcast::<NSDictionary>()
    .ok()?;
    Some(
        METADATA_KEYS
            .into_iter()
            .filter_map(|key| {
                let value = plist.objectForKey(&NSString::from_str(key))?;
                Some((key, value.downcast::<NSString>().ok()?.to_string()))
            })
            .collect(),
    )
}

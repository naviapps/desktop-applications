//! Bounded macOS bundle metadata reads that bypass the NSBundle cache.

use objc2::rc::autoreleasepool;
use objc2_foundation::{
    NSData, NSDictionary, NSPropertyListMutabilityOptions, NSPropertyListSerialization, NSString,
};
use serde::Serialize;
use std::{
    collections::BTreeMap,
    ffi::OsStr,
    fs::{self, OpenOptions},
    io::Read,
    os::unix::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
};

const MAX_METADATA_BYTES: u64 = 4 * 1024 * 1024;
const METADATA_KEYS: [&str; 4] = [
    "CFBundleIdentifier",
    "CFBundleDisplayName",
    "CFBundleName",
    "CFBundleIconFile",
];

pub(super) type Metadata = BTreeMap<&'static str, String>;

#[derive(Serialize)]
pub(super) struct ResourceProbe {
    revision: String,
    info: Option<Metadata>,
}

pub(super) fn lookup(path: &[u8], installed: bool) -> Metadata {
    let path = Path::new(OsStr::from_bytes(path));
    if installed {
        read(&info_plist(path))
    } else {
        read(path)
    }
}

fn info_plist(bundle: &Path) -> PathBuf {
    let contents = bundle.join("Contents");
    let platform = contents.join("Info-macos.plist");
    if platform.exists() {
        platform
    } else {
        contents.join("Info.plist")
    }
}

fn file_stamp(path: &Path) -> String {
    fn stamp(file: &fs::Metadata) -> String {
        format!(
            "{}:{}:{}:{}:{}:{:?}",
            file.dev(),
            file.ino(),
            file.len(),
            file.mtime(),
            file.mtime_nsec(),
            file.created().ok()
        )
    }

    let Ok(file) = path.symlink_metadata() else {
        return "missing".into();
    };
    let mut revision = stamp(&file);
    if file.is_symlink() {
        let target = path
            .metadata()
            .map_or_else(|_| "missing".into(), |file| stamp(&file));
        revision.push(':');
        revision.push_str(&target);
    }
    revision
}

pub(super) fn resource_probe(path: &[u8], include_icon: bool) -> Option<ResourceProbe> {
    let bundle = Path::new(OsStr::from_bytes(path));
    if !bundle.exists() {
        return None;
    }
    let resources = bundle.join("Contents/Resources");
    let mut localizations: Vec<_> = fs::read_dir(&resources)
        .into_iter()
        .flatten()
        .filter_map(Result::ok)
        .map(|entry| entry.path())
        .filter(|path| path.extension() == Some(OsStr::new("lproj")))
        .collect();
    localizations.sort_unstable();
    let mut stamps = vec![file_stamp(bundle), file_stamp(&resources)];
    stamps.extend(
        localizations
            .iter()
            .map(|path| file_stamp(&path.join("InfoPlist.strings"))),
    );

    let plist = info_plist(bundle);
    let plist_stamp = file_stamp(&plist);
    let info = include_icon.then(|| read(&plist));
    if let Some(info) = &info {
        // Do not cache a read under a replacement file's revision.
        if info_plist(bundle) != plist || file_stamp(&plist) != plist_stamp {
            return None;
        }
        stamps.push(file_stamp(&resources.join("Assets.car")));
        if let Some(name) = info.get("CFBundleIconFile").filter(|name| !name.is_empty()) {
            let name = name.trim_start_matches('/');
            let path = if Path::new(name).extension().is_none_or(OsStr::is_empty) {
                resources.join(format!("{name}.icns"))
            } else {
                resources.join(name)
            };
            stamps.push(file_stamp(&path));
        }
    }
    stamps.push(plist_stamp);
    Some(ResourceProbe {
        revision: stamps.join("|"),
        info,
    })
}

fn read(path: &Path) -> Metadata {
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

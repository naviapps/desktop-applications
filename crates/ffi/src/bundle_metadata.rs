//! Bounded macOS bundle metadata reads that bypass the NSBundle cache.

use crate::MAX_REQUEST_BYTES;
use desktop_applications::select_display_name;
use objc2::{rc::autoreleasepool, runtime::Bool};
use objc2_foundation::{
    NSBundle, NSData, NSDictionary, NSFileManager, NSPropertyListMutabilityOptions,
    NSPropertyListSerialization, NSString, NSURL,
};
use std::{
    collections::BTreeMap,
    ffi::{CStr, OsStr},
    fs::{self, OpenOptions},
    io::Read,
    os::unix::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
    ptr::NonNull,
};

const MAX_METADATA_BYTES: u64 = 4 * 1024 * 1024;
pub(super) const METADATA_KEYS: &[&str] = &[
    "CFBundleIdentifier",
    "CFBundleDisplayName",
    "CFBundleName",
    "CFBundleIconFile",
];
pub(super) const ICON_METADATA_KEYS: &[&str] = &["CFBundleIdentifier", "CFBundleIconFile"];

pub(super) type Metadata = BTreeMap<&'static str, String>;

pub(super) struct ResourceProbe {
    pub(super) revision: String,
    pub(super) info: Option<Metadata>,
}

pub(super) fn lookup(path: &[u8], installed: bool) -> Metadata {
    let path = Path::new(OsStr::from_bytes(path));
    if installed {
        metadata(&info_plist(path), METADATA_KEYS)
    } else {
        metadata(path, METADATA_KEYS)
    }
}

pub(super) struct InstalledName {
    pub(super) identifier: Option<String>,
    pub(super) display_name: Option<String>,
}

pub(super) fn installed_name(path: &[u8], localization: Option<&[u8]>) -> InstalledName {
    fn name_values(plist: &NSDictionary) -> [Option<String>; 2] {
        ["CFBundleDisplayName", "CFBundleName"].map(|key| bounded_string(plist, key))
    }

    let bundle = Path::new(OsStr::from_bytes(path));
    let (identifier, [display_name, name]) = read(&info_plist(bundle), |plist| {
        (
            bounded_string(plist, "CFBundleIdentifier"),
            name_values(plist),
        )
    })
    .unwrap_or_default();
    let [localized_display_name, localized_name] = localization
        .and_then(|path| read(Path::new(OsStr::from_bytes(path)), name_values))
        .unwrap_or_default();
    InstalledName {
        identifier,
        display_name: select_display_name([
            localized_display_name,
            display_name,
            localized_name,
            name,
        ]),
    }
}

fn bounded_string(plist: &NSDictionary, key: &str) -> Option<String> {
    let value = string(plist, key)?.to_string();
    (value.len() <= MAX_REQUEST_BYTES).then_some(value)
}

pub(super) fn can_open(path: &CStr, expected_identifier: Option<&str>) -> bool {
    autoreleasepool(|_| {
        let directory = Path::new(OsStr::from_bytes(path.to_bytes()));
        if !directory.is_absolute() {
            return false;
        }
        if let Some(expected) = expected_identifier {
            // The identifier must come from fresh bytes, before consulting NSBundle's cache.
            let matches = read(&info_plist(directory), |plist| {
                let expected = NSString::from_str(expected).precomposedStringWithCanonicalMapping();
                string(plist, "CFBundleIdentifier").is_some_and(|identifier| {
                    identifier
                        .precomposedStringWithCanonicalMapping()
                        .isEqualToString(&expected)
                })
            });
            if matches != Some(true) {
                return false;
            }
        }
        // SAFETY: path is a nonnull C string that remains valid for the call.
        let url = unsafe {
            NSURL::fileURLWithFileSystemRepresentation_isDirectory_relativeToURL(
                NonNull::new(path.as_ptr().cast_mut()).expect("a C string is nonnull"),
                true,
                None,
            )
        };
        let Some(bundle) = NSBundle::bundleWithURL(&url) else {
            return false;
        };
        if !bundle
            .objectForInfoDictionaryKey(&NSString::from_str("CFBundlePackageType"))
            .and_then(|value| value.downcast::<NSString>().ok())
            .is_some_and(|value| value.isEqualToString(&NSString::from_str("APPL")))
        {
            return false;
        }
        let Some(executable) = bundle.executableURL().filter(|url| url.isFileURL()) else {
            return false;
        };
        let Some(path) = executable.path() else {
            return false;
        };
        let files = NSFileManager::defaultManager();
        let mut is_directory = Bool::NO;
        // SAFETY: is_directory remains writable throughout the call.
        (unsafe { files.fileExistsAtPath_isDirectory(&path, &mut is_directory) })
            && !is_directory.as_bool()
            && files.isExecutableFileAtPath(&path)
    })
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

pub(super) fn resource_probe(path: &[u8], icon_keys: &[&'static str]) -> Option<ResourceProbe> {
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
    let info = (!icon_keys.is_empty()).then(|| metadata(&plist, icon_keys));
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

fn metadata(path: &Path, keys: &[&'static str]) -> Metadata {
    read(path, |plist| {
        keys.iter()
            .copied()
            .filter_map(|key| Some((key, string(plist, key)?.to_string())))
            .collect()
    })
    .unwrap_or_default()
}

fn string(plist: &NSDictionary, key: &str) -> Option<objc2::rc::Retained<NSString>> {
    plist
        .objectForKey(&NSString::from_str(key))?
        .downcast::<NSString>()
        .ok()
}

fn read<T>(path: &Path, inspect: impl FnOnce(&NSDictionary) -> T) -> Option<T> {
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK | libc::O_NOCTTY | libc::O_CLOEXEC)
        .open(path)
        .ok()?;
    // Inspect the opened descriptor before reading, and bound growth after that check.
    if !file
        .metadata()
        .is_ok_and(|metadata| metadata.is_file() && metadata.len() <= MAX_METADATA_BYTES)
    {
        return None;
    }
    let mut bytes = Vec::new();
    if !file
        .take(MAX_METADATA_BYTES + 1)
        .read_to_end(&mut bytes)
        .is_ok_and(|count| count as u64 <= MAX_METADATA_BYTES)
    {
        return None;
    }
    autoreleasepool(|_| {
        let data = NSData::with_bytes(&bytes);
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
        Some(inspect(&plist))
    })
}

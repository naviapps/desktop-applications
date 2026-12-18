//! Foundation bundle lookup and fresh, bounded reads of macOS bundle metadata.

use crate::bundle_identifier_matches;
use desktop_applications::{LaunchLookup, plan_application_launch, select_display_name};
use objc2::{
    rc::autoreleasepool,
    runtime::{AnyObject, Bool},
};
use objc2_core_foundation::{CFBundle, CFURL};
use objc2_foundation::{
    NSBundle, NSCharacterSet, NSData, NSDictionary, NSFileManager, NSNotFound,
    NSPropertyListMutabilityOptions, NSPropertyListSerialization, NSString, NSURL,
};
use std::{
    ffi::{CStr, OsStr},
    fmt::Write as _,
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
pub(crate) const MAX_NAME_BYTES: usize = 8 * 1024 * 1024;
const IDENTIFIER_KEY: &str = "CFBundleIdentifier";
const ICON_FILE_KEY: &str = "CFBundleIconFile";
const DISPLAY_NAME_KEY: &str = "CFBundleDisplayName";
const NAME_KEY: &str = "CFBundleName";

#[derive(Clone, Copy)]
pub enum MetadataFields {
    Icon,
    All,
}

#[derive(Default)]
pub struct Metadata {
    pub identifier: Option<String>,
    icon_file: Option<String>,
    display_name: Option<String>,
    name: Option<String>,
}

impl Metadata {
    pub fn entries(&self) -> impl Iterator<Item = (&'static str, &str)> {
        [
            (DISPLAY_NAME_KEY, self.display_name.as_deref()),
            (ICON_FILE_KEY, self.icon_file.as_deref()),
            (IDENTIFIER_KEY, self.identifier.as_deref()),
            (NAME_KEY, self.name.as_deref()),
        ]
        .into_iter()
        .filter_map(|(key, value)| value.map(|value| (key, value)))
    }
}

pub struct ResourceProbe {
    pub revision: String,
    pub info: Option<Metadata>,
}

pub fn lookup(path: &[u8], installed: bool) -> Metadata {
    let path = Path::new(OsStr::from_bytes(path));
    if installed {
        metadata(&info_plist(path), MetadataFields::All)
    } else {
        metadata(path, MetadataFields::All)
    }
}

#[derive(Default)]
pub struct InstalledName {
    pub identifier: Option<String>,
    pub display_name: Option<String>,
}

pub fn installed_name(path: &[u8], localization: Option<&[u8]>) -> InstalledName {
    let bundle = Path::new(OsStr::from_bytes(path));
    let (identifier, names) = read(&info_plist(bundle), |plist| {
        (
            string(plist, IDENTIFIER_KEY).map(|value| value.to_string()),
            name_values(plist),
        )
    })
    .unwrap_or_default();
    InstalledName {
        identifier,
        display_name: display_name(names, localization),
    }
}

#[derive(Default)]
pub struct SelectedBundle {
    pub identifier: Option<String>,
    pub display_name: Option<String>,
    pub launch_lookup: Option<LaunchLookup>,
}

pub fn selected_bundle(path: &[u8], localization: Option<&[u8]>) -> SelectedBundle {
    let (identifier, names) = autoreleasepool(|_| {
        // SAFETY: The filesystem bytes remain readable for the call.
        let url = unsafe {
            CFURL::from_file_system_representation(
                None,
                path.as_ptr(),
                path.len().try_into().ok()?,
                true,
            )
        }?;
        // The directory API reads fresh metadata and understands Foundation bundle layouts.
        let dictionary = CFBundle::info_dictionary_in_directory(Some(&url))?;
        // SAFETY: Core Foundation's property-list dictionary holds objects and is
        // toll-free bridged to NSDictionary. Individual value types are checked below.
        let plist = unsafe { dictionary.cast_unchecked::<AnyObject, AnyObject>() }.as_ref();
        Some((
            string(plist, IDENTIFIER_KEY).map(|value| value.to_string()),
            name_values(plist),
        ))
    })
    .unwrap_or_default();
    let launch_lookup = identifier.as_deref().and_then(selected_launch_lookup);
    SelectedBundle {
        identifier,
        display_name: display_name(names, localization),
        launch_lookup,
    }
}

pub struct SelectedBundleInfo {
    pub identifier: Option<String>,
    pub display_name: String,
    pub launch_target: Option<String>,
}

/// Reads the selected file URL without consulting installed or running applications.
pub fn selected_bundle_at_url(url: &NSURL) -> Option<SelectedBundleInfo> {
    autoreleasepool(|_| {
        if !url.isFileURL() {
            return None;
        }
        let bundle = NSBundle::bundleWithURL(url)?;
        let mut path = [0; libc::PATH_MAX as usize];
        let mut localized = [0; libc::PATH_MAX as usize];
        let selected = filesystem_path(url, &mut path)
            .map(|path| {
                selected_bundle(path.to_bytes(), localization_path(&bundle, &mut localized))
            })
            .unwrap_or_default();
        let launch_target = match selected
            .launch_lookup
            .filter(|_| has_application_extension(url))
        {
            Some(LaunchLookup::Registered) => selected.identifier.clone(),
            Some(LaunchLookup::Named) => url.path().map(|path| path.to_string()),
            None => None,
        };
        Some(SelectedBundleInfo {
            identifier: selected.identifier,
            display_name: selected
                .display_name
                .unwrap_or_else(|| bundle_filename(url)),
            launch_target,
        })
    })
}

/// Reads the current installation, using only the identifier when loading an icon.
pub fn installed_name_at_url(url: &NSURL, identifier_only: bool) -> Option<InstalledName> {
    autoreleasepool(|_| {
        if !url.isFileURL() {
            return None;
        }
        let mut path = [0; libc::PATH_MAX as usize];
        let mut localized = [0; libc::PATH_MAX as usize];
        let mut info = filesystem_path(url, &mut path)
            .map(|path| {
                if !identifier_only && let Some(bundle) = NSBundle::bundleWithURL(url) {
                    return installed_name(
                        path.to_bytes(),
                        localization_path(&bundle, &mut localized),
                    );
                }
                let plist = info_plist(Path::new(OsStr::from_bytes(path.to_bytes())));
                let identifier = read(&plist, |plist| {
                    string(plist, IDENTIFIER_KEY).map(|value| value.to_string())
                })
                .flatten();
                InstalledName {
                    identifier,
                    display_name: None,
                }
            })
            .unwrap_or_default();
        if !identifier_only {
            if !NSFileManager::defaultManager().fileExistsAtPath(url.path()?.as_ref()) {
                return None;
            }
            if info.display_name.is_none() {
                info.display_name = Some(bundle_filename(url));
            }
        }
        Some(info)
    })
}

fn bundle_filename(url: &NSURL) -> String {
    url.URLByDeletingPathExtension()
        .and_then(|url| url.lastPathComponent())
        .map_or_else(String::new, |name| name.to_string())
}

fn localization_path<'a>(bundle: &NSBundle, buffer: &'a mut [u8]) -> Option<&'a [u8]> {
    let resource = bundle.URLForResource_withExtension(
        Some(&NSString::from_str("InfoPlist")),
        Some(&NSString::from_str("strings")),
    )?;
    filesystem_path(&resource, buffer).map(CStr::to_bytes)
}

pub(crate) fn has_application_extension(url: &NSURL) -> bool {
    url.pathExtension().is_some_and(|extension| {
        extension
            .lowercaseString()
            .isEqualToString(&NSString::from_str("app"))
    })
}

fn selected_launch_lookup(identifier: &str) -> Option<LaunchLookup> {
    if identifier.is_empty() {
        return None;
    }
    let has_invalid_character = autoreleasepool(|_| {
        let identifier = NSString::from_str(identifier);
        [
            NSCharacterSet::whitespaceAndNewlineCharacterSet(),
            NSCharacterSet::controlCharacterSet(),
        ]
        .into_iter()
        .any(|set| identifier.rangeOfCharacterFromSet(&set).location != NSNotFound as usize)
    });
    if has_invalid_character {
        None
    } else {
        plan_application_launch(identifier).order.first().copied()
    }
}

fn name_values(plist: &NSDictionary) -> [Option<String>; 2] {
    [DISPLAY_NAME_KEY, NAME_KEY].map(|key| bounded_string(plist, key))
}

fn display_name(
    [display_name, name]: [Option<String>; 2],
    localization: Option<&[u8]>,
) -> Option<String> {
    let [localized_display_name, localized_name] = localization
        .and_then(|path| read(Path::new(OsStr::from_bytes(path)), name_values))
        .unwrap_or_default();
    select_display_name([localized_display_name, display_name, localized_name, name])
}

fn bounded_string(plist: &NSDictionary, key: &str) -> Option<String> {
    let value = string(plist, key)?.to_string();
    (value.len() <= MAX_NAME_BYTES).then_some(value)
}

pub(crate) fn can_open_url(url: &NSURL, expected_identifier: Option<&str>) -> bool {
    let mut buffer = [0; libc::PATH_MAX as usize];
    filesystem_path(url, &mut buffer).is_some_and(|path| can_open(path, expected_identifier))
}

pub(crate) fn filesystem_path<'a>(url: &NSURL, buffer: &'a mut [u8]) -> Option<&'a CStr> {
    // SAFETY: The supplied buffer is writable for the reported length.
    if !url.isFileURL()
        || !unsafe {
            url.getFileSystemRepresentation_maxLength(
                NonNull::from(&mut *buffer).cast(),
                buffer.len(),
            )
        }
    {
        return None;
    }
    CStr::from_bytes_until_nul(buffer).ok()
}

pub fn can_open(path: &CStr, expected_identifier: Option<&str>) -> bool {
    autoreleasepool(|_| {
        let directory = Path::new(OsStr::from_bytes(path.to_bytes()));
        if !directory.is_absolute() {
            return false;
        }
        if let Some(expected) = expected_identifier {
            // The identifier must come from fresh bytes, before consulting NSBundle's cache.
            let matches = read(&info_plist(directory), |plist| {
                let expected = NSString::from_str(expected);
                string(plist, IDENTIFIER_KEY)
                    .is_some_and(|identifier| bundle_identifier_matches(&identifier, &expected))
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
    let mut result = String::new();
    append_file_stamp(&mut result, path);
    result
}

fn append_file_stamp(revision: &mut String, path: &Path) {
    fn append(revision: &mut String, file: &fs::Metadata) {
        write!(
            revision,
            "{}:{}:{}:{}:{}:{:?}",
            file.dev(),
            file.ino(),
            file.len(),
            file.mtime(),
            file.mtime_nsec(),
            file.created().ok()
        )
        .expect("writing to a String succeeds");
    }

    if !revision.is_empty() {
        revision.push('|');
    }
    let Ok(file) = path.symlink_metadata() else {
        revision.push_str("missing");
        return;
    };
    append(revision, &file);
    if file.is_symlink() {
        revision.push(':');
        match path.metadata() {
            Ok(target) => append(revision, &target),
            Err(_) => revision.push_str("missing"),
        }
    }
}

pub fn resource_probe(path: &[u8], fields: Option<MetadataFields>) -> Option<ResourceProbe> {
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
    let mut revision = String::new();
    append_file_stamp(&mut revision, bundle);
    append_file_stamp(&mut revision, &resources);
    for path in localizations {
        append_file_stamp(&mut revision, &path.join("InfoPlist.strings"));
    }

    let plist = info_plist(bundle);
    let plist_stamp = file_stamp(&plist);
    let info = fields.map(|fields| metadata(&plist, fields));
    if let Some(info) = &info {
        // Do not cache a read under a replacement file's revision.
        if info_plist(bundle) != plist || file_stamp(&plist) != plist_stamp {
            return None;
        }
        append_file_stamp(&mut revision, &resources.join("Assets.car"));
        if let Some(name) = info.icon_file.as_deref().filter(|name| !name.is_empty()) {
            let name = name.trim_start_matches('/');
            let path = if Path::new(name).extension().is_none_or(OsStr::is_empty) {
                resources.join(format!("{name}.icns"))
            } else {
                resources.join(name)
            };
            append_file_stamp(&mut revision, &path);
        }
    }
    revision.push('|');
    revision.push_str(&plist_stamp);
    Some(ResourceProbe { revision, info })
}

fn metadata(path: &Path, fields: MetadataFields) -> Metadata {
    read(path, |plist| {
        let read_string = |key| string(plist, key).map(|value| value.to_string());
        let mut metadata = Metadata {
            identifier: read_string(IDENTIFIER_KEY),
            icon_file: read_string(ICON_FILE_KEY),
            ..Metadata::default()
        };
        if matches!(fields, MetadataFields::All) {
            metadata.display_name = read_string(DISPLAY_NAME_KEY);
            metadata.name = read_string(NAME_KEY);
        }
        metadata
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

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    struct Fixture(PathBuf);

    impl Fixture {
        fn new() -> Self {
            static NEXT_FIXTURE: AtomicUsize = AtomicUsize::new(0);
            let timestamp = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos();
            let sequence = NEXT_FIXTURE.fetch_add(1, Ordering::Relaxed);
            let path = std::env::temp_dir().join(format!(
                "desktop-applications-bundle-{}-{timestamp}-{sequence}",
                std::process::id()
            ));
            fs::create_dir(&path).unwrap();
            Self(path)
        }

        fn write_plist(&self, relative: &str, entries: &str) -> PathBuf {
            let path = self.0.join(relative);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(
                &path,
                format!(
                    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict>{entries}</dict></plist>"
                ),
            )
            .unwrap();
            path
        }

        fn url(&self, relative: &str, directory: bool) -> objc2::rc::Retained<NSURL> {
            let path = self.0.join(relative);
            NSURL::fileURLWithPath_isDirectory(
                &NSString::from_str(path.to_str().unwrap()),
                directory,
            )
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn selected_copies_with_the_same_identifier_keep_their_own_names() {
        let fixture = Fixture::new();
        for (index, (display_name, name, expected)) in [
            ("Chosen Copy", "Bundle Name", "Chosen Copy"),
            ("", "Bundle Name", "Bundle Name"),
            (" \n", "  Bundle 名  ", "  Bundle 名  "),
            ("\t ", "\n ", "Copy 3"),
            ("", "", "Copy 4"),
        ]
        .into_iter()
        .enumerate()
        {
            let bundle = format!("Copy {index}.app");
            fixture.write_plist(
                &format!("{bundle}/Contents/Info.plist"),
                &format!(
                    "<key>CFBundleIdentifier</key><string>com.example.same</string>
                     <key>CFBundleDisplayName</key><string>{display_name}</string>
                     <key>CFBundleName</key><string>{name}</string>"
                ),
            );
            let selected = selected_bundle_at_url(&fixture.url(&bundle, true)).unwrap();
            assert_eq!(selected.identifier.as_deref(), Some("com.example.same"));
            assert_eq!(selected.display_name, expected);
        }
    }

    #[test]
    fn selected_and_installed_names_read_fresh_localization_in_key_order() {
        let fixture = Fixture::new();
        let info = "Localized.app/Contents/Info.plist";
        let base_entries = "<key>CFBundleIdentifier</key><string> com.example.localized </string>
                            <key>CFBundleDevelopmentRegion</key><string>en</string>
                            <key>CFBundleName</key><string>Base Bundle Name</string>";
        fixture.write_plist(
            info,
            &format!(
                "{base_entries}<key>CFBundleDisplayName</key><string>Base Display Name</string>"
            ),
        );
        fixture.write_plist(
            "Registered.app/Contents/Info.plist",
            "<key>CFBundleIdentifier</key><string> com.example.localized </string>
             <key>CFBundleDisplayName</key><string>Registered Copy</string>",
        );
        let localized = "Localized.app/Contents/Resources/en.lproj/InfoPlist.strings";
        let strings = fixture.write_plist(
            localized,
            "<key>CFBundleDisplayName</key><string>Selected Localized Copy</string>",
        );
        let url = fixture.url("Localized.app", true);
        let assert_names = |expected: &str| {
            let selected = selected_bundle_at_url(&url).unwrap();
            let installed = installed_name_at_url(&url, false).unwrap();
            assert_eq!(
                selected.identifier.as_deref(),
                Some(" com.example.localized ")
            );
            assert_eq!(installed.identifier, selected.identifier);
            assert_eq!(selected.display_name, expected);
            assert_eq!(installed.display_name.as_deref(), Some(expected));
            assert!(selected.launch_target.is_none());
        };

        let registered =
            installed_name_at_url(&fixture.url("Registered.app", true), false).unwrap();
        assert_eq!(registered.display_name.as_deref(), Some("Registered Copy"));
        assert_names("Selected Localized Copy");
        fs::write(&strings, r#""CFBundleDisplayName" = "Updated Name";"#).unwrap();
        assert_names("Updated Name");
        fs::write(
            &strings,
            r#""CFBundleDisplayName" = " \n\t"; "CFBundleName" = "Lower Priority";"#,
        )
        .unwrap();
        assert_names("Base Display Name");
        fixture.write_plist(
            localized,
            "<key>CFBundleDisplayName</key><integer>1</integer>
             <key>CFBundleName</key><string>  Localized Bundle Name  </string>
             <key>CFBundleIdentifier</key><string>com.example.other</string>",
        );
        assert_names("Base Display Name");
        fixture.write_plist(info, base_entries);
        assert_names("  Localized Bundle Name  ");
        fs::remove_file(strings).unwrap();
        assert_names("Base Bundle Name");
    }

    #[test]
    fn installed_names_fall_back_when_selected_metadata_exceeds_the_read_limit() {
        let fixture = Fixture::new();
        fixture.write_plist(
            "Large.app/Contents/Info.plist",
            &format!(
                "<key>CFBundleIdentifier</key><string>com.example.large</string>
                 <key>CFBundleDisplayName</key><string>Oversized</string>
                 <key>padding</key><string>{}</string>",
                "x".repeat(MAX_METADATA_BYTES as usize)
            ),
        );
        let url = fixture.url("Large.app", true);
        let installed = installed_name_at_url(&url, false).unwrap();
        assert!(installed.identifier.is_none());
        assert_eq!(installed.display_name.as_deref(), Some("Large"));
        let selected = selected_bundle_at_url(&url).unwrap();
        assert_eq!(selected.identifier.as_deref(), Some("com.example.large"));
        assert_eq!(selected.display_name, "Oversized");
    }

    #[test]
    fn selected_lookup_rejects_remote_missing_and_plain_file_urls() {
        let fixture = Fixture::new();
        let remote =
            NSURL::URLWithString(&NSString::from_str("https://example.invalid/Selected.app"))
                .unwrap();
        fs::write(fixture.0.join("Plain File.app"), []).unwrap();
        for url in [
            remote,
            fixture.url("Missing.app", true),
            fixture.url("Plain File.app", false),
        ] {
            assert!(selected_bundle_at_url(&url).is_none());
        }
    }

    #[test]
    fn selected_launch_target_preserves_identifier_spelling_and_foundation_admission() {
        let fixture = Fixture::new();
        for (index, (identifier, lookup)) in [
            ("Team.Éxample", Some(LaunchLookup::Registered)),
            ("undotted", Some(LaunchLookup::Named)),
            ("internal~.tilde", Some(LaunchLookup::Registered)),
            ("good\\id.example", Some(LaunchLookup::Registered)),
            ("", None),
            (" leading.id", None),
            (".bad\u{200b}id", None),
            ("bad\u{feff}.id", None),
            ("bad\u{0085}.id", None),
            ("~bad.id", None),
            ("bad/id", None),
        ]
        .into_iter()
        .enumerate()
        {
            let bundle = format!("Launch {index}.APP");
            fixture.write_plist(
                &format!("{bundle}/Contents/Info.plist"),
                &format!("<key>CFBundleIdentifier</key><string>{identifier}</string>"),
            );
            let url = fixture.url(&bundle, true);
            let selected = selected_bundle_at_url(&url).unwrap();
            let target = match lookup {
                Some(LaunchLookup::Registered) => Some(identifier.to_owned()),
                Some(LaunchLookup::Named) => Some(url.path().unwrap().to_string()),
                None => None,
            };
            assert_eq!(selected.identifier.as_deref(), Some(identifier));
            assert_eq!(selected.launch_target, target, "{identifier:?}");
        }
    }

    #[test]
    fn selected_lookup_supports_flat_bundles_and_keeps_the_symlink_path() {
        let fixture = Fixture::new();
        let link = "Selected # %2F Cafe\u{301}.APP";
        const ENTRIES: &str = "<key>CFBundleIdentifier</key><string>flat</string>
                              <key>CFBundleName</key><string>Selected</string>";
        fixture.write_plist("Selected.app/Info.plist", ENTRIES);
        fixture.write_plist("Selected.bundle/Info.plist", ENTRIES);
        std::os::unix::fs::symlink("Selected.app", fixture.0.join(link)).unwrap();
        for (bundle, launches) in [
            ("Selected.app", true),
            ("Selected.bundle", false),
            (link, true),
        ] {
            let url = fixture.url(bundle, true);
            let selected = selected_bundle_at_url(&url).unwrap();
            assert_eq!(selected.identifier.as_deref(), Some("flat"));
            assert_eq!(selected.display_name, "Selected");
            assert_eq!(
                selected.launch_target,
                launches.then(|| url.path().unwrap().to_string())
            );
        }
    }

    #[test]
    fn icon_probe_uses_typed_metadata_and_keeps_legacy_entry_order() {
        let fixture = Fixture::new();
        fixture.write_plist(
            "Icon.app/Contents/Info.plist",
            r#"
<key>CFBundleName</key><string></string>
<key>CFBundleIdentifier</key><string> com.example.icon </string>
<key>CFBundleIconFile</key><string>Icon</string>
<key>CFBundleDisplayName</key><string>Display Name</string>"#,
        );
        for language in ["ja", "en"] {
            fixture.write_plist(
                &format!("Icon.app/Contents/Resources/{language}.lproj/InfoPlist.strings"),
                "",
            );
        }
        let bundle = fixture.0.join("Icon.app");
        let resources = bundle.join("Contents/Resources");
        let path = bundle.as_os_str().as_bytes();
        let all = resource_probe(path, Some(MetadataFields::All)).unwrap();
        let icon = resource_probe(path, Some(MetadataFields::Icon)).unwrap();
        assert_eq!(icon.revision, all.revision);
        let revision_paths = [
            bundle.clone(),
            resources.clone(),
            resources.join("en.lproj/InfoPlist.strings"),
            resources.join("ja.lproj/InfoPlist.strings"),
            resources.join("Assets.car"),
            resources.join("Icon.icns"),
            bundle.join("Contents/Info.plist"),
        ];
        assert_eq!(
            icon.revision,
            revision_paths
                .each_ref()
                .map(|path| file_stamp(path))
                .join("|")
        );
        let icon = icon.info.unwrap();
        assert_eq!(icon.identifier.as_deref(), Some(" com.example.icon "));
        assert_eq!(icon.icon_file.as_deref(), Some("Icon"));
        assert!(icon.display_name.is_none());
        assert!(icon.name.is_none());
        assert_eq!(
            all.info.unwrap().entries().collect::<Vec<_>>(),
            [
                ("CFBundleDisplayName", "Display Name"),
                ("CFBundleIconFile", "Icon"),
                ("CFBundleIdentifier", " com.example.icon "),
                ("CFBundleName", ""),
            ]
        );
    }
}

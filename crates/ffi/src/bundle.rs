use std::{ffi::c_void, panic::catch_unwind, ptr::null};

use desktop_applications::{
    LaunchLookup, LaunchTargetKind, RegistrationFailure, plan_application_launch,
    select_display_name,
};

use crate::{MAX_REQUEST_BYTES, ResourceText};

pub(super) fn text(value: Option<&str>) -> ResourceText {
    value.map_or(
        ResourceText {
            data: null(),
            length: 0,
        },
        |value| ResourceText {
            data: value.as_ptr(),
            length: value.len(),
        },
    )
}

#[cfg(target_os = "macos")]
fn normalized_identifier_text(value: Option<&str>) -> ResourceText {
    text(
        value
            .filter(|value| value.len() <= MAX_REQUEST_BYTES)
            .and_then(|value| {
                desktop_applications::IdentifierKind::Bundle
                    .normalized_value(value)
                    .ok()
            }),
    )
}

/// The native adapter resolves the selected kind against its installed apps.
#[repr(C)]
pub enum BundleLaunchKind {
    InvalidPath,
    ExplicitPath,
    RegisteredFirst,
    NamedFirst,
}

/// Visits one launch plan for a valid target. The optional filename is borrowed
/// UTF-8 and has a null data pointer when absent.
/// # Safety
/// Nonempty target bytes must be readable until return. Visit may be null.
/// Copy the borrowed filename before returning from the visitor.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_bundle_launch_plan(
    target: ResourceText,
    context: *mut c_void,
    visit: Option<extern "C" fn(*mut c_void, BundleLaunchKind, ResourceText)>,
) {
    let Some(visit) = visit else { return };
    if target.length > MAX_REQUEST_BYTES {
        return;
    }
    let Ok(target) = (unsafe { target.as_str() }) else {
        return;
    };
    let Ok(plan) = catch_unwind(|| plan_application_launch(target)) else {
        return;
    };
    let kind = match plan.kind {
        LaunchTargetKind::InvalidPath => BundleLaunchKind::InvalidPath,
        LaunchTargetKind::ExplicitPath => BundleLaunchKind::ExplicitPath,
        LaunchTargetKind::Search if plan.order.first() == Some(&LaunchLookup::Registered) => {
            BundleLaunchKind::RegisteredFirst
        }
        LaunchTargetKind::Search => BundleLaunchKind::NamedFirst,
    };
    visit(context, kind, text(plan.bundle_file_name.as_deref()));
}

#[repr(C)]
#[derive(Default)]
pub struct BundleRegistrationFallback {
    pub try_another_registration: u8,
    pub try_installed_name: u8,
}

/// Accepts an application launch error name. Unknown errors permit no fallback.
/// # Safety
/// The nonempty error bytes must remain readable until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_bundle_registration_fallback(
    error: ResourceText,
) -> BundleRegistrationFallback {
    if error.length > MAX_REQUEST_BYTES {
        return BundleRegistrationFallback::default();
    }
    let failure = match unsafe { error.as_str() } {
        Ok("invalidApplicationBundleURL") => RegistrationFailure::InvalidApplicationBundleUrl,
        Ok("invalidBundleIdentifier") => RegistrationFailure::InvalidBundleIdentifier,
        Ok("installedApplicationNotFound") => RegistrationFailure::InstalledApplicationNotFound,
        Ok("applicationBundleNotFound") => RegistrationFailure::ApplicationBundleNotFound,
        _ => return BundleRegistrationFallback::default(),
    };
    let fallback = failure.fallback();
    BundleRegistrationFallback {
        try_another_registration: u8::from(fallback.try_another_registration),
        try_installed_name: u8::from(fallback.try_installed_name),
    }
}

/// Returns one if this display name is usable. The caller supplies the priority.
/// # Safety
/// The nonempty candidate bytes must remain readable until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_bundle_name_is_usable(candidate: ResourceText) -> u8 {
    if candidate.length > MAX_REQUEST_BYTES {
        return 0;
    }
    let candidate = unsafe { candidate.as_str() }.ok();
    u8::from(select_display_name([candidate]).is_some())
}

#[repr(C)]
pub struct BundleMetadataEntry {
    pub key: ResourceText,
    pub value: ResourceText,
}

#[repr(C)]
pub struct BundleResourceView {
    /// Opaque UTF-8 revision for a resource probe; null for a metadata-only read.
    pub revision: ResourceText,
    /// Null when metadata was not requested. Nonnull with zero entries means empty metadata.
    pub metadata: *const BundleMetadataEntry,
    pub metadata_length: usize,
}

#[cfg(target_os = "macos")]
type ResourceVisitor = extern "C" fn(*mut c_void, BundleResourceView);

#[cfg(target_os = "macos")]
fn visit_resources(
    context: *mut c_void,
    visit: ResourceVisitor,
    revision: Option<&str>,
    metadata: Option<&crate::bundle_metadata::Metadata>,
) {
    let entries = metadata.map(|metadata| {
        metadata
            .entries()
            .map(|(key, value)| BundleMetadataEntry {
                key: text(Some(key)),
                value: text(Some(value)),
            })
            .collect::<Vec<_>>()
    });
    visit(
        context,
        BundleResourceView {
            revision: text(revision),
            metadata: entries.as_ref().map_or(null(), |entries| entries.as_ptr()),
            metadata_length: entries.as_ref().map_or(0, Vec::len),
        },
    );
}

#[cfg(target_os = "macos")]
unsafe fn path_bytes<'a>(path: ResourceText) -> Option<&'a [u8]> {
    if path.data.is_null() || path.length == 0 || path.length > MAX_REQUEST_BYTES {
        return None;
    }
    // SAFETY: The caller supplies readable bytes for the borrowed lifetime.
    let bytes = unsafe { std::slice::from_raw_parts(path.data, path.length) };
    (!bytes.contains(&0)).then_some(bytes)
}

#[cfg(target_os = "macos")]
unsafe fn with_path<Visitor>(
    path: ResourceText,
    flag: u8,
    visit: Option<Visitor>,
    read: impl FnOnce(&[u8], bool, Visitor),
) {
    let Some(visit) = visit else { return };
    if flag > 1 {
        return;
    }
    // SAFETY: The entry points require readable bytes until return.
    if let Some(path) = unsafe { path_bytes(path) } {
        read(path, flag == 1, visit);
    }
}

/// Visits fresh bundle metadata on macOS, or supplies no result on other platforms.
/// Pass one for a bundle directory and zero for a property list file.
/// # Safety
/// Path addresses readable filesystem bytes, which need not be UTF-8. Visit
/// may be null. The visitor must copy metadata before returning.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_bundle_metadata(
    path: ResourceText,
    installed: u8,
    context: *mut c_void,
    visit: Option<extern "C" fn(*mut c_void, BundleResourceView)>,
) {
    #[cfg(target_os = "macos")]
    // SAFETY: The caller supplies readable path bytes throughout the visit.
    unsafe {
        with_path(path, installed, visit, |path, installed, visit| {
            if let Ok(metadata) = catch_unwind(|| crate::bundle_metadata::lookup(path, installed)) {
                visit_resources(context, visit, None, Some(&metadata));
            }
        });
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (path, installed, context, visit);
}

/// Visits the normalized bundle identifier and selected display name on macOS.
/// Both use the same fresh base plist read. The optional localized path names
/// the InfoPlist.strings selected by the caller. Missing values have null data
/// pointers. Invalid inputs or other platforms supply no result.
/// # Safety
/// Both paths address readable filesystem bytes and may total up to 8 MiB.
/// Use null data and zero length for an absent localized path. Visit may be
/// null. The visitor must copy borrowed UTF-8 strings before returning.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_bundle_installed_name(
    path: ResourceText,
    localized_path: ResourceText,
    context: *mut c_void,
    visit: Option<extern "C" fn(*mut c_void, ResourceText, ResourceText)>,
) {
    #[cfg(target_os = "macos")]
    // SAFETY: The caller supplies readable filesystem bytes throughout the visit.
    unsafe {
        with_bundle_paths(path, localized_path, visit, |path, localization, visit| {
            if let Ok(name) =
                catch_unwind(|| crate::bundle_metadata::installed_name(path, localization))
            {
                visit(
                    context,
                    normalized_identifier_text(name.identifier.as_deref()),
                    text(name.display_name.as_deref()),
                );
            }
        });
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (path, localized_path, context, visit);
}

/// The launch target to keep for a selected application bundle.
#[repr(C)]
pub enum BundleSelectedLaunchTarget {
    Unavailable,
    Identifier,
    SelectedPath,
}

/// Visits a selected bundle's raw identifier, display name and launch target kind.
/// The optional localized path names the InfoPlist.strings selected by the caller.
/// The caller validates the selected URL before accepting the launch target kind.
/// Missing strings have null data pointers. Only macOS supplies a result.
/// # Safety
/// Both paths address readable filesystem bytes and may total up to 8 MiB.
/// Use null data and zero length for an absent localized path. Visit may be
/// null. The visitor must copy borrowed UTF-8 strings before returning.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_bundle_selected(
    path: ResourceText,
    localized_path: ResourceText,
    context: *mut c_void,
    visit: Option<
        extern "C" fn(*mut c_void, ResourceText, ResourceText, BundleSelectedLaunchTarget),
    >,
) {
    #[cfg(target_os = "macos")]
    // SAFETY: The caller supplies readable filesystem bytes throughout the visit.
    unsafe {
        with_bundle_paths(path, localized_path, visit, |path, localization, visit| {
            if let Ok(bundle) =
                catch_unwind(|| crate::bundle_metadata::selected_bundle(path, localization))
            {
                let launch_target = match bundle.launch_lookup {
                    Some(LaunchLookup::Registered) => BundleSelectedLaunchTarget::Identifier,
                    Some(LaunchLookup::Named) => BundleSelectedLaunchTarget::SelectedPath,
                    None => BundleSelectedLaunchTarget::Unavailable,
                };
                visit(
                    context,
                    text(bundle.identifier.as_deref()),
                    text(bundle.display_name.as_deref()),
                    launch_target,
                );
            }
        });
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (path, localized_path, context, visit);
}

/// Visits the final identifier, name and launch target for a selected file URL
/// (query 0), or the normalized identifier and name for an installation (query
/// 1). Query 2 reads only the installed identifier. Missing values have null
/// data pointers. An unavailable URL or unsupported query supplies no result.
/// # Safety
/// The URL must be null or a live NSURL kept alive until return. The synchronous
/// visitor must copy borrowed UTF-8 strings before returning and must not unwind.
#[cfg(target_os = "macos")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_visit_bundle_info(
    url: *const c_void,
    query: u32,
    context: *mut c_void,
    visit: Option<extern "C" fn(*mut c_void, ResourceText, ResourceText, ResourceText)>,
) {
    let Some(visit) = visit else { return };
    let read = || {
        // SAFETY: The caller keeps a nonnull NSURL alive throughout the call.
        let url = unsafe { url.cast::<desktop_applications_macos::NSURL>().as_ref()? };
        match query {
            0 => {
                let info = crate::bundle_metadata::selected_bundle_at_url(url)?;
                Some([info.identifier, Some(info.display_name), info.launch_target])
            }
            1 | 2 => {
                let info = crate::bundle_metadata::installed_name_at_url(url, query == 2)?;
                Some([info.identifier, info.display_name, None])
            }
            _ => None,
        }
    };
    if let Ok(Some([identifier, name, launch_target])) = catch_unwind(read) {
        let identifier = if query == 0 {
            text(identifier.as_deref())
        } else {
            normalized_identifier_text(identifier.as_deref())
        };
        visit(
            context,
            identifier,
            text(name.as_deref()),
            text(launch_target.as_deref()),
        );
    }
}

#[cfg(target_os = "macos")]
unsafe fn with_bundle_paths<Visitor>(
    path: ResourceText,
    localized_path: ResourceText,
    visit: Option<Visitor>,
    read: impl FnOnce(&[u8], Option<&[u8]>, Visitor),
) {
    let Some(visit) = visit else { return };
    if path.length.saturating_add(localized_path.length) > MAX_REQUEST_BYTES {
        return;
    }
    // SAFETY: Both inputs remain readable throughout this function.
    let Some(path) = (unsafe { path_bytes(path) }) else {
        return;
    };
    let localization = if localized_path.data.is_null() && localized_path.length == 0 {
        None
    } else {
        // SAFETY: Both inputs remain readable throughout this function.
        let Some(path) = (unsafe { path_bytes(localized_path) }) else {
            return;
        };
        Some(path)
    };
    read(path, localization, visit);
}

/// Visits an installed bundle revision and, when include_icon is one, metadata.
/// No visit is made when the bundle is unavailable or on other platforms.
/// # Safety
/// Path addresses readable filesystem bytes, which need not be UTF-8. Visit
/// may be null. The visitor must copy borrowed strings and entries before returning.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_bundle_probe(
    path: ResourceText,
    include_icon: u8,
    context: *mut c_void,
    visit: Option<extern "C" fn(*mut c_void, BundleResourceView)>,
) {
    #[cfg(target_os = "macos")]
    // SAFETY: The caller supplies readable path bytes throughout the visit.
    unsafe {
        use crate::bundle_metadata::{MetadataFields, resource_probe};
        with_path(path, include_icon, visit, |path, include_icon, visit| {
            let fields = include_icon.then_some(MetadataFields::All);
            if let Ok(Some(probe)) = catch_unwind(|| resource_probe(path, fields)) {
                visit_resources(context, visit, Some(&probe.revision), probe.info.as_ref());
            }
        });
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (path, include_icon, context, visit);
}

/// Visits a resource cache revision and, when include_icon is one, the normalized
/// identifier from the same plist read used for the icon revision. A missing or
/// invalid identifier has a null data pointer. An unavailable bundle supplies no
/// result, as do invalid arguments and platforms other than macOS.
/// # Safety
/// Path addresses readable filesystem bytes, which need not be UTF-8. Visit
/// may be null. The visitor must copy any retained strings before returning.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_bundle_resource_probe(
    path: ResourceText,
    include_icon: u8,
    context: *mut c_void,
    visit: Option<extern "C" fn(*mut c_void, ResourceText, ResourceText)>,
) {
    #[cfg(target_os = "macos")]
    // SAFETY: The caller supplies readable path bytes throughout the visit.
    unsafe {
        use crate::bundle_metadata::{MetadataFields, resource_probe};
        with_path(path, include_icon, visit, |path, include_icon, visit| {
            let fields = include_icon.then_some(MetadataFields::Icon);
            if let Ok(Some(probe)) = catch_unwind(|| resource_probe(path, fields)) {
                let identifier = probe
                    .info
                    .as_ref()
                    .and_then(|info| info.identifier.as_deref());
                visit(
                    context,
                    text(Some(&probe.revision)),
                    normalized_identifier_text(identifier),
                );
            }
        });
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (path, include_icon, context, visit);
}

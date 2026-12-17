//! Native C interfaces for application identity, bundle queries and resources.
mod bundle;
#[cfg(target_os = "macos")]
use desktop_applications_macos::bundle_metadata;
#[cfg(target_os = "macos")]
use std::panic::catch_unwind;
mod identity;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "macos")]
mod macos_control;
#[cfg(target_os = "macos")]
mod macos_events;
#[cfg(target_os = "macos")]
mod macos_instance;
#[cfg(target_os = "macos")]
mod macos_opening;
#[cfg(target_os = "macos")]
mod macos_opening_request;
#[cfg(target_os = "macos")]
mod macos_resources;
#[cfg(target_os = "macos")]
mod macos_running_changes;
#[cfg(target_os = "macos")]
mod observer_context;
mod resource_cache;
pub use bundle::*;
pub use identity::*;
#[cfg(target_os = "macos")]
pub use macos::*;
#[cfg(target_os = "macos")]
pub use macos_control::*;
#[cfg(target_os = "macos")]
pub use macos_events::*;
#[cfg(target_os = "macos")]
pub use macos_instance::*;
#[cfg(target_os = "macos")]
pub use macos_opening::*;
#[cfg(target_os = "macos")]
pub use macos_opening_request::*;
#[cfg(target_os = "macos")]
pub use macos_resources::*;
#[cfg(target_os = "macos")]
pub use macos_running_changes::*;
#[cfg(target_os = "macos")]
pub use observer_context::MacosObserverContextDestructor;
pub use resource_cache::*;

#[cfg(test)]
mod transport_tests;

const MAX_REQUEST_BYTES: usize = 8 * 1024 * 1024;

pub const DESKTOP_APPLICATIONS_ABI_VERSION: u32 = 22u32;

#[unsafe(no_mangle)]
pub extern "C" fn desktop_applications_abi_version() -> u32 {
    DESKTOP_APPLICATIONS_ABI_VERSION
}

/// Checks an absolute macOS app directory's executable, optionally requiring a
/// fresh bundle identifier. Returns one when the bundle can be opened, zero
/// on rejection or on other platforms. Does not open the app.
///
/// # Safety
/// The filesystem path must address `path_length` readable bytes. The optional
/// expected identifier is a readable UTF-8 view. Both are borrowed for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_bundle_can_open(
    path: *const u8,
    path_length: usize,
    expected_identifier: *const ResourceText,
) -> u8 {
    #[cfg(target_os = "macos")]
    {
        let check = || -> Option<bool> {
            if path.is_null() || path_length == 0 || path_length > MAX_REQUEST_BYTES {
                return None;
            }
            // SAFETY: The caller guarantees the path and optional identifier view.
            let path = unsafe { std::slice::from_raw_parts(path, path_length) };
            let expected = unsafe { expected_identifier.as_ref() };
            let identifier = match expected {
                Some(text) if text.length <= MAX_REQUEST_BYTES - path_length => {
                    Some(unsafe { text.as_str() }.ok()?)
                }
                Some(_) => return None,
                None => None,
            };
            let path = std::ffi::CString::new(path).ok()?;
            Some(bundle_metadata::can_open(&path, identifier))
        };
        u8::from(catch_unwind(check).ok().flatten() == Some(true))
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (path, path_length, expected_identifier);
        0
    }
}

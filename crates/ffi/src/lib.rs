//! Native C interfaces for application identity, bundle queries and resources.
use desktop_applications::{
    ApplicationLaunchPlan, RegistrationFailure, RegistrationFallback, plan_application_launch,
    select_display_name,
};
use serde::{Deserialize, Serialize};
use std::panic::catch_unwind;
#[cfg(target_os = "macos")]
mod bundle_metadata;
mod identity;
mod resource_cache;
pub use identity::*;
pub use resource_cache::*;

#[cfg(test)]
mod transport_tests;

pub struct Buffer(Vec<u8>);

const MAX_REQUEST_BYTES: usize = 8 * 1024 * 1024;

pub const DESKTOP_APPLICATIONS_ABI_VERSION: u32 = 11u32;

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

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", deny_unknown_fields)]
enum BundleQuery {
    Launch {
        target: String,
    },
    RegistrationFailure {
        error: RegistrationFailure,
    },
    DisplayName {
        candidates: Vec<Option<String>>,
    },
    #[cfg(target_os = "macos")]
    Metadata {
        path: Vec<u8>,
        #[serde(default)]
        installed: bool,
    },
    #[cfg(target_os = "macos")]
    ResourceProbe {
        path: Vec<u8>,
        #[serde(rename = "includeIcon")]
        include_icon: bool,
    },
}

#[derive(Serialize)]
#[serde(untagged)]
enum BundleReply {
    Launch(ApplicationLaunchPlan),
    RegistrationFallback(RegistrationFallback),
    DisplayName(Option<String>),
    #[cfg(target_os = "macos")]
    Metadata(bundle_metadata::Metadata),
    #[cfg(target_os = "macos")]
    ResourceProbe(Option<bundle_metadata::ResourceProbe>),
}

impl BundleQuery {
    fn reply(self) -> BundleReply {
        match self {
            Self::Launch { target } => BundleReply::Launch(plan_application_launch(&target)),
            Self::RegistrationFailure { error } => {
                BundleReply::RegistrationFallback(error.fallback())
            }
            Self::DisplayName { candidates } => {
                BundleReply::DisplayName(select_display_name(candidates))
            }
            #[cfg(target_os = "macos")]
            Self::Metadata { path, installed } => {
                BundleReply::Metadata(bundle_metadata::lookup(&path, installed))
            }
            #[cfg(target_os = "macos")]
            Self::ResourceProbe { path, include_icon } => {
                BundleReply::ResourceProbe(bundle_metadata::resource_probe(&path, include_icon))
            }
        }
    }
}

fn query(operation: u32, input: &[u8]) -> Buffer {
    match operation {
        5 => response(
            serde_json::from_slice::<BundleQuery>(input)
                .map(BundleQuery::reply)
                .map_err(|error| error.to_string()),
        ),
        _ => response::<()>(Err("Unknown operation".into())),
    }
}

fn response<T: Serialize>(result: Result<T, String>) -> Buffer {
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    enum Response<T> {
        Value(T),
        Error(String),
    }
    let value = match result {
        Ok(value) => Response::Value(value),
        Err(error) => Response::Error(error),
    };
    Buffer(serde_json::to_vec(&value).expect("serializable response"))
}

/// Bundle launch, fresh metadata, installed resources and display name queries (5).
///
/// Input is UTF-8 JSON, at most 8 MiB. The owned result contains either `value`
/// or `error`. Null indicates null/oversized input or a caught panic.
///
/// # Safety
/// Input must address `length` readable bytes for the call. Release the result
/// exactly once after copying any borrowed bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_query(
    operation: u32,
    input: *const u8,
    length: usize,
) -> *mut Buffer {
    if input.is_null() || length > MAX_REQUEST_BYTES {
        return std::ptr::null_mut();
    }
    catch_unwind(|| {
        // The caller guarantees readability for the duration of this call.
        let bytes = unsafe { std::slice::from_raw_parts(input, length) };
        Box::into_raw(Box::new(query(operation, bytes)))
    })
    .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `buffer` must be null or a live result returned by this library. If `length`
/// is nonnull and aligned, it must be writable. Copy borrowed bytes before
/// releasing the result.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_buffer_data(
    buffer: *const Buffer,
    length: *mut usize,
) -> *const u8 {
    if length.is_null() || !length.is_aligned() {
        return std::ptr::null();
    }
    unsafe {
        *length = 0;
    }
    let Some(buffer) = (unsafe { buffer.as_ref() }) else {
        return std::ptr::null();
    };
    unsafe {
        *length = buffer.0.len();
    }
    buffer.0.as_ptr()
}

/// # Safety
/// A nonnull pointer must be a live result returned by this library, released
/// exactly once. Null is accepted.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_buffer_free(buffer: *mut Buffer) {
    if !buffer.is_null() {
        drop(unsafe { Box::from_raw(buffer) });
    }
}

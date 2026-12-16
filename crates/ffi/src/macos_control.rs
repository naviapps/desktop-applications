use std::panic::catch_unwind;

use desktop_applications::IdentifierKind;
use desktop_applications_macos::{
    ApplicationControl, ApplicationControlError, activate_current_application,
    control_running_application,
};
use objc2::MainThreadMarker;

use crate::{MAX_REQUEST_BYTES, TargetView};

#[repr(C)]
pub enum MacosControlStatus {
    Accepted,
    InvalidInput,
    InvalidProcessIdentifier,
    InvalidBundleIdentifier,
    ApplicationNotFound,
    ApplicationTerminated,
    ApplicationBundleIdentifierUnavailable,
    ApplicationBundleIdentifierMismatch,
    RequestRejected,
    ProcessIdentityUnavailable,
    ProcessIdentityMismatch,
}

impl From<ApplicationControlError> for MacosControlStatus {
    fn from(error: ApplicationControlError) -> Self {
        match error {
            ApplicationControlError::InvalidProcessIdentifier => Self::InvalidProcessIdentifier,
            ApplicationControlError::InvalidBundleIdentifier => Self::InvalidBundleIdentifier,
            ApplicationControlError::ApplicationNotFound => Self::ApplicationNotFound,
            ApplicationControlError::ApplicationTerminated => Self::ApplicationTerminated,
            ApplicationControlError::ApplicationBundleIdentifierUnavailable => {
                Self::ApplicationBundleIdentifierUnavailable
            }
            ApplicationControlError::ApplicationBundleIdentifierMismatch => {
                Self::ApplicationBundleIdentifierMismatch
            }
            ApplicationControlError::RequestRejected => Self::RequestRejected,
            ApplicationControlError::ProcessIdentityUnavailable => Self::ProcessIdentityUnavailable,
            ApplicationControlError::ProcessIdentityMismatch => Self::ProcessIdentityMismatch,
        }
    }
}

/// Requests activation of the current app on the main thread. The result
/// reports AppKit's admission of the request.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_applications_macos_activate_current(
    options: usize,
) -> MacosControlStatus {
    let Some(main_thread) = MainThreadMarker::new() else {
        return MacosControlStatus::RequestRejected;
    };
    catch_unwind(|| activate_current_application(main_thread, options))
        .map(|result| {
            result.map_or_else(MacosControlStatus::from, |()| MacosControlStatus::Accepted)
        })
        .unwrap_or(MacosControlStatus::RequestRejected)
}

/// Revalidates a recorded process and requests activation (0), hide (1),
/// graceful termination (2), or forced termination (3) against the retained
/// AppKit application. Call on the main thread. Options only apply to activation.
/// # Safety
/// The optional identifier and its nonempty UTF-8 view must stay readable until
/// return. A view larger than 8 MiB is rejected without reading its bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_control(
    target: TargetView,
    operation: u32,
    activation_options: usize,
) -> MacosControlStatus {
    let Some(main_thread) = MainThreadMarker::new() else {
        return MacosControlStatus::RequestRejected;
    };
    let request = match operation {
        0 => ApplicationControl::Activate(activation_options),
        1 => ApplicationControl::Hide,
        2 => ApplicationControl::Terminate,
        3 => ApplicationControl::ForceTerminate,
        _ => return MacosControlStatus::InvalidInput,
    };
    let Ok(identifier) = (unsafe { target.identifier() }) else {
        return MacosControlStatus::InvalidInput;
    };
    if target.terminated > 1 {
        return MacosControlStatus::InvalidInput;
    }
    let identifier = match identifier {
        // Preserve the validation order for snapshots with an oversized bundle identifier.
        Some(id) if id.value.length > MAX_REQUEST_BYTES && id.kind == 0 => {
            Some((IdentifierKind::Bundle, ""))
        }
        Some(id) if id.value.length <= MAX_REQUEST_BYTES => match unsafe { id.parts() } {
            Ok(parts) => Some(parts),
            Err(_) => return MacosControlStatus::InvalidInput,
        },
        Some(_) => return MacosControlStatus::InvalidInput,
        None => None,
    };
    catch_unwind(|| control_running_application(main_thread, target.target(identifier), request))
        .map(|result| {
            result.map_or_else(MacosControlStatus::from, |()| MacosControlStatus::Accepted)
        })
        .unwrap_or(MacosControlStatus::RequestRejected)
}

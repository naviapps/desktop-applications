use std::{
    ffi::c_void,
    panic::{AssertUnwindSafe, catch_unwind},
    ptr::null_mut,
};

use desktop_applications_macos::{NSWorkspace, RunningApplicationInstance};
use objc2::MainThreadMarker;

use crate::{MacosTextVisitor, bundle::text};

pub struct MacosApplicationInstance(RunningApplicationInstance);

fn owned_instance(instance: Option<RunningApplicationInstance>) -> *mut MacosApplicationInstance {
    instance.map_or(null_mut(), |instance| {
        Box::into_raw(Box::new(MacosApplicationInstance(instance)))
    })
}

/// Creates an owned instance for a live PID with an exact launch date, or
/// returns null. This function can run off the main thread.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_applications_macos_instance_capture(
    process_identifier: i32,
) -> *mut MacosApplicationInstance {
    owned_instance(
        catch_unwind(|| RunningApplicationInstance::capture(process_identifier))
            .ok()
            .flatten(),
    )
}

/// Creates an owned instance for the frontmost application on the main thread.
/// A null workspace selects the shared NSWorkspace.
/// # Safety
/// An explicit workspace pointer must address a live NSWorkspace for the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_instance_capture_frontmost(
    workspace: *const c_void,
) -> *mut MacosApplicationInstance {
    if MainThreadMarker::new().is_none() {
        return null_mut();
    }
    let capture = || match unsafe { workspace.cast::<NSWorkspace>().as_ref() } {
        Some(workspace) => RunningApplicationInstance::capture_frontmost(workspace),
        None => RunningApplicationInstance::capture_frontmost_shared(),
    };
    owned_instance(catch_unwind(capture).ok().flatten())
}

/// Returns the recorded PID, or zero for a null handle. Optionally visits the
/// original bundle identifier, with a null data pointer when absent.
/// # Safety
/// Pass a null or live handle. Keep it alive for the call. The visitor must
/// not unwind and must copy the text before returning to retain it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_instance_describe(
    instance: *const MacosApplicationInstance,
    context: *mut c_void,
    visit: MacosTextVisitor,
) -> i32 {
    let Some(instance) = (unsafe { instance.as_ref() }) else {
        return 0;
    };
    if let Some(visit) = visit {
        visit(context, text(instance.0.bundle_identifier()));
    }
    instance.0.process_identifier()
}

/// Rechecks the retained application against a live lookup by PID. Returns one
/// for the same instance and can be called off the main thread.
/// # Safety
/// Pass a null or live handle. Keep it alive for the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_instance_is_current(
    instance: *const MacosApplicationInstance,
) -> u8 {
    let check = || unsafe { instance.as_ref() }.is_some_and(|instance| instance.0.is_current());
    // Revalidation only borrows the retained record and can be attempted again.
    u8::from(catch_unwind(AssertUnwindSafe(check)).unwrap_or(false))
}

/// Rechecks the retained application against the frontmost app on the main
/// thread. A null workspace selects the shared NSWorkspace.
/// # Safety
/// Pass a null or live handle and keep it alive for the call. An explicit
/// workspace pointer must address a live NSWorkspace for the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_instance_is_current_frontmost(
    instance: *const MacosApplicationInstance,
    workspace: *const c_void,
) -> u8 {
    if MainThreadMarker::new().is_none() {
        return 0;
    }
    let check = || {
        let Some(instance) = (unsafe { instance.as_ref() }) else {
            return false;
        };
        match unsafe { workspace.cast::<NSWorkspace>().as_ref() } {
            Some(workspace) => instance.0.is_current_frontmost(workspace),
            None => instance.0.is_current_frontmost_shared(),
        }
    };
    u8::from(catch_unwind(AssertUnwindSafe(check)).unwrap_or(false))
}

/// Releases an owned instance. A null input has no effect.
/// # Safety
/// A nonnull handle must be exclusively owned with no calls in flight.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_instance_destroy(
    instance: *mut MacosApplicationInstance,
) {
    if !instance.is_null() {
        drop(unsafe { Box::from_raw(instance) });
    }
}

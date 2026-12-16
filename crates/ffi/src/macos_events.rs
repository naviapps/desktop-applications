use std::{ffi::c_void, panic::catch_unwind, ptr};

use desktop_applications::Lifecycle;
use desktop_applications_macos::{
    ApplicationEventSubscription, NSWorkspace, observe_application_events,
};
use objc2::MainThreadMarker;

use crate::{
    MacosObserverContextDestructor, MacosSnapshotView, macos::snapshot_view,
    observer_context::MacosObserverContext,
};

pub const DESKTOP_APPLICATIONS_MACOS_EVENT_LAUNCHED: u32 = 1;
pub const DESKTOP_APPLICATIONS_MACOS_EVENT_TERMINATED: u32 = 2;
pub const DESKTOP_APPLICATIONS_MACOS_EVENT_ACTIVATED: u32 = 4;
pub const DESKTOP_APPLICATIONS_MACOS_EVENT_DEACTIVATED: u32 = 8;

pub struct MacosEventSubscription {
    _subscription: ApplicationEventSubscription,
}

pub type MacosEventVisitor =
    Option<extern "C" fn(context: *mut c_void, lifecycle: u32, snapshot: *const MacosSnapshotView)>;

fn lifecycle_bit(lifecycle: Lifecycle) -> u32 {
    match lifecycle {
        Lifecycle::Launched => DESKTOP_APPLICATIONS_MACOS_EVENT_LAUNCHED,
        Lifecycle::Terminated => DESKTOP_APPLICATIONS_MACOS_EVENT_TERMINATED,
        Lifecycle::Activated => DESKTOP_APPLICATIONS_MACOS_EVENT_ACTIVATED,
        Lifecycle::Deactivated => DESKTOP_APPLICATIONS_MACOS_EVENT_DEACTIVATED,
    }
}

/// Installs observers synchronously on the main thread. The mask combines the
/// lifecycle bits. Each main-queue callback receives the single matching bit.
/// Unknown bits are ignored. Returns null when no observer is installed.
/// When provided, destroy_context is called once, including on failure and
/// after any in-flight visitor ends.
/// # Safety
/// Workspace is a null or live NSWorkspace pointer borrowed for this call.
/// The context must be valid for each visit and destruction. The callbacks must
/// not unwind, and the destructor may run on any thread. Copy the snapshot and
/// its borrowed strings before the visitor returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_observe_events(
    workspace: *const c_void,
    lifecycle_mask: u32,
    visit: MacosEventVisitor,
    context: *mut c_void,
    destroy_context: MacosObserverContextDestructor,
) -> *mut MacosEventSubscription {
    let context = MacosObserverContext::new(context, destroy_context);
    let subscribe = || {
        let main_thread = MainThreadMarker::new()?;
        let visit = visit?;
        // SAFETY: The caller guarantees the workspace pointer.
        let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
        let lifecycles = [
            Lifecycle::Launched,
            Lifecycle::Terminated,
            Lifecycle::Activated,
            Lifecycle::Deactivated,
        ]
        .into_iter()
        .filter(|&lifecycle| lifecycle_mask & lifecycle_bit(lifecycle) != 0)
        .collect::<Vec<_>>();
        let subscription =
            observe_application_events(main_thread, workspace, &lifecycles, move |event| {
                let snapshot = snapshot_view(&event.application);
                visit(context.as_ptr(), lifecycle_bit(event.lifecycle), &snapshot);
            })?;
        Some(Box::into_raw(Box::new(MacosEventSubscription {
            _subscription: subscription,
        })))
    };
    catch_unwind(subscribe)
        .ok()
        .flatten()
        .unwrap_or(ptr::null_mut())
}

/// Removes the observers on any thread. A visitor already in flight may finish.
/// # Safety
/// Pass null or transfer a live subscription returned by observe_events exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_cancel_events(
    subscription: *mut MacosEventSubscription,
) {
    if !subscription.is_null() {
        // SAFETY: The caller transfers its live subscription exactly once.
        drop(unsafe { Box::from_raw(subscription) });
    }
}

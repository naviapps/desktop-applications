use std::{
    ffi::c_void,
    panic::{AssertUnwindSafe, catch_unwind},
    ptr::null_mut,
};

use desktop_applications_macos::{NSWorkspace, RunningApplicationChanges};
use objc2::MainThreadMarker;

use crate::{MacosObserverContextDestructor, observer_context::MacosObserverContext};

pub struct MacosRunningChanges(RunningApplicationChanges);

pub type MacosRunningChangesCallback = Option<extern "C" fn(context: *mut c_void)>;

/// Registers workspace membership and application policy observation on the
/// main thread. Returns null on failure. Registration sends no initial callback.
/// Takes ownership of the context and calls the supplied destructor once, even
/// on failure.
/// # Safety
/// The workspace must be null or a live NSWorkspace. The callback and destructor
/// can run on any thread and must not unwind. The callback only signals pending
/// changes and must not call reconcile or cancel on the handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_observe_running_changes(
    workspace: *const c_void,
    callback: MacosRunningChangesCallback,
    context: *mut c_void,
    destroy_context: MacosObserverContextDestructor,
) -> *mut MacosRunningChanges {
    let context = MacosObserverContext::new(context, destroy_context);
    let subscribe = || {
        let main_thread = MainThreadMarker::new()?;
        let callback = callback?;
        // SAFETY: The caller supplies a null or live NSWorkspace pointer.
        let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
        let changes = RunningApplicationChanges::observe(
            workspace,
            move || callback(context.as_ptr()),
            main_thread,
        );
        Some(Box::into_raw(Box::new(MacosRunningChanges(changes))))
    };
    catch_unwind(subscribe).ok().flatten().unwrap_or(null_mut())
}

/// Updates policy observers after an invalidation, before reading a snapshot.
/// # Safety
/// Call on the main thread with a null or live handle and no concurrent calls.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_reconcile_running_changes(
    changes: *mut MacosRunningChanges,
) {
    if MainThreadMarker::new().is_none() {
        return;
    }
    // SAFETY: The caller supplies a null or exclusively borrowed live handle.
    if let Some(changes) = unsafe { changes.as_mut() } {
        let _ = catch_unwind(AssertUnwindSafe(|| changes.0.reconcile()));
    }
}

/// Removes all observers and consumes the handle. A null handle has no effect.
/// A callback already in flight keeps the context alive until it returns.
/// # Safety
/// Call on the main thread. A nonnull handle must be exclusively owned and must
/// never be used after this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_cancel_running_changes(
    changes: *mut MacosRunningChanges,
) {
    if MainThreadMarker::new().is_some() && !changes.is_null() {
        // SAFETY: The caller supplies the exclusively owned handle from observe.
        drop(unsafe { Box::from_raw(changes) });
    }
}

#[cfg(test)]
mod tests {
    use std::{
        ptr::{from_ref, null},
        sync::atomic::{AtomicUsize, Ordering},
    };

    use super::*;

    #[test]
    fn rejected_subscription_destroys_the_context_once() {
        struct Counts {
            callbacks: AtomicUsize,
            destructions: AtomicUsize,
        }

        extern "C" fn invalidate(context: *mut c_void) {
            // SAFETY: The test passes a live Counts reference.
            let counts = unsafe { &*context.cast::<Counts>() };
            counts.callbacks.fetch_add(1, Ordering::Relaxed);
        }

        extern "C" fn destroy(context: *mut c_void) {
            // SAFETY: The test passes a live Counts reference.
            let counts = unsafe { &*context.cast::<Counts>() };
            counts.destructions.fetch_add(1, Ordering::Relaxed);
        }

        let counts = Counts {
            callbacks: AtomicUsize::new(0),
            destructions: AtomicUsize::new(0),
        };
        // SAFETY: The null workspace is rejected and the callbacks borrow
        // counts, which stays live throughout the call.
        let changes = unsafe {
            desktop_applications_macos_observe_running_changes(
                null(),
                Some(invalidate),
                from_ref(&counts).cast_mut().cast(),
                Some(destroy),
            )
        };

        assert!(changes.is_null());
        assert_eq!(counts.callbacks.load(Ordering::Relaxed), 0);
        assert_eq!(counts.destructions.load(Ordering::Relaxed), 1);
    }
}

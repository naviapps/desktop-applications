use std::{
    ffi::c_void,
    panic::{AssertUnwindSafe, catch_unwind},
    ptr::null_mut,
};

use desktop_applications_macos::{
    NSWorkspace, RunningApplicationChanges, regular_application_labels,
};
use objc2::MainThreadMarker;

use crate::{
    MacosObserverContextDestructor, ResourceText, bundle::text,
    observer_context::MacosObserverContext,
};

pub struct MacosRunningChanges(RunningApplicationChanges);

pub type MacosRunningChangesCallback = Option<extern "C" fn(context: *mut c_void)>;

pub type MacosApplicationLabelVisitor = Option<
    extern "C" fn(
        context: *mut c_void,
        bundle_identifier: ResourceText,
        display_name: ResourceText,
    ),
>;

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

/// Visits live regular applications with both labels in workspace order.
/// A live changes handle selects its own workspace and reconciles observation
/// before reading the labels. Otherwise the supplied workspace is queried.
/// # Safety
/// Call on the main thread. Pass a null or exclusively borrowed live changes
/// handle. If it is null, pass a null or live NSWorkspace pointer. The visitor
/// must not unwind. Each UTF-8 label is borrowed only for its callback.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_visit_regular_application_labels(
    workspace: *const c_void,
    changes: *mut MacosRunningChanges,
    context: *mut c_void,
    visit: MacosApplicationLabelVisitor,
) {
    let Some(visit) = visit else { return };
    if MainThreadMarker::new().is_none() {
        return;
    }
    let lookup = || {
        // SAFETY: The caller supplies a null or exclusively borrowed live handle.
        if let Some(changes) = unsafe { changes.as_mut() } {
            Some(changes.0.regular_application_labels())
        } else {
            // SAFETY: The caller supplies a null or live NSWorkspace pointer.
            let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
            Some(regular_application_labels(workspace))
        }
    };
    if let Ok(Some(labels)) = catch_unwind(AssertUnwindSafe(lookup)) {
        for label in labels {
            visit(
                context,
                text(Some(&label.bundle_identifier)),
                text(Some(&label.display_name)),
            );
        }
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

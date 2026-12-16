use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    ptr::NonNull,
    sync::{Arc, Mutex, PoisonError},
};

use block2::RcBlock;
use desktop_applications::{ApplicationEvent, Lifecycle};
use objc2::{
    MainThreadMarker,
    rc::{Retained, autoreleasepool},
    runtime::ProtocolObject,
};
use objc2_app_kit::{
    NSRunningApplication, NSWorkspace, NSWorkspaceApplicationKey,
    NSWorkspaceDidActivateApplicationNotification, NSWorkspaceDidDeactivateApplicationNotification,
    NSWorkspaceDidLaunchApplicationNotification, NSWorkspaceDidTerminateApplicationNotification,
};
use objc2_foundation::{
    NSNotification, NSNotificationCenter, NSNotificationName, NSObjectProtocol, NSOperationQueue,
};

use crate::snapshot;

type EventVisitor = dyn Fn(ApplicationEvent) + Send + Sync;

/// Observes selected events on the main queue until dropped.
pub struct ApplicationEventSubscription {
    center: Retained<NSNotificationCenter>,
    registrations: Vec<Retained<ProtocolObject<dyn NSObjectProtocol>>>,
    visitor: Arc<Mutex<Option<Arc<EventVisitor>>>>,
}

// SAFETY: NotificationCenter returns these opaque Foundation tokens for
// removal through its thread-safe API. We use the tokens only for removal and
// reference counting. The captured visitor can be called and dropped safely.
unsafe impl Send for ApplicationEventSubscription {}

impl Drop for ApplicationEventSubscription {
    fn drop(&mut self) {
        let visitor = self
            .visitor
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take();
        autoreleasepool(|_| {
            for registration in self.registrations.drain(..) {
                // SAFETY: Each registration came from this center.
                unsafe { self.center.removeObserver(registration.as_ref()) };
            }
        });
        drop(visitor);
    }
}

/// Registers each requested lifecycle on the supplied workspace before returning.
///
/// The visitor receives owned snapshots on the main operation queue. Dropping
/// the subscription detaches all observers. An in-flight visitor can finish
/// after the subscription is dropped.
pub fn observe_application_events(
    _main_thread: MainThreadMarker,
    workspace: &NSWorkspace,
    lifecycles: &[Lifecycle],
    visit: impl Fn(ApplicationEvent) + Send + Sync + 'static,
) -> Option<ApplicationEventSubscription> {
    if lifecycles.is_empty() {
        return None;
    }
    autoreleasepool(|_| {
        let mut subscription = ApplicationEventSubscription {
            center: workspace.notificationCenter(),
            registrations: Vec::with_capacity(lifecycles.len()),
            visitor: Arc::new(Mutex::new(Some(Arc::new(visit)))),
        };
        let queue = NSOperationQueue::mainQueue();
        for &lifecycle in lifecycles {
            let visitor = Arc::clone(&subscription.visitor);
            let block = RcBlock::new(move |notification: NonNull<NSNotification>| {
                // A copied Foundation block may run after removal. Taking an
                // owned visitor under the lock keeps it alive through delivery.
                let visit = visitor
                    .lock()
                    .unwrap_or_else(PoisonError::into_inner)
                    .clone();
                let Some(visit) = visit else {
                    return;
                };
                let _ = catch_unwind(AssertUnwindSafe(|| {
                    // SAFETY: Foundation borrows the notification for this call.
                    if let Some(application) = event_application(unsafe { notification.as_ref() }) {
                        visit(ApplicationEvent {
                            lifecycle,
                            application: snapshot(&application),
                        });
                    }
                }));
            });
            // SAFETY: The block's captures are Send and Sync. Foundation can
            // copy it for delivery on the main operation queue.
            let registration = unsafe {
                subscription
                    .center
                    .addObserverForName_object_queue_usingBlock(
                        Some(notification_name(lifecycle)),
                        None,
                        Some(&queue),
                        &block,
                    )
            };
            subscription.registrations.push(registration);
        }
        Some(subscription)
    })
}

fn event_application(notification: &NSNotification) -> Option<Retained<NSRunningApplication>> {
    // SAFETY: AppKit provides the process-wide immutable key.
    let key = unsafe { NSWorkspaceApplicationKey };
    notification
        .userInfo()?
        .objectForKey(key)?
        .downcast::<NSRunningApplication>()
        .ok()
}

fn notification_name(lifecycle: Lifecycle) -> &'static NSNotificationName {
    // SAFETY: AppKit provides immutable, process-wide notification names.
    unsafe {
        match lifecycle {
            Lifecycle::Launched => NSWorkspaceDidLaunchApplicationNotification,
            Lifecycle::Terminated => NSWorkspaceDidTerminateApplicationNotification,
            Lifecycle::Activated => NSWorkspaceDidActivateApplicationNotification,
            Lifecycle::Deactivated => NSWorkspaceDidDeactivateApplicationNotification,
        }
    }
}

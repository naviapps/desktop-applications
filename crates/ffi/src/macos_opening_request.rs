use std::ffi::c_void;

use desktop_applications_macos::ApplicationOpeningRequest;

use crate::{MacosObserverContextDestructor, observer_context::MacosObserverContext};

pub struct MacosOpeningRequest(ApplicationOpeningRequest);

#[repr(C)]
pub enum MacosOpeningRequestOutcome {
    Accepted,
    Rejected,
    Cancelled,
}

pub type MacosOpeningRequestCompletion =
    Option<extern "C" fn(context: *mut c_void, outcome: MacosOpeningRequestOutcome)>;

/// Creates an owned gate for one configured opening. The gate does not call AppKit.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_applications_macos_opening_request_create() -> *mut MacosOpeningRequest {
    Box::into_raw(Box::new(MacosOpeningRequest(
        ApplicationOpeningRequest::new(),
    )))
}

/// Installs the completion and returns one to commit dispatch. If an outcome
/// already won, delivers it synchronously and returns zero. A repeated begin,
/// null request, or null completion returns zero without delivery.
/// The context destructor runs once after delivery or when the gate discards
/// the completion, including on rejection or destruction.
///
/// # Safety
/// The request must be null or remain live until return. Both callbacks must be
/// safe on any thread and must not unwind. Keep the context valid until its
/// destructor runs, which may happen before this call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_opening_request_begin(
    request: *const MacosOpeningRequest,
    completion: MacosOpeningRequestCompletion,
    context: *mut c_void,
    destroy_context: MacosObserverContextDestructor,
) -> u8 {
    let context = MacosObserverContext::new(context, destroy_context);
    // SAFETY: The caller keeps any non-null request alive until return.
    let (Some(request), Some(completion)) = (unsafe { request.as_ref() }, completion) else {
        return 0;
    };
    u8::from(request.0.begin(move |result| {
        let outcome = match result {
            Ok(true) => MacosOpeningRequestOutcome::Accepted,
            Ok(false) => MacosOpeningRequestOutcome::Rejected,
            Err(_) => MacosOpeningRequestOutcome::Cancelled,
        };
        completion(context.as_ptr(), outcome);
    }))
}

/// Records the first terminal outcome. May deliver the completion on any thread.
///
/// # Safety
/// The request must be null or remain live until return. Use a declared outcome.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_opening_request_finish(
    request: *const MacosOpeningRequest,
    outcome: MacosOpeningRequestOutcome,
) {
    // SAFETY: The caller keeps any non-null request alive until return.
    let Some(request) = (unsafe { request.as_ref() }) else {
        return;
    };
    match outcome {
        MacosOpeningRequestOutcome::Accepted => request.0.complete(true),
        MacosOpeningRequestOutcome::Rejected => request.0.complete(false),
        MacosOpeningRequestOutcome::Cancelled => request.0.cancel(),
    }
}

/// Releases the gate and discards any remaining completion without delivery.
///
/// # Safety
/// Supply null or the uniquely owned handle from create after all calls using
/// it have returned. The context destructor must not call back into this gate.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_opening_request_destroy(
    request: *mut MacosOpeningRequest,
) {
    if !request.is_null() {
        // SAFETY: The caller transfers the allocation with no concurrent use.
        drop(unsafe { Box::from_raw(request) });
    }
}

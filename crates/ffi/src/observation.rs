use super::{Buffer, dispatch_input, response};
use std::ptr::null_mut;

#[cfg(windows)]
use super::{WindowsOutcome, native};
#[cfg(windows)]
use desktop_applications::{
    ApplicationEvent, ApplicationEventSelector, ApplicationIdentifier, ApplicationObservation,
    Lifecycle,
};
#[cfg(windows)]
use std::{panic::catch_unwind, sync::Mutex};

pub struct Observation {
    #[cfg(windows)]
    state: Mutex<(ApplicationObservation, native::ObservationSampler)>,
}

#[derive(Default)]
#[repr(C)]
pub struct ObservationStart {
    pub owner: *mut Observation,
    pub failure: *mut Buffer,
}

impl ObservationStart {
    fn failed(failure: Buffer) -> Self {
        Self {
            owner: null_mut(),
            failure: Box::into_raw(Box::new(failure)),
        }
    }
}

/// Starts one Windows observation by capturing its baseline. Input is `{}` or
/// `{"selection":{"lifecycles":[...],"identifier":...}}`. A result carries either
/// a live observer or an owned failure buffer. Both are null if the input pointer
/// or length is rejected, or a panic is caught. A start never emits events.
///
/// # Safety
/// Input must address `length` readable bytes for the call. Destroy each
/// returned owner or free each failure buffer once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_observation_start(
    input: *const u8,
    length: usize,
) -> ObservationStart {
    unsafe { dispatch_input(input, length, start) }
}

#[cfg(windows)]
fn start(bytes: &[u8]) -> ObservationStart {
    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields)]
    struct LifecycleSelection {
        lifecycles: Vec<Lifecycle>,
        identifier: Option<ApplicationIdentifier>,
    }

    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Request {
        selection: Option<LifecycleSelection>,
    }
    let selector = serde_json::from_slice::<Request>(bytes)
        .map_err(|error| error.to_string())
        .and_then(|request| {
            request
                .selection
                .map(|selection| {
                    ApplicationEventSelector::new(
                        &selection.lifecycles,
                        selection.identifier.as_ref(),
                    )
                    .map_err(|error| format!("{error:?}"))
                })
                .transpose()
        });
    let selector = match selector {
        Ok(selector) => selector,
        Err(error) => return ObservationStart::failed(response::<()>(Err(error))),
    };
    let mut sampler = native::ObservationSampler::default();
    let baseline = match sampler.sample() {
        Ok(baseline) => baseline,
        Err(error) => {
            return ObservationStart::failed(response(Ok(WindowsOutcome::<()>::Failure(error))));
        }
    };
    ObservationStart {
        owner: Box::into_raw(Box::new(Observation {
            state: Mutex::new((ApplicationObservation::new(baseline, selector), sampler)),
        })),
        failure: null_mut(),
    }
}

#[cfg(not(windows))]
fn start(_: &[u8]) -> ObservationStart {
    ObservationStart::failed(response::<()>(Err(
        "Native Windows operations require Windows".into(),
    )))
}

/// Samples once and returns owned ordered events or a typed failure. The
/// observer keeps the complete baseline and selector internally.
///
/// # Safety
/// Owner must be null or live throughout the call. Release the returned buffer
/// exactly once after copying any borrowed data.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_observation_poll(
    owner: *const Observation,
) -> *mut Buffer {
    #[cfg(windows)]
    if let Some(owner) = unsafe { owner.as_ref() } {
        return catch_unwind(|| {
            let mut state = owner
                .state
                .lock()
                .unwrap_or_else(|error| error.into_inner());
            let (observation, sampler) = &mut *state;
            let outcome = match sampler.sample() {
                Ok(current) => observation
                    .advance(current)
                    .map(WindowsOutcome::Result)
                    .map_err(|error| format!("{error:?}")),
                Err(error) => Ok(WindowsOutcome::<Vec<ApplicationEvent>>::Failure(error)),
            };
            Box::into_raw(Box::new(response(outcome)))
        })
        .unwrap_or(null_mut());
    }
    let _ = owner;
    null_mut()
}

/// # Safety
/// Owner is null or exclusively owned, with no live or concurrent polls.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_observation_destroy(owner: *mut Observation) {
    if !owner.is_null() {
        drop(unsafe { Box::from_raw(owner) });
    }
}

//! Owned JSON results keep foreign ownership and failure handling explicit.
use desktop_applications::{
    ApplicationEvent, ApplicationEventSelector, ApplicationIdentifier, ApplicationSnapshot,
    ApplicationState, Lifecycle,
};
#[cfg(any(windows, test))]
use desktop_applications_windows as native;
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use std::panic::{UnwindSafe, catch_unwind};
mod observation;
mod resource_cache;
pub use observation::*;
pub use resource_cache::*;

#[cfg(test)]
mod transport_tests;

pub struct Buffer(Vec<u8>);

const MAX_REQUEST_BYTES: usize = 8 * 1024 * 1024;

pub const DESKTOP_APPLICATIONS_ABI_VERSION: u32 = 4u32;

#[unsafe(no_mangle)]
pub extern "C" fn desktop_applications_abi_version() -> u32 {
    DESKTOP_APPLICATIONS_ABI_VERSION
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Target {
    expected: ApplicationSnapshot,
    actual: ApplicationSnapshot,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reconciliation {
    previous: ApplicationState,
    current: ApplicationState,
    selection: Option<LifecycleSelection>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LifecycleSelection {
    lifecycles: Vec<Lifecycle>,
    identifier: Option<ApplicationIdentifier>,
}

impl LifecycleSelection {
    fn parts(&self) -> (&[Lifecycle], Option<&ApplicationIdentifier>) {
        (&self.lifecycles, self.identifier.as_ref())
    }
}

#[derive(Serialize)]
struct Reconciled {
    state: ApplicationState,
    events: Vec<ApplicationEvent>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct EventIdentity {
    lifecycle: Lifecycle,
    identifier: Option<ApplicationIdentifier>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct EventSelection {
    lifecycles: Vec<Lifecycle>,
    identifier: Option<ApplicationIdentifier>,
    candidates: Vec<EventIdentity>,
}

fn query(operation: u32, input: &[u8]) -> Buffer {
    match operation {
        1 => process_request(input, |id: ApplicationIdentifier| {
            id.into_normalized().map_err(|e| format!("{e:?}"))
        }),
        2 => process_request(input, |target: Target| {
            Ok(desktop_applications::validate_target(&target.expected, &target.actual).err())
        }),
        3 => process_request(input, |change: Reconciliation| {
            let selection = change.selection.as_ref().map(LifecycleSelection::parts);
            let (state, events) = change
                .previous
                .reconcile_selected_owned(change.current, selection)
                .map_err(|e| format!("{e:?}"))?;
            Ok(Reconciled { state, events })
        }),
        4 => process_request(input, |input: EventSelection| {
            let selector =
                ApplicationEventSelector::new(&input.lifecycles, input.identifier.as_ref())
                    .map_err(|error| format!("{error:?}"))?;
            Ok(input
                .candidates
                .iter()
                .enumerate()
                .filter_map(|(index, item)| {
                    selector
                        .matches(item.lifecycle, item.identifier.as_ref())
                        .then_some(index)
                })
                .collect::<Vec<_>>())
        }),
        10..=15 => windows_query(operation, input),
        _ => response::<()>(Err("Unknown operation".into())),
    }
}

#[cfg(not(windows))]
fn windows_query(_: u32, _: &[u8]) -> Buffer {
    response::<()>(Err("Native Windows operations require Windows".into()))
}

#[cfg(any(windows, test))]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Empty {}

#[cfg(any(windows, test))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum WindowsOutcome<T> {
    Result(T),
    Failure(native::Error),
}

#[cfg(any(windows, test))]
fn process_windows_request<Input: DeserializeOwned, Output: Serialize>(
    input: &[u8],
    operation: impl FnOnce(Input) -> Result<Output, native::Error>,
) -> Buffer {
    process_request(input, |request| {
        Ok(match operation(request) {
            Ok(value) => WindowsOutcome::Result(value),
            Err(error) => WindowsOutcome::Failure(error),
        })
    })
}

#[cfg(windows)]
fn windows_query(operation: u32, input: &[u8]) -> Buffer {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Process {
        process_id: u32,
    }
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Launch {
        executable: String,
        arguments: Vec<String>,
    }
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Control {
        target: ApplicationSnapshot,
        force: bool,
    }
    match operation {
        10 => process_windows_request(input, |_: Empty| native::running_applications()),
        11 => process_windows_request(input, |_: Empty| native::foreground_application()),
        12 => process_windows_request(input, |process: Process| {
            native::application(process.process_id)
        }),
        13 => process_windows_request(input, |launch: Launch| {
            native::launch(&launch.executable, &launch.arguments)
        }),
        14 | 15 => process_windows_request(input, |control: Control| {
            if operation == 14 {
                native::activate(&control.target)
            } else {
                native::terminate(&control.target, control.force)
            }
        }),
        _ => response::<()>(Err("Unknown Windows operation".into())),
    }
}

fn process_request<Input: DeserializeOwned, Output: Serialize>(
    input: &[u8],
    operation: impl FnOnce(Input) -> Result<Output, String>,
) -> Buffer {
    response(
        serde_json::from_slice(input)
            .map_err(|error| error.to_string())
            .and_then(operation),
    )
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

unsafe fn dispatch_request(
    input: *const u8,
    length: usize,
    request: impl FnOnce(&[u8]) -> Buffer + UnwindSafe,
) -> *mut Buffer {
    unsafe {
        dispatch_input(input, length, |bytes| {
            Box::into_raw(Box::new(request(bytes)))
        })
    }
}

// The caller guarantees readability; the slice never outlives the callback.
unsafe fn dispatch_input<T: Default>(
    input: *const u8,
    length: usize,
    request: impl FnOnce(&[u8]) -> T + UnwindSafe,
) -> T {
    if input.is_null() || length > MAX_REQUEST_BYTES {
        return T::default();
    }
    catch_unwind(|| request(unsafe { std::slice::from_raw_parts(input, length) }))
        .unwrap_or_default()
}

/// Operations: identifier normalization (1), recorded-target validation (2),
/// lifecycle reconciliation (3), matching lifecycle event indices (4).
/// Operation 4 accepts lifecycles, an optional identifier and ordered candidates
/// with lifecycle and optional identifier. Windows operations: running apps (10),
/// foreground app (11), process query (12), executable launch (13), activation
/// (14) and termination (15). Use the observation owner for lifecycle polling.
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
    unsafe { dispatch_request(input, length, |input| query(operation, input)) }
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

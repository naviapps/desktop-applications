//! Borrowed Objective-C values and native snapshots for macOS consumers.

use std::{
    ffi::c_void,
    panic::{UnwindSafe, catch_unwind},
};

use desktop_applications::{ApplicationSnapshot, select_display_name};
use desktop_applications_macos::{
    DEFAULT_APPLICATION_SEARCH_DIRECTORIES, NSApplicationActivationPolicy, NSRunningApplication,
    NSWorkspace, current_application, current_running_application, frontmost_application,
    frontmost_application_bundle_identifier, frontmost_running_application,
    installed_application_url, installed_application_urls, native_running_applications,
    running_application, running_application_for_process_identifier, running_applications,
    running_applications_with_bundle_identifier, running_display_names_with_bundle_identifier,
    snapshot, start_time,
};
use objc2::{Message, rc::Retained};

use crate::{MAX_REQUEST_BYTES, ResourceText, bundle::text};

pub type MacosObjectVisitor = Option<extern "C" fn(context: *mut c_void, object: *const c_void)>;

pub(super) fn visit_objects<T: Message, I: IntoIterator<Item = Retained<T>>>(
    context: *mut c_void,
    visit: MacosObjectVisitor,
    query: impl FnOnce() -> Option<I> + UnwindSafe,
) {
    if let Some(visit) = visit
        && let Ok(Some(objects)) = catch_unwind(query)
    {
        for object in objects {
            visit(context, Retained::as_ptr(&object).cast());
        }
    }
}

/// Borrows the original AppKit object for the duration of the visitor.
/// # Safety
/// The visitor must not unwind. Retain the object during the callback if needed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_current_application(
    context: *mut c_void,
    visit: MacosObjectVisitor,
) {
    visit_objects(context, visit, || Some([current_running_application()]));
}

/// Borrows the AppKit candidate for a positive PID, including terminated records.
/// # Safety
/// The visitor must not unwind. Retain the object during the callback if needed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_running_application(
    process_identifier: i32,
    context: *mut c_void,
    visit: MacosObjectVisitor,
) {
    visit_objects(context, visit, || {
        Some(running_application_for_process_identifier(
            process_identifier,
        ))
    });
}

/// Borrows candidates in the supplied workspace's order.
/// # Safety
/// Call on the main thread with a null or live NSWorkspace pointer. The visitor
/// must not unwind. Retain each borrowed object during its callback if needed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_running_applications(
    workspace: *const c_void,
    context: *mut c_void,
    visit: MacosObjectVisitor,
) {
    visit_objects(context, visit, || {
        let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
        Some(native_running_applications(workspace))
    });
}

/// Borrows the frontmost AppKit candidate without reading its snapshot fields.
/// # Safety
/// Call on the main thread with a null or live NSWorkspace pointer. The visitor
/// must not unwind. Retain the object during the callback if needed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_frontmost_application(
    workspace: *const c_void,
    context: *mut c_void,
    visit: MacosObjectVisitor,
) {
    visit_objects(context, visit, || {
        let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
        Some(frontmost_running_application(workspace))
    });
}

/// Borrows the preferred NSURL registered in the supplied workspace.
/// # Safety
/// Call on the main thread with a null or live NSWorkspace pointer. Nonempty
/// identifier bytes must remain readable until return. The visitor must not
/// unwind. Retain the URL during the callback if needed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_installed_application_url(
    workspace: *const c_void,
    identifier: ResourceText,
    context: *mut c_void,
    visit: MacosObjectVisitor,
) {
    if identifier.length <= MAX_REQUEST_BYTES {
        visit_objects(context, visit, || {
            let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
            let identifier = unsafe { identifier.as_str().ok()? };
            Some(installed_application_url(workspace, identifier))
        });
    }
}

/// Borrows NSURL registrations in the supplied workspace's order.
/// # Safety
/// Call on the main thread with a null or live NSWorkspace pointer. Nonempty
/// identifier bytes must remain readable until return. The visitor must not
/// unwind. Retain each URL during its callback if needed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_installed_application_urls(
    workspace: *const c_void,
    identifier: ResourceText,
    context: *mut c_void,
    visit: MacosObjectVisitor,
) {
    if identifier.length <= MAX_REQUEST_BYTES {
        visit_objects(context, visit, || {
            let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
            let identifier = unsafe { identifier.as_str().ok()? };
            Some(installed_application_urls(workspace, identifier))
        });
    }
}

/// Borrowed snapshot fields. A null data pointer marks an absent string.
#[repr(C)]
pub struct MacosSnapshotView {
    pub process_id: u32,
    pub start_time: u64,
    pub terminated: u8,
    pub bundle_identifier: ResourceText,
    pub display_name: ResourceText,
}

pub type MacosSnapshotVisitor =
    Option<extern "C" fn(context: *mut c_void, snapshot: *const MacosSnapshotView)>;

fn visit_snapshot(
    value: &ApplicationSnapshot,
    context: *mut c_void,
    visit: extern "C" fn(*mut c_void, *const MacosSnapshotView),
) {
    visit(context, &snapshot_view(value));
}

pub(crate) fn snapshot_view(value: &ApplicationSnapshot) -> MacosSnapshotView {
    MacosSnapshotView {
        process_id: value.identity.process_id,
        start_time: value.identity.start_time,
        terminated: u8::from(value.terminated),
        bundle_identifier: text(value.identifier.as_ref().map(|id| id.value.as_str())),
        display_name: text(value.display_name.as_deref()),
    }
}

/// Visits live snapshots for the current app (0), PID argument (1), workspace
/// list (2), bundle identifier (3), frontmost app (4), or workspace list with
/// an exact activation policy (5). For query 2, -1 selects an unfiltered list.
/// Query 5 treats every argument, including -1, as an activation policy.
/// Input fields other than those selected by the query are ignored.
/// # Safety
/// Workspace queries take a null or live NSWorkspace pointer on the main
/// thread. Nonempty bundle identifier bytes must stay readable until return.
/// The visitor must not unwind. Copy any borrowed values before it returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_visit_snapshots(
    workspace: *const c_void,
    query: u32,
    argument: isize,
    identifier: ResourceText,
    context: *mut c_void,
    visit: MacosSnapshotVisitor,
) {
    let Some(visit) = visit else { return };
    let lookup = || -> Option<Vec<ApplicationSnapshot>> {
        match query {
            0 => Some(current_application().into_iter().collect()),
            1 => {
                let pid = i32::try_from(argument).ok()?;
                Some(running_application(pid).into_iter().collect())
            }
            2 | 5 => {
                let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
                let policy = (query == 5 || argument != -1)
                    .then_some(NSApplicationActivationPolicy(argument));
                Some(running_applications(workspace, policy))
            }
            3 if identifier.length <= MAX_REQUEST_BYTES => {
                let identifier = unsafe { identifier.as_str().ok()? };
                Some(running_applications_with_bundle_identifier(identifier))
            }
            4 => {
                let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
                Some(frontmost_application(workspace).into_iter().collect())
            }
            _ => None,
        }
    };
    if let Ok(Some(values)) = catch_unwind(lookup) {
        for value in values {
            visit_snapshot(&value, context, visit);
        }
    }
}

pub type MacosTextVisitor = Option<extern "C" fn(context: *mut c_void, value: ResourceText)>;

/// Visits the default application search directories in lookup order.
/// # Safety
/// The visitor must not unwind. Copy each borrowed string before it returns.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_applications_macos_visit_default_search_directories(
    context: *mut c_void,
    visit: MacosTextVisitor,
) {
    if let Some(visit) = visit {
        for &directory in DEFAULT_APPLICATION_SEARCH_DIRECTORIES {
            visit(context, text(Some(directory)));
        }
    }
}

/// Visits the live frontmost bundle identifier (0), every running display name
/// for the supplied bundle identifier (1), or the first usable running display
/// name in native order (2). Query 1 visits missing names as null views. Query 2
/// skips missing and blank names and names larger than 8 MiB in UTF-8. Queries 0
/// and 2 produce no callback when no matching value is available.
/// # Safety
/// The frontmost query takes a null or live NSWorkspace pointer on the main
/// thread. Nonempty bundle identifier bytes must stay readable until return.
/// The visitor must not unwind. Copy each borrowed string before it returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_visit_names(
    workspace: *const c_void,
    query: u32,
    identifier: ResourceText,
    context: *mut c_void,
    visit: MacosTextVisitor,
) {
    let Some(visit) = visit else { return };
    match query {
        0 => {
            let lookup = || {
                let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
                frontmost_application_bundle_identifier(workspace)
            };
            if let Ok(Some(value)) = catch_unwind(lookup) {
                visit(context, text(Some(&value)));
            }
        }
        1 | 2 if identifier.length <= MAX_REQUEST_BYTES => {
            let lookup = || {
                let identifier = unsafe { identifier.as_str().ok()? };
                Some(running_display_names_with_bundle_identifier(identifier))
            };
            if let Ok(Some(values)) = catch_unwind(lookup) {
                if query == 2 {
                    if let Some(value) = selected_running_display_name(values) {
                        visit(context, text(Some(&value)));
                    }
                } else {
                    for value in values {
                        visit(context, text(value.as_deref()));
                    }
                }
            }
        }
        _ => {}
    }
}

fn selected_running_display_name(values: Vec<Option<String>>) -> Option<String> {
    select_display_name(
        values
            .into_iter()
            .map(|value| value.filter(|name| name.len() <= MAX_REQUEST_BYTES)),
    )
}

#[cfg(test)]
#[test]
fn running_name_selection_preserves_order_spelling_and_byte_limit() {
    let oversized = "é".repeat(MAX_REQUEST_BYTES / 2 + 1);
    let recorded = " Cafe\u{301}\0 \n";
    assert_eq!(
        selected_running_display_name(vec![
            None,
            Some("\u{200b}\t".into()),
            Some(oversized),
            Some(recorded.into()),
            Some("Another running copy".into()),
        ])
        .as_deref(),
        Some(recorded)
    );
    let limit = "é".repeat(MAX_REQUEST_BYTES / 2);
    assert_eq!(
        selected_running_display_name(vec![Some(limit)]).map(|name| name.len()),
        Some(MAX_REQUEST_BYTES)
    );
    assert_eq!(
        selected_running_display_name(vec![None, Some("".into())]),
        None
    );
}

/// Reads a native snapshot, including a terminated record for lifecycle events.
/// # Safety
/// Pass a null or live NSRunningApplication pointer. The visitor must not unwind.
/// Copy the view and its strings if retaining them beyond the callback.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_application_snapshot(
    application: *const c_void,
    context: *mut c_void,
    visit: MacosSnapshotVisitor,
) {
    let query = || {
        let application = unsafe { application.cast::<NSRunningApplication>().as_ref()? };
        Some(snapshot(application))
    };
    if let Some(visit) = visit
        && let Ok(Some(value)) = catch_unwind(query)
    {
        visit_snapshot(&value, context, visit);
    }
}

/// Reads the opaque snapshot start token without loading other metadata.
/// # Safety
/// Pass a null or live NSRunningApplication pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_application_start_time(
    application: *const c_void,
) -> u64 {
    catch_unwind(|| {
        let application = unsafe { application.cast::<NSRunningApplication>().as_ref() };
        application.map_or(0, start_time)
    })
    .unwrap_or(0)
}

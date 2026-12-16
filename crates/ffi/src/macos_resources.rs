use std::{
    ffi::c_void,
    panic::{AssertUnwindSafe, catch_unwind},
    ptr::null_mut,
};

use desktop_applications_macos::{ApplicationResources, NSWorkspace};
use objc2::{MainThreadMarker, rc::Retained};

use crate::{MAX_REQUEST_BYTES, MacosObjectVisitor, MacosTextVisitor, ResourceText, bundle::text};

pub struct MacosResources(ApplicationResources);

/// Owns resource observation and cached values for the supplied workspace.
/// Returns null on failure.
/// # Safety
/// Call on the main thread with a null or live NSWorkspace pointer. A null
/// workspace returns null. The resource owner retains the workspace on success.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_resources_create(
    workspace: *const c_void,
) -> *mut MacosResources {
    let create = || {
        let main_thread = MainThreadMarker::new()?;
        // SAFETY: The caller supplies a null or live NSWorkspace pointer.
        let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
        let resources = ApplicationResources::new(main_thread, workspace);
        Some(Box::into_raw(Box::new(MacosResources(resources))))
    };
    catch_unwind(create).ok().flatten().unwrap_or(null_mut())
}

/// Visits the current display name, if one is available.
/// # Safety
/// Call on the main thread with a null or live resource owner. Nonempty
/// identifier bytes must remain readable until return. The visitor must not
/// unwind. Copy the borrowed text before the callback returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_resources_display_name(
    owner: *const MacosResources,
    identifier: ResourceText,
    context: *mut c_void,
    visit: MacosTextVisitor,
) {
    let Some(visit) = visit else { return };
    if MainThreadMarker::new().is_none() {
        return;
    }
    let lookup = || {
        // SAFETY: The caller supplies a null or live resource owner and a readable view.
        let owner = unsafe { owner.as_ref()? };
        let identifier = unsafe { copy_identifier(&identifier)? };
        owner.0.display_name(&identifier)
    };
    if let Ok(Some(name)) = catch_unwind(AssertUnwindSafe(lookup)) {
        visit(context, text(Some(&name)));
    }
}

/// Visits the current installed icon, if one is available.
/// # Safety
/// Call on the main thread with a null or live resource owner. Nonempty
/// identifier bytes must remain readable until return. The visitor must not
/// unwind. Retain the borrowed NSImage during the callback to keep it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_resources_icon(
    owner: *const MacosResources,
    identifier: ResourceText,
    context: *mut c_void,
    visit: MacosObjectVisitor,
) {
    let Some(visit) = visit else { return };
    if MainThreadMarker::new().is_none() {
        return;
    }
    let lookup = || {
        // SAFETY: The caller supplies a null or live resource owner and a readable view.
        let owner = unsafe { owner.as_ref()? };
        let identifier = unsafe { copy_identifier(&identifier)? };
        owner.0.icon(&identifier)
    };
    if let Ok(Some(icon)) = catch_unwind(AssertUnwindSafe(lookup)) {
        visit(context, Retained::as_ptr(&icon).cast());
    }
}

/// Invalidates every cached variant for an identifier. A null identifier clears
/// all resources, and an invalid identifier has no effect.
/// # Safety
/// Call on the main thread with a null or live resource owner. An explicit
/// identifier view and its nonempty bytes must remain readable until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_resources_invalidate(
    owner: *const MacosResources,
    identifier: *const ResourceText,
) {
    if MainThreadMarker::new().is_none() {
        return;
    }
    let invalidate = || {
        // SAFETY: The caller supplies a null or live resource owner and readable view.
        let owner = unsafe { owner.as_ref()? };
        let identifier = match unsafe { identifier.as_ref() } {
            Some(view) => Some(unsafe { copy_identifier(view)? }),
            None => None,
        };
        owner.0.invalidate(identifier.as_deref());
        Some(())
    };
    let _ = catch_unwind(AssertUnwindSafe(invalidate));
}

/// Removes the observers, releases cached values and consumes the resource owner.
/// A null handle has no effect.
/// # Safety
/// Call on the main thread. A nonnull handle must be exclusively owned, with
/// no calls in flight, and must never be used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_resources_destroy(owner: *mut MacosResources) {
    if MainThreadMarker::new().is_some() && !owner.is_null() {
        // SAFETY: The caller supplies the exclusively owned handle from create.
        let _ = catch_unwind(AssertUnwindSafe(|| drop(unsafe { Box::from_raw(owner) })));
    }
}

/// # Safety
/// Nonempty bytes must remain readable while copying the view.
unsafe fn copy_identifier(view: &ResourceText) -> Option<String> {
    if view.length > MAX_REQUEST_BYTES {
        return None;
    }
    // SAFETY: The caller provides the bounded bytes required by the view.
    unsafe { view.as_str().ok().map(str::to_owned) }
}

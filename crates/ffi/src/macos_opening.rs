use std::{ffi::c_void, mem::size_of, panic::catch_unwind, slice};

use desktop_applications::{RegistrationFailure, plan_application_launch};
use desktop_applications_macos::{
    ApplicationOpeningError, ApplicationOpeningSource, ApplicationOpeningTarget, NSURL,
    NSWorkspace, NSWorkspaceOpenConfiguration, installed_application_url_by_name,
    request_application_opening, resolve_application_opening,
};
use objc2::MainThreadMarker;

use crate::{
    MAX_REQUEST_BYTES, MacosObjectVisitor, MacosObserverContextDestructor, ResourceText,
    macos::visit_objects, observer_context::MacosObserverContext,
};

#[repr(C)]
#[derive(Clone, Copy)]
pub enum MacosOpeningStatus {
    Resolved,
    Cancelled,
    InvalidInput,
    Unresolved,
    InvalidPath,
    PathNotFound,
    InvalidApplicationBundleUrl,
    InvalidBundleIdentifier,
    InstalledApplicationNotFound,
    ApplicationBundleNotFound,
    RequestRejected,
}

impl From<RegistrationFailure> for MacosOpeningStatus {
    fn from(failure: RegistrationFailure) -> Self {
        match failure {
            RegistrationFailure::InvalidApplicationBundleUrl => Self::InvalidApplicationBundleUrl,
            RegistrationFailure::InvalidBundleIdentifier => Self::InvalidBundleIdentifier,
            RegistrationFailure::InstalledApplicationNotFound => Self::InstalledApplicationNotFound,
            RegistrationFailure::ApplicationBundleNotFound => Self::ApplicationBundleNotFound,
            RegistrationFailure::RequestRejected => Self::RequestRejected,
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub enum MacosOpeningSource {
    Bundle,
    Registered,
    ExplicitPath,
    Named,
}

impl From<ApplicationOpeningSource> for MacosOpeningSource {
    fn from(source: ApplicationOpeningSource) -> Self {
        match source {
            ApplicationOpeningSource::Bundle => Self::Bundle,
            ApplicationOpeningSource::Registered => Self::Registered,
            ApplicationOpeningSource::ExplicitPath => Self::ExplicitPath,
            ApplicationOpeningSource::Named => Self::Named,
        }
    }
}

#[repr(C)]
pub struct MacosOpeningResolution {
    pub status: MacosOpeningStatus,
    pub source: MacosOpeningSource,
}

impl From<ApplicationOpeningError> for MacosOpeningResolution {
    fn from(error: ApplicationOpeningError) -> Self {
        use MacosOpeningSource as Source;
        use MacosOpeningStatus as Status;
        let (status, source) = match error {
            ApplicationOpeningError::Cancelled => (Status::Cancelled, Source::Bundle),
            ApplicationOpeningError::Unresolved => (Status::Unresolved, Source::Bundle),
            ApplicationOpeningError::InvalidPath => (Status::InvalidPath, Source::ExplicitPath),
            ApplicationOpeningError::PathNotFound => (Status::PathNotFound, Source::ExplicitPath),
            ApplicationOpeningError::Bundle(failure) => (failure.into(), Source::Bundle),
            ApplicationOpeningError::Registered(failure) => (failure.into(), Source::Registered),
            ApplicationOpeningError::ExplicitPath(failure) => {
                (failure.into(), Source::ExplicitPath)
            }
            ApplicationOpeningError::Named(failure) => (failure.into(), Source::Named),
        };
        Self { status, source }
    }
}

#[repr(C)]
pub struct MacosOpeningTargetView {
    /// Bundle URL (0), registered identifier (1), or launch target (2).
    pub kind: u32,
    /// NSURL for a bundle URL request. Ignored by other kinds.
    pub url: *const c_void,
    /// NSWorkspaceOpenConfiguration for bundle URL and registered requests.
    pub configuration: *const c_void,
    /// An optional expected identifier for a bundle URL, or required text for other kinds.
    pub value: *const ResourceText,
    /// Ordered UTF-8 search directories for the launch target kind.
    pub search_directories: *const ResourceText,
    pub search_directory_count: usize,
}

pub type MacosOpeningCancellation = Option<extern "C" fn(context: *mut c_void) -> u8>;
pub type MacosOpeningVisitor =
    Option<extern "C" fn(context: *mut c_void, url: *const c_void, configuration: *const c_void)>;
pub type MacosOpeningCompletion = Option<extern "C" fn(context: *mut c_void, accepted: u8)>;

/// Borrows the first named application directory in search order on the main thread.
/// This lookup does not validate bundle metadata or dispatch a request.
///
/// # Safety
/// The name and search directory views must have readable UTF-8 bytes until return.
/// The visitor must not unwind. Retain the URL during its visit to use it later.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_installed_application_url_by_name(
    name: ResourceText,
    search_directories: *const ResourceText,
    search_directory_count: usize,
    context: *mut c_void,
    visit: MacosObjectVisitor,
) {
    visit_objects(context, visit, || {
        MainThreadMarker::new()?;
        // SAFETY: The caller guarantees that the input views are readable.
        let name = unsafe { copy_text(&name)? };
        let directories = unsafe {
            copy_directories(
                search_directories,
                search_directory_count,
                MAX_REQUEST_BYTES - name.len(),
            )?
        };
        let directory_views = directories.iter().map(String::as_str).collect::<Vec<_>>();
        installed_application_url_by_name(&name, &directory_views).map(|url| [url])
    });
}

/// Resolves and validates an opening target on the main thread. The optional
/// cancellation probe and the resolved URL and configuration visitor run
/// synchronously on the caller's thread. No application is opened here.
///
/// # Safety
/// Supply live Objective-C objects of the designated types and readable UTF-8
/// views for the duration of the call. The callbacks must not unwind. Retain the
/// resolved objects during the visit to use them after it returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_resolve_opening(
    workspace: *const c_void,
    target: MacosOpeningTargetView,
    context: *mut c_void,
    is_cancelled: MacosOpeningCancellation,
    visit: MacosOpeningVisitor,
) -> MacosOpeningResolution {
    let resolve = || {
        let main_thread = MainThreadMarker::new()?;
        let visit = visit?;
        // SAFETY: The caller guarantees the Objective-C objects and text views.
        let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
        let value = match unsafe { target.value.as_ref() } {
            Some(value) => Some(unsafe { copy_text(value)? }),
            None => None,
        };
        let configuration = || unsafe {
            target
                .configuration
                .cast::<NSWorkspaceOpenConfiguration>()
                .as_ref()
        };
        let directories;
        let directory_views;
        let target = match target.kind {
            0 => ApplicationOpeningTarget::Bundle {
                url: unsafe { target.url.cast::<NSURL>().as_ref()? },
                expected_identifier: value.as_deref(),
                configuration: configuration()?,
            },
            1 => ApplicationOpeningTarget::Registered {
                identifier: value.as_deref()?,
                configuration: configuration()?,
            },
            2 => {
                let value = value.as_deref()?;
                directories = if plan_application_launch(value).bundle_file_name.is_some() {
                    unsafe {
                        copy_directories(
                            target.search_directories,
                            target.search_directory_count,
                            MAX_REQUEST_BYTES - value.len(),
                        )?
                    }
                } else {
                    Vec::new()
                };
                directory_views = directories.iter().map(String::as_str).collect::<Vec<_>>();
                ApplicationOpeningTarget::Launch {
                    target: value,
                    search_directories: &directory_views,
                }
            }
            _ => return None,
        };
        let result = resolve_application_opening(main_thread, workspace, target, || {
            is_cancelled.is_some_and(|probe| probe(context) != 0)
        });
        Some(match result {
            Ok(opening) => {
                visit(
                    context,
                    std::ptr::from_ref(opening.url()).cast(),
                    std::ptr::from_ref(opening.configuration()).cast(),
                );
                MacosOpeningResolution {
                    status: MacosOpeningStatus::Resolved,
                    source: opening.source().into(),
                }
            }
            Err(error) => error.into(),
        })
    };
    catch_unwind(resolve)
        .ok()
        .flatten()
        .unwrap_or(MacosOpeningResolution {
            status: MacosOpeningStatus::InvalidInput,
            source: MacosOpeningSource::Bundle,
        })
}

unsafe fn copy_text(view: &ResourceText) -> Option<String> {
    if view.length > MAX_REQUEST_BYTES {
        return None;
    }
    // SAFETY: The caller guarantees the readable text view.
    unsafe { view.as_str() }.ok().map(str::to_owned)
}

unsafe fn copy_directories(
    directories: *const ResourceText,
    count: usize,
    mut remaining: usize,
) -> Option<Vec<String>> {
    let count = count.min(remaining / size_of::<ResourceText>());
    if count == 0 {
        return Some(Vec::new());
    }
    if directories.is_null() {
        return None;
    }
    // SAFETY: The caller guarantees that count readable views start at the pointer.
    let views = unsafe { slice::from_raw_parts(directories, count) };
    let mut directories = Vec::new();
    for view in views {
        if view.length > MAX_REQUEST_BYTES {
            continue;
        }
        let Some(budget) = remaining.checked_sub(view.length + size_of::<ResourceText>()) else {
            break;
        };
        // SAFETY: The caller guarantees that the view's text is readable.
        if let Ok(directory) = unsafe { view.as_str() }
            && !directory.as_bytes().contains(&0)
        {
            directories.push(directory.to_owned());
            remaining = budget;
        }
    }
    Some(directories)
}

/// Dispatches the resolved URL and configuration through AppKit on the main
/// thread. Returns one after dispatch or zero when the request could not start.
/// The context destructor is called once, including on failure. AppKit may
/// complete on any thread. The caller owns cancellation of its wait.
///
/// # Safety
/// Supply live NSWorkspace, NSURL, and NSWorkspaceOpenConfiguration pointers.
/// The completion context must remain valid until its destructor runs. Both
/// callbacks must be safe on any thread and must not unwind.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_macos_request_opening(
    workspace: *const c_void,
    url: *const c_void,
    configuration: *const c_void,
    completion: MacosOpeningCompletion,
    context: *mut c_void,
    destroy_context: MacosObserverContextDestructor,
) -> u8 {
    let context = MacosObserverContext::new(context, destroy_context);
    let dispatch = || {
        let main_thread = MainThreadMarker::new()?;
        let completion = completion?;
        // SAFETY: The caller guarantees the Objective-C object pointers.
        let workspace = unsafe { workspace.cast::<NSWorkspace>().as_ref()? };
        let url = unsafe { url.cast::<NSURL>().as_ref()? };
        let configuration = unsafe {
            configuration
                .cast::<NSWorkspaceOpenConfiguration>()
                .as_ref()?
        };
        request_application_opening(
            main_thread,
            workspace,
            url,
            configuration,
            move |accepted| {
                completion(context.as_ptr(), u8::from(accepted));
            },
        );
        Some(())
    };
    u8::from(catch_unwind(dispatch).ok().flatten().is_some())
}

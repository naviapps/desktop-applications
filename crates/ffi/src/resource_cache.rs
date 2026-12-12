use desktop_applications::ApplicationResourceCache;
use std::{
    panic::catch_unwind,
    sync::{Mutex, MutexGuard},
};

pub struct ResourceCache(Mutex<ApplicationResourceCache>);

impl ResourceCache {
    fn lock(&self) -> MutexGuard<'_, ApplicationResourceCache> {
        self.0.lock().unwrap_or_else(|error| error.into_inner())
    }
}

/// Creates an independent cache; no native values or callbacks enter Rust.
///
/// The cache owns bounded resource identities and load generations.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_applications_resource_cache_create() -> *mut ResourceCache {
    Box::into_raw(Box::new(ResourceCache(Mutex::new(
        ApplicationResourceCache::default(),
    ))))
}

/// Resolves resources, validates or admits load generations, or invalidates by
/// optional identifier (`resolve`, `validateLoad`, `admitLoad`, `invalidate`).
/// A response reports only `generation`, `evictedGenerations` and `loadIsCurrent`.
/// Detach evicted values before releasing them, since destructors may reenter the
/// cache. Retain loads once `admitLoad` confirms their generation. Missing values
/// are never admitted, and ready hits reuse their generation.
///
/// # Safety
/// Owner stays live; input addresses length immutable readable bytes for this call.
/// The owned result uses the ordinary buffer view/free API. Null/oversized input
/// is rejected before mutation. No caller callback runs under the native lock.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_resource_cache_query(
    owner: *const ResourceCache,
    input: *const u8,
    length: usize,
) -> *mut super::Buffer {
    if owner.is_null() {
        return std::ptr::null_mut();
    }
    unsafe {
        super::dispatch_request(input, length, |input| {
            super::process_request(input, |action| {
                (*owner)
                    .lock()
                    .apply(action)
                    .map_err(|error| format!("{error:?}"))
            })
        })
    }
}

/// Checks a load generation without allocating a result buffer. Pass `0` before
/// loading and `1` to admit a loaded value. Returns `1` for current, `0` for
/// stale, or `-1` for invalid arguments or a caught panic.
///
/// # Safety
/// Owner must be null or a live cache for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_resource_cache_check_load(
    owner: *const ResourceCache,
    generation: u64,
    admit: u8,
) -> i32 {
    let Some(owner) = (unsafe { owner.as_ref() }) else {
        return -1;
    };
    if admit > 1 {
        return -1;
    }
    catch_unwind(|| i32::from(owner.lock().check_load(generation, admit == 1))).unwrap_or(-1)
}

/// # Safety
/// Owner is null or exclusively owned, with no live/concurrent calls.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_resource_cache_destroy(owner: *mut ResourceCache) {
    if !owner.is_null() {
        drop(unsafe { Box::from_raw(owner) });
    }
}

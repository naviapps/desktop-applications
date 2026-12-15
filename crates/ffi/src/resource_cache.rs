use desktop_applications::{
    ApplicationResourceCache, ApplicationResourceIdentity, ApplicationResourceResolution,
    IdentifierKind, RESOURCE_CACHE_CAPACITY, ResourceCacheError,
};
use std::{
    panic::catch_unwind,
    sync::{Mutex, MutexGuard},
};

pub const DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT: i32 = -1;
pub const DESKTOP_APPLICATIONS_CACHE_INVALID_IDENTIFIER: i32 = -2;
pub const DESKTOP_APPLICATIONS_CACHE_INVALID_RESOURCE: i32 = -3;
pub const DESKTOP_APPLICATIONS_CACHE_GENERATION_EXHAUSTED: i32 = -4;

pub struct ResourceCache(Mutex<ApplicationResourceCache>);

impl ResourceCache {
    fn lock(&self) -> MutexGuard<'_, ApplicationResourceCache> {
        self.0.lock().unwrap_or_else(|error| error.into_inner())
    }
}

#[repr(C)]
pub struct ResourceText {
    pub data: *const u8,
    pub length: usize,
}

impl ResourceText {
    /// # Safety
    /// Nonempty data addresses length immutable bytes for the borrow.
    pub(super) unsafe fn as_str(&self) -> Result<&str, i32> {
        if self.length == 0 {
            return Ok("");
        }
        if self.data.is_null() {
            return Err(DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT);
        }
        std::str::from_utf8(unsafe { std::slice::from_raw_parts(self.data, self.length) })
            .map_err(|_| DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT)
    }
}

#[repr(C)]
pub struct ResourceIdentifier {
    /// Bundle (0), executable (1), or app user model (2).
    pub kind: u32,
    pub value: ResourceText,
}

impl ResourceIdentifier {
    /// # Safety
    /// The referenced value bytes remain immutable for the borrow.
    pub(super) unsafe fn parts(&self) -> Result<(IdentifierKind, &str), i32> {
        let kind = match self.kind {
            0 => IdentifierKind::Bundle,
            1 => IdentifierKind::Executable,
            2 => IdentifierKind::AppUserModel,
            _ => return Err(DESKTOP_APPLICATIONS_CACHE_INVALID_IDENTIFIER),
        };
        Ok((kind, unsafe { self.value.as_str()? }))
    }
}

#[repr(C)]
pub struct ResourceIdentity {
    pub identifier: ResourceIdentifier,
    pub location: ResourceText,
    pub revision: ResourceText,
    pub variant: ResourceText,
}

#[repr(C)]
pub struct ResourceResolution {
    /// Zero when an error occurred.
    pub generation: u64,
    /// Zero when there was no eviction.
    pub evicted_generation: u64,
    /// Zero on success, or a negative DESKTOP_APPLICATIONS_CACHE error code.
    pub status: i32,
}

fn error_code(error: ResourceCacheError) -> i32 {
    match error {
        ResourceCacheError::InvalidIdentifier => DESKTOP_APPLICATIONS_CACHE_INVALID_IDENTIFIER,
        ResourceCacheError::InvalidResource => DESKTOP_APPLICATIONS_CACHE_INVALID_RESOURCE,
        ResourceCacheError::GenerationExhausted => DESKTOP_APPLICATIONS_CACHE_GENERATION_EXHAUSTED,
    }
}

/// Creates an independent cache; no native values or callbacks enter Rust.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_applications_resource_cache_create() -> *mut ResourceCache {
    Box::into_raw(Box::new(ResourceCache(Mutex::new(
        ApplicationResourceCache::default(),
    ))))
}

/// Resolves a resource from UTF-8 views with a combined limit of 8 MiB.
/// Retire the removed generation before releasing its value. A ready hit keeps
/// its generation. Only the cache's stored key outlives this call.
///
/// # Safety
/// The owner must be null or live. Identity must be null or readable and
/// immutable, including all its nonempty views, for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_resource_cache_resolve(
    owner: *const ResourceCache,
    resource: *const ResourceIdentity,
) -> ResourceResolution {
    let resolve = || {
        let owner = unsafe { owner.as_ref() }.ok_or(DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT)?;
        let resource =
            unsafe { resource.as_ref() }.ok_or(DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT)?;
        let length = resource
            .identifier
            .value
            .length
            .saturating_add(resource.location.length)
            .saturating_add(resource.revision.length)
            .saturating_add(resource.variant.length);
        if length > super::MAX_REQUEST_BYTES {
            return Err(DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT);
        }
        let resource = ApplicationResourceIdentity {
            identifier: unsafe { resource.identifier.parts()? },
            location: unsafe { resource.location.as_str()? },
            revision: unsafe { resource.revision.as_str()? },
            variant: unsafe { resource.variant.as_str()? },
        };
        owner.lock().resolve(resource).map_err(error_code)
    };
    match catch_unwind(resolve).unwrap_or(Err(DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT)) {
        Ok(ApplicationResourceResolution {
            generation,
            evicted_generation,
        }) => ResourceResolution {
            generation,
            evicted_generation: evicted_generation.unwrap_or(0),
            status: 0,
        },
        Err(status) => ResourceResolution {
            generation: 0,
            evicted_generation: 0,
            status,
        },
    }
}

/// Required capacity of the output buffer passed to cache invalidation.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_applications_resource_cache_capacity() -> usize {
    RESOURCE_CACHE_CAPACITY
}

/// Invalidates all matching resources, or the entire cache when identifier is
/// null. Returns the number of retired generations written in recency order,
/// or a negative cache error code. A short output buffer leaves the cache intact.
///
/// # Safety
/// Owner must be null or live. Identifier can be null, or must be readable and
/// immutable with its nonempty UTF-8 view for the call. Output must be null or
/// point to capacity writable, aligned elements with no overlap with inputs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_resource_cache_invalidate(
    owner: *const ResourceCache,
    identifier: *const ResourceIdentifier,
    evicted: *mut u64,
    capacity: usize,
) -> i32 {
    if evicted.is_null() || capacity < RESOURCE_CACHE_CAPACITY {
        return DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT;
    }
    let invalidate = || {
        let owner = unsafe { owner.as_ref() }.ok_or(DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT)?;
        let identifier = unsafe { identifier.as_ref() }
            .map(|identifier| {
                if identifier.value.length > super::MAX_REQUEST_BYTES {
                    return Err(DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT);
                }
                unsafe { identifier.parts() }
            })
            .transpose()?;
        let generations = owner.lock().invalidate(identifier).map_err(error_code)?;
        unsafe { std::ptr::copy_nonoverlapping(generations.as_ptr(), evicted, generations.len()) };
        Ok(generations.len() as i32)
    };
    catch_unwind(invalidate)
        .unwrap_or(Err(DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT))
        .unwrap_or_else(|error| error)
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

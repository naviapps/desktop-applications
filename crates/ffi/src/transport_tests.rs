use super::*;
use std::{
    ffi::c_void,
    ptr::{null, null_mut},
};

extern "C" fn capture_plan(context: *mut c_void, kind: BundleLaunchKind, name: ResourceText) {
    // The Swift adapter makes the same immediate copy while the visitor borrows the result.
    let plan = unsafe { &mut *context.cast::<Option<(u32, Option<String>)>>() };
    let name = (!name.data.is_null()).then(|| unsafe { name.as_str() }.unwrap().to_owned());
    assert!(plan.replace((kind as u32, name)).is_none());
}

#[test]
fn typed_bundle_launch_plan_preserves_lookup_and_path_decisions() {
    let plan = |target: ResourceText| {
        let mut plan = None::<(u32, Option<String>)>;
        unsafe {
            desktop_applications_bundle_launch_plan(
                target,
                (&mut plan as *mut Option<_>).cast(),
                Some(capture_plan),
            )
        };
        plan
    };
    for (target, kind, name) in [
        (
            "com.example.Editor",
            BundleLaunchKind::RegisteredFirst,
            Some("com.example.Editor.app"),
        ),
        ("Editor", BundleLaunchKind::NamedFirst, Some("Editor.app")),
        ("~/Editor.app", BundleLaunchKind::ExplicitPath, None),
        ("~/Editor.app\0", BundleLaunchKind::InvalidPath, None),
        ("", BundleLaunchKind::NamedFirst, None),
    ] {
        assert_eq!(
            plan(text(target.as_bytes())),
            Some((kind as u32, name.map(str::to_owned)))
        );
    }
    assert_eq!(plan(text(&[0xff])), None);
    assert_eq!(
        plan(ResourceText {
            data: null(),
            length: 1
        }),
        None
    );
    let oversized = vec![b'x'; MAX_REQUEST_BYTES + 1];
    assert_eq!(plan(text(&oversized)), None);
}

#[test]
fn typed_bundle_requests_keep_fallback_and_name_rules_in_rust() {
    for (error, expected) in [
        ("invalidApplicationBundleURL", (1, 0)),
        ("applicationBundleNotFound", (1, 0)),
        ("invalidBundleIdentifier", (0, 1)),
        ("installedApplicationNotFound", (0, 1)),
        ("requestRejected", (0, 0)),
        ("unknown", (0, 0)),
    ] {
        let result =
            unsafe { desktop_applications_bundle_registration_fallback(text(error.as_bytes())) };
        assert_eq!(
            (result.try_another_registration, result.try_installed_name),
            expected
        );
    }

    for (candidate, expected) in [("", 0), ("\u{200b}\t", 0), (" Editor ", 1)] {
        assert_eq!(
            unsafe { desktop_applications_bundle_name_is_usable(text(candidate.as_bytes())) },
            expected
        );
    }
    assert_eq!(
        unsafe { desktop_applications_bundle_name_is_usable(text(&[0xff])) },
        0
    );
}

fn text(bytes: &[u8]) -> ResourceText {
    ResourceText {
        data: bytes.as_ptr(),
        length: bytes.len(),
    }
}

fn resource() -> ResourceIdentity {
    ResourceIdentity {
        identifier: ResourceIdentifier {
            kind: 0,
            value: text(b"com.example.app"),
        },
        location: text(b"/app"),
        revision: text(b"1"),
        variant: text(b"icon"),
    }
}

#[test]
fn owned_cache_keeps_state_across_typed_transitions() {
    let cache = desktop_applications_resource_cache_create();
    let resolve =
        |resource| unsafe { desktop_applications_resource_cache_resolve(cache, resource) };
    let resource = resource();
    let first = resolve(&resource);
    assert_eq!((first.status, first.evicted_generation), (0, 0));
    let second = resolve(&resource);
    assert_eq!(
        (second.status, second.evicted_generation),
        (0, first.generation)
    );
    assert!(second.generation > first.generation);
    let check_load = |generation, admit| unsafe {
        desktop_applications_resource_cache_check_load(cache, generation, admit)
    };
    assert_eq!(check_load(first.generation, 0), 0);
    assert_eq!(check_load(second.generation, 0), 1);
    assert_eq!(check_load(second.generation, 2), -1);
    assert_eq!(check_load(second.generation, 1), 1);
    let hit = resolve(&resource);
    assert_eq!(
        (hit.status, hit.generation, hit.evicted_generation),
        (0, second.generation, 0)
    );

    let mut evicted = vec![u64::MAX; desktop_applications_resource_cache_capacity()];
    let result = unsafe {
        desktop_applications_resource_cache_invalidate(
            cache,
            &resource.identifier,
            evicted.as_mut_ptr(),
            evicted.len(),
        )
    };
    assert_eq!(result, 1);
    assert_eq!(evicted[0], hit.generation);
    assert!(
        evicted[1..]
            .iter()
            .all(|generation| *generation == u64::MAX)
    );
    assert_eq!(check_load(hit.generation, 1), 0);
    assert_eq!(
        unsafe { desktop_applications_resource_cache_check_load(null(), 2, 0) },
        -1
    );
    unsafe { desktop_applications_resource_cache_destroy(cache) };
}

#[test]
fn rejected_typed_cache_views_do_not_mutate_the_cache_or_output() {
    let cache = desktop_applications_resource_cache_create();
    let resolve =
        |resource| unsafe { desktop_applications_resource_cache_resolve(cache, resource) };
    let mut resource = resource();
    assert_eq!(
        resolve(null()).status,
        DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT
    );
    assert_eq!(
        unsafe { desktop_applications_resource_cache_resolve(null(), &resource) }.status,
        DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT
    );
    let generation = resolve(&resource).generation;
    assert_eq!(
        unsafe { desktop_applications_resource_cache_check_load(cache, generation, 1) },
        1
    );
    for invalid in [
        ResourceText {
            data: null(),
            length: 1,
        },
        text(&[0xff]),
    ] {
        resource.location = invalid;
        let rejected = resolve(&resource);
        assert_eq!(
            (
                rejected.status,
                rejected.generation,
                rejected.evicted_generation
            ),
            (DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT, 0, 0)
        );
    }
    resource.location = text(b"");
    assert_eq!(
        resolve(&resource).status,
        DESKTOP_APPLICATIONS_CACHE_INVALID_RESOURCE
    );
    resource.location = text(b"/app");
    resource.identifier.kind = 99;
    assert_eq!(
        resolve(&resource).status,
        DESKTOP_APPLICATIONS_CACHE_INVALID_IDENTIFIER
    );
    resource.identifier.kind = 0;

    let mut evicted = vec![u64::MAX; desktop_applications_resource_cache_capacity()];
    let mut invalid = ResourceIdentifier {
        kind: 0,
        value: text(&[0xff]),
    };
    assert_eq!(
        unsafe {
            desktop_applications_resource_cache_invalidate(
                cache,
                &invalid,
                evicted.as_mut_ptr(),
                evicted.len(),
            )
        },
        DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT
    );
    invalid.value = text(b"");
    assert_eq!(
        unsafe {
            desktop_applications_resource_cache_invalidate(
                cache,
                &invalid,
                evicted.as_mut_ptr(),
                evicted.len(),
            )
        },
        DESKTOP_APPLICATIONS_CACHE_INVALID_IDENTIFIER
    );
    assert_eq!(
        unsafe {
            desktop_applications_resource_cache_invalidate(
                cache,
                null(),
                evicted.as_mut_ptr(),
                evicted.len() - 1,
            )
        },
        DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT
    );
    assert_eq!(
        unsafe {
            desktop_applications_resource_cache_invalidate(cache, null(), null_mut(), evicted.len())
        },
        DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT
    );
    assert!(evicted.iter().all(|output| *output == u64::MAX));
    assert_eq!(resolve(&resource).generation, generation);

    let other_bytes =
        resource.identifier.value.length + resource.revision.length + resource.variant.length;
    let large = vec![b'x'; MAX_REQUEST_BYTES - other_bytes + 1];
    resource.location = text(&large);
    assert_eq!(
        resolve(&resource).status,
        DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT
    );
    resource.location = text(&large[..large.len() - 1]);
    let limit = resolve(&resource);
    assert_eq!((limit.status, limit.generation), (0, generation + 1));
    unsafe {
        desktop_applications_resource_cache_destroy(null_mut());
        desktop_applications_resource_cache_destroy(cache);
    }
}

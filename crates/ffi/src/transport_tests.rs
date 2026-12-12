use super::*;
use serde_json::{Value, json};
use std::ptr::{null, null_mut};

const INPUT_LIMIT: usize = 8 * 1024 * 1024;

struct OwnedBuffer(*mut Buffer);

impl OwnedBuffer {
    fn new(raw: *mut Buffer) -> Self {
        assert!(!raw.is_null());
        Self(raw)
    }

    fn bytes(&self) -> &[u8] {
        let mut length = 0;
        // The view borrows from the live owner, with the same lifetime as this borrow.
        let data = unsafe { desktop_applications_buffer_data(self.0, &mut length) };
        assert!(!data.is_null() && length > 0);
        unsafe { std::slice::from_raw_parts(data, length) }
    }

    fn json(&self) -> Value {
        serde_json::from_slice(self.bytes()).unwrap()
    }
}

impl Drop for OwnedBuffer {
    fn drop(&mut self) {
        unsafe { desktop_applications_buffer_free(self.0) }
    }
}

fn verify_admission(
    call: impl Fn(*const u8, usize) -> *mut Buffer,
    request: &[u8],
    expected: &Value,
) -> OwnedBuffer {
    // All nonnull lengths, including the rejected one, address allocated input.
    let mut input = vec![b' '; INPUT_LIMIT + 1];
    input[..request.len()].copy_from_slice(request);
    assert!(call(null(), 0).is_null());
    assert!(call(null(), 1).is_null());
    assert!(call(input.as_ptr(), input.len()).is_null());

    let exact_limit = OwnedBuffer::new(call(input.as_ptr(), INPUT_LIMIT));
    let small = OwnedBuffer::new(call(input.as_ptr(), request.len()));
    assert_eq!(exact_limit.json(), *expected);
    assert_eq!(exact_limit.bytes(), small.bytes());
    drop(small);

    let empty = OwnedBuffer::new(call(input.as_ptr(), 0));
    let failure = empty.json();
    let failure = failure.as_object().unwrap();
    assert_eq!(failure.len(), 1);
    assert!(
        failure["error"]
            .as_str()
            .is_some_and(|text| !text.is_empty())
    );
    assert_ne!(empty.0, exact_limit.0);
    drop(empty);
    assert_eq!(exact_limit.json(), *expected);
    exact_limit
}

#[test]
fn query_admission_keeps_result_owners_independent() {
    let selection_value = json!({"value": []});
    let selection = verify_admission(
        |input, length| unsafe { desktop_applications_query(4, input, length) },
        br#"{"lifecycles":[],"candidates":[]}"#,
        &selection_value,
    );
    let identifier = br#"{"kind":"bundle","value":" com.example.app "}"#;
    let resource = OwnedBuffer::new(unsafe {
        desktop_applications_query(1, identifier.as_ptr(), identifier.len())
    });
    assert_ne!(selection.0, resource.0);
    assert_eq!(selection.json(), selection_value);
    drop(selection);
    assert_eq!(
        resource.json(),
        json!({"value": {"kind": "bundle", "value": "com.example.app"}})
    );
    unsafe {
        assert!(desktop_applications_buffer_data(resource.0, null_mut()).is_null());
        let mut length = 17;
        assert!(desktop_applications_buffer_data(null(), &mut length).is_null());
        assert_eq!(length, 0);
        desktop_applications_buffer_free(null_mut());
    }
}

fn query_value(operation: u32, request: &[u8]) -> Value {
    OwnedBuffer::new(unsafe {
        desktop_applications_query(operation, request.as_ptr(), request.len())
    })
    .json()
}

#[test]
fn application_queries_keep_wire_validation_and_nullable_success() {
    for (request, message) in [
        (
            br#"{"kind":"bundle","value":"a","value":"b"}"#.as_slice(),
            "duplicate field",
        ),
        (
            br#"{"kind":"bundle","value":"a","extra":0}"#,
            "unknown field",
        ),
    ] {
        assert!(
            query_value(1, request)["error"]
                .as_str()
                .unwrap()
                .contains(message)
        );
    }
    assert_eq!(
        query_value(99, b"{}"),
        json!({"error": "Unknown operation"})
    );

    let snapshot = json!({
        "identity": {"processId": 40, "startTime": 100},
        "terminated": false,
    });
    let validated = json!({"expected": snapshot, "actual": snapshot}).to_string();
    assert_eq!(query_value(2, validated.as_bytes()), json!({"value": null}));
}

#[test]
fn windows_wire_preserves_native_outcomes_inside_the_value() {
    let decode = |buffer: Buffer| serde_json::from_slice::<Value>(&buffer.0).unwrap();
    assert_eq!(
        decode(process_windows_request(b"{}", |_: Empty| Ok(()))),
        json!({"value": {"result": null}})
    );
    assert_eq!(
        decode(process_windows_request(b"{}", |_: Empty| Err::<(), _>(
            native::Error::Unavailable
        ))),
        json!({"value": {"failure": "unavailable"}})
    );
    assert_eq!(
        decode(process_windows_request(b"{}", |_: Empty| Err::<(), _>(
            native::Error::Native(u32::MAX)
        ))),
        json!({"value": {"failure": {"native": u32::MAX}}})
    );
    let invalid = decode(process_windows_request(
        br#"{"extra":0}"#,
        |_: Empty| -> Result<(), native::Error> {
            panic!("invalid input must not reach the Windows adapter")
        },
    ));
    assert!(invalid["error"].as_str().unwrap().contains("unknown field"));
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
    let large = vec![b'x'; INPUT_LIMIT - other_bytes + 1];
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

#[test]
fn reconciliation_preserves_the_complete_sample_and_ordered_events_over_the_abi() {
    let reconcile = |previous: &Value, current: &Value| {
        let request = json!({"previous": previous, "current": current}).to_string();
        query_value(3, request.as_bytes())
    };
    let original = json!({
        "identity": {"processId": 40, "startTime": 100},
        "identifier": {"kind": "bundle", "value": "com.example.app"},
        "displayName": "Caf\u{e9}",
        "terminated": false,
    });
    let mut replacement = original.clone();
    replacement["identity"]["startTime"] = json!(u64::MAX);
    replacement["displayName"] = json!("Cafe\u{301}");
    let sample = |application: &Value| json!({"applications": [application], "frontmost": application["identity"]});
    let previous = sample(&original);
    let current = sample(&replacement);
    let mut terminated = original.clone();
    terminated["terminated"] = json!(true);
    let result = reconcile(&previous, &current);
    assert_eq!(
        result,
        json!({"value": {"state": current, "events": [
            {"lifecycle": "deactivated", "application": original},
            {"lifecycle": "terminated", "application": terminated},
            {"lifecycle": "launched", "application": replacement},
            {"lifecycle": "activated", "application": replacement},
        ]}})
    );
    assert_eq!(reconcile(&previous, &current), result);
    for (identifier, expected) in [
        (
            " com.example.app ",
            json!([
                {"lifecycle": "terminated", "application": terminated},
                {"lifecycle": "launched", "application": replacement},
            ]),
        ),
        ("com.example.other", json!([])),
    ] {
        let request = json!({
            "previous": previous,
            "current": current,
            "selection": {
                "lifecycles": ["launched", "terminated"],
                "identifier": {"kind": "bundle", "value": identifier},
            }
        });
        assert_eq!(
            query_value(3, request.to_string().as_bytes()),
            json!({"value": {"state": current, "events": expected}})
        );
    }
    assert_eq!(
        reconcile(&result["value"]["state"], &current),
        json!({"value": {"state": current, "events": []}})
    );

    let mut unavailable = previous.clone();
    unavailable["applications"][0]["identity"]["startTime"] = json!(0);
    for (before, after) in [(&unavailable, &current), (&previous, &unavailable)] {
        assert_eq!(
            reconcile(before, after),
            json!({"error": "IdentityUnavailable"})
        );
    }
    let mut padded = current.clone();
    padded["applications"][0]["identifier"]["value"] = json!(" com.example.app ");
    let mut selected = json!({
        "previous": previous,
        "current": padded,
        "selection": {
            "lifecycles": ["activated"],
            "identifier": {"kind": "bundle", "value": "com.example.app"}
        }
    });
    assert_eq!(
        query_value(3, selected.to_string().as_bytes()),
        json!({"value": {"state": current, "events": [
            {"lifecycle": "activated", "application": replacement}
        ]}})
    );
    selected["selection"]["identifier"]["value"] = json!(" ");
    assert_eq!(
        query_value(3, selected.to_string().as_bytes()),
        json!({"error": "InvalidIdentifier"})
    );
    selected["previous"] = unavailable;
    assert_eq!(
        query_value(3, selected.to_string().as_bytes()),
        json!({"error": "IdentityUnavailable"})
    );
    let mut stale_foreground = current.clone();
    stale_foreground["frontmost"] = previous["frontmost"].clone();
    assert_eq!(
        reconcile(&previous, &stale_foreground),
        json!({"error": "TargetChanged"})
    );
}

use desktop_applications::{
    ApplicationResourceCache, ApplicationResourceIdentity, IdentifierKind, ResourceCacheError,
};

fn resource() -> ApplicationResourceIdentity<'static> {
    ApplicationResourceIdentity {
        identifier: (IdentifierKind::Bundle, "com.example.é"),
        location: "/Sélection.app",
        revision: "révision",
        variant: "name:français",
    }
}

#[test]
fn a_missing_value_is_retried_and_retired_generations_cannot_be_admitted() {
    let mut cache = ApplicationResourceCache::default();
    let resource = resource();
    let missed = cache.resolve(resource).unwrap().generation;
    let retry = cache.resolve(resource).unwrap();
    assert!(missed < retry.generation);
    assert_eq!(retry.evicted_generation, Some(missed));
    assert!(!cache.check_load(missed, true));
    assert!(cache.check_load(retry.generation, true));

    let hit = cache.resolve(resource).unwrap();
    assert_eq!(hit.generation, retry.generation);
    assert_eq!(hit.evicted_generation, None);
    assert_eq!(cache.invalidate(None).unwrap(), [hit.generation]);
    assert!(cache.resolve(resource).unwrap().generation > hit.generation);
    assert!(!cache.check_load(hit.generation, true));
}

#[test]
fn cache_keys_use_exact_spelling_for_every_identity_component() {
    let mut cache = ApplicationResourceCache::default();
    let original = resource();
    let identifier = ApplicationResourceIdentity {
        identifier: (IdentifierKind::Bundle, "com.example.e\u{301}"),
        ..original
    };
    let location = ApplicationResourceIdentity {
        location: "/Se\u{301}lection.app",
        ..original
    };
    let variant = ApplicationResourceIdentity {
        variant: "name:franc\u{327}ais",
        ..original
    };
    let revision = ApplicationResourceIdentity {
        revision: "re\u{301}vision",
        ..original
    };
    let mut generations = Vec::new();
    for resource in [original, identifier, location, variant] {
        let resolved = cache.resolve(resource).unwrap();
        assert!(resolved.evicted_generation.is_none());
        let next = resolved.generation;
        assert!(cache.check_load(next, true));
        generations.push(next);
    }

    let revised = cache.resolve(revision).unwrap();
    assert_eq!(revised.evicted_generation, Some(generations[0]));
    let invalidated = cache.invalidate(Some(original.identifier)).unwrap();
    assert_eq!(
        invalidated,
        [generations[2], generations[3], revised.generation]
    );
    assert!(cache.check_load(generations[1], false));
}

#[test]
fn rejected_keys_and_identifier_filters_leave_ready_generations_current() {
    let mut cache = ApplicationResourceCache::default();
    let resource = resource();
    let initial = cache.resolve(resource).unwrap().generation;
    assert!(cache.check_load(initial, true));

    for invalid in [
        ApplicationResourceIdentity {
            location: "",
            ..resource
        },
        ApplicationResourceIdentity {
            revision: "",
            ..resource
        },
        ApplicationResourceIdentity {
            variant: "",
            ..resource
        },
    ] {
        assert_eq!(
            cache.resolve(invalid),
            Err(ResourceCacheError::InvalidResource)
        );
        assert_eq!(cache.resolve(resource).unwrap().generation, initial);
    }
    for invalid in [" \n", "com.example\0.app"] {
        let identifier = (IdentifierKind::Bundle, invalid);
        assert_eq!(
            cache.resolve(ApplicationResourceIdentity {
                identifier,
                ..resource
            }),
            Err(ResourceCacheError::InvalidIdentifier)
        );
        assert_eq!(
            cache.invalidate(Some(identifier)),
            Err(ResourceCacheError::InvalidIdentifier)
        );
        assert_eq!(cache.resolve(resource).unwrap().generation, initial);
    }

    let distinct = (IdentifierKind::Bundle, "com.example.e\u{301}");
    assert!(cache.invalidate(Some(distinct)).unwrap().is_empty());
    assert_eq!(
        cache.invalidate(Some(resource.identifier)).unwrap(),
        [initial]
    );
    assert_eq!(cache.resolve(resource).unwrap().generation, initial + 1);
    assert!(!cache.check_load(initial, true));
}

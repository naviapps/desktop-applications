use desktop_applications::{
    ApplicationIdentifier, ApplicationResourceCache,
    ApplicationResourceIdentity, ApplicationSnapshot, IdentifierKind, ProcessIdentity,
    ValidationError, validate_target,
};

fn main() {
    let identifier = ApplicationIdentifier {
        kind: IdentifierKind::Bundle,
        value: "  com.example.Consumer  ".into(),
    };
    let normalized = identifier.normalized().unwrap();
    assert_eq!(normalized.value, "com.example.Consumer");

    let recorded = ApplicationSnapshot {
        identity: ProcessIdentity {
            process_id: 42,
            start_time: 100,
        },
        identifier: Some(identifier.clone()),
        display_name: None,
        terminated: false,
    };
    let mut observed = recorded.clone();
    observed.identifier = Some(normalized.clone());
    assert_eq!(validate_target(&recorded, &observed), Ok(()));
    observed.identity.start_time = 101;
    assert_eq!(
        validate_target(&recorded, &observed),
        Err(ValidationError::TargetChanged)
    );

    let mut cache = ApplicationResourceCache::default();
    let generation = cache
        .resolve(ApplicationResourceIdentity {
            identifier: (identifier.kind, &identifier.value),
            location: "fixture-location",
            revision: "fixture-revision",
            variant: "icon",
        })
        .unwrap()
        .generation;
    assert!(cache.check_load(generation, false));

    let invalidation = cache.invalidate(Some((normalized.kind, &normalized.value))).unwrap();
    assert_eq!(invalidation, [generation]);
    assert!(!cache.check_load(generation, true));
    println!(
        "Standalone Rust Git DesktopApplications consumer passed identity, stale target and cache invalidation."
    );
}

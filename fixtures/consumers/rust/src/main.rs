use desktop_applications::{
    ApplicationIdentifier, ApplicationResourceCache, ApplicationResourceIdentity,
    ApplicationSnapshot, IdentifierKind, ProcessIdentity, ValidationError, validate_target,
};

#[cfg(target_os = "macos")]
fn check_macos_discovery() {
    use desktop_applications_macos::{
        current_application, current_running_application, running_application, snapshot,
    };

    let process_id = std::process::id();
    let current = snapshot(&current_running_application());
    assert!(current.identity.process_id == 0 || current.identity.process_id == process_id);
    let live_identity =
        (current.identity.process_id > 0 && !current.terminated).then_some(current.identity);
    assert_eq!(
        current_application().map(|value| value.identity),
        live_identity
    );

    // AppKit may omit a command-line process from lookups by PID.
    if let Some(found) = running_application(i32::try_from(process_id).unwrap()) {
        assert_eq!(found.identity.process_id, process_id);
        assert!(!found.terminated);
    }
    assert!(running_application(0).is_none());
}

fn main() {
    let identifier = ApplicationIdentifier {
        kind: IdentifierKind::Bundle,
        value: "\u{2003}com.example.Cafe\u{301}\u{3000}".into(),
    };
    let normalized = identifier.normalized().unwrap();
    assert_eq!(normalized.value, "com.example.Cafe\u{301}");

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
    observed.identifier.as_mut().unwrap().value = "com.example.Caf\u{e9}".into();
    assert_eq!(
        validate_target(&recorded, &observed),
        Err(ValidationError::IdentifierMismatch)
    );
    observed.identifier = Some(normalized.clone());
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
    assert!(cache.contains_generation(generation));
    assert!(cache.get(generation).is_none());
    assert_eq!(cache.admit(generation, "fixture-value"), Ok(None));
    assert_eq!(cache.get(generation), Some(&"fixture-value"));

    let invalidation = cache
        .invalidate(Some((normalized.kind, &normalized.value)))
        .unwrap();
    assert_eq!(invalidation, ["fixture-value"]);
    assert_eq!(cache.admit(generation, "stale"), Err("stale"));

    #[cfg(target_os = "macos")]
    check_macos_discovery();

    println!(
        "Standalone Rust Git DesktopApplications consumer passed identity, stale target and cache invalidation."
    );
}

use super::*;

#[test]
fn bundle_lookup_trims_input_and_compares_canonical_spelling() {
    autoreleasepool(|_| {
        let spelling = "com.example.cafe\u{301}";
        let input = normalized_bundle_identifier("\u{2003}com.example.café\n").unwrap();
        let actual = NSString::from_str(spelling);
        assert!(bundle_identifier_matches(&actual, &input));
        assert_eq!(copy_string(&actual), spelling);

        for distinct in ["com.example.Café", " com.example.café", "com.example.cafe"] {
            assert!(!bundle_identifier_matches(
                &NSString::from_str(distinct),
                &input
            ));
        }
        for invalid in ["", "\t\n", "com.example.\0app", "com.example.\napp"] {
            assert!(normalized_bundle_identifier(invalid).is_none());
        }
    });
}

#[test]
fn native_string_projection_keeps_null_and_non_ascii_bytes() {
    let spelling = "cafe\u{301}\0🦀\0";
    assert_eq!(copy_string(&NSString::from_str(spelling)), spelling);
    assert_eq!(copy_string(&NSString::from_str("")), "");
}

#[test]
fn launch_date_preserves_existing_rounded_epoch_token() {
    assert_eq!(launch_token(1.0 / 128.0), 7_813);
    assert_eq!(launch_token(1_700_000_000.125), 1_700_000_000_125_000);
    for invalid in [0.0, 0.000_000_1, -1.0, f64::INFINITY, f64::NAN, 1e20] {
        assert_eq!(launch_token(invalid), 0);
    }
}

#[test]
fn current_and_pid_queries_agree_with_appkit() {
    autoreleasepool(|_| {
        // The test only observes its own process, which may lack a Launch Services registration.
        let native = NSRunningApplication::currentApplication();
        let pid = native.processIdentifier();
        let expected = (pid > 0 && !native.isTerminated()).then(|| ApplicationSnapshot {
            identity: ProcessIdentity {
                process_id: pid as u32,
                start_time: native
                    .launchDate()
                    .map_or(0, |date| launch_token(date.timeIntervalSince1970())),
            },
            identifier: native
                .bundleIdentifier()
                .map(|value| ApplicationIdentifier {
                    kind: IdentifierKind::Bundle,
                    value: value.to_string(),
                }),
            display_name: native.localizedName().map(|value| value.to_string()),
            terminated: false,
        });
        assert_eq!(current_application(), expected);

        let pid = i32::try_from(std::process::id()).unwrap();
        let expected = NSRunningApplication::runningApplicationWithProcessIdentifier(pid)
            .filter(|application| {
                application.processIdentifier() == pid && !application.isTerminated()
            })
            .map(|application| snapshot(&application));
        assert_eq!(running_application(pid), expected);
        assert!(running_application(0).is_none());
        assert!(running_application(-1).is_none());
    });
}

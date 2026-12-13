.DEFAULT_GOAL := check
SDK_TOOLING ?= mise run sdk-tooling --
SWIFT_FLAGS := -Xswiftc -warnings-as-errors
.PHONY: check check-source check-bindings check-distribution native prepare-native native-verify check-header generate-header test test-consumer test-installed-consumers test-rust test-distribution-tools lint format clean
check: check-source check-bindings test test-consumer

check-source: test-rust

check-bindings: lint check-header

check-distribution: test-distribution-tools test-installed-consumers
clean:
	$(SDK_TOOLING) clean .build target .native-build Artifacts \
	  fixtures/consumers/swift/.build fixtures/acceptance/macos/.build fixtures/acceptance/windows/target
lint:
	$(SDK_TOOLING) quality check
format:
	$(SDK_TOOLING) quality format
native: prepare-native
prepare-native:
	$(SDK_TOOLING) xcframework --ensure
native-verify:
	$(SDK_TOOLING) xcframework --verify
check-header: prepare-native
	$(SDK_TOOLING) c-headers check
generate-header:
	$(SDK_TOOLING) c-headers generate
test: export SDK_TOOLING_LOCAL_FRAMEWORKS := 1
test: prepare-native
	swift test $(SWIFT_FLAGS)
test-consumer: prepare-native
	$(SDK_TOOLING) swift-consumer
test-installed-consumers: prepare-native
	$(SDK_TOOLING) rust-c-consumers
test-distribution-tools:
	$(SDK_TOOLING) python -m unittest discover -s distribution/tests -v
test-rust:
	cargo fmt --all -- --check
	cargo clippy --workspace --all-targets --locked --offline -- -D warnings
	cargo test --workspace --locked --offline

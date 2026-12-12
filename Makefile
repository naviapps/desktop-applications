.DEFAULT_GOAL := check
SDK_TOOLING ?= mise run sdk-tooling --
SWIFT_FLAGS := -Xswiftc -warnings-as-errors
.PHONY: check check-source test-managed check-distribution native prepare-native native-verify check-header generate-header test test-consumer test-installed-consumers test-rust test-distribution-tools test-nuget lint clean
check: check-source test test-consumer

check-source: lint check-header test-rust test-managed

check-distribution: test-distribution-tools test-nuget
clean:
	$(SDK_TOOLING) clean .build target .native-build Artifacts \
	  fixtures/consumers/swift/.build fixtures/acceptance/macos/.build fixtures/acceptance/windows/target \
	  bindings/dotnet/src/NaviApps.DesktopApplications/bin bindings/dotnet/src/NaviApps.DesktopApplications/obj \
	  bindings/dotnet/tests/DesktopApplications.Tests/bin bindings/dotnet/tests/DesktopApplications.Tests/obj \
	  fixtures/acceptance/windows/dotnet/bin fixtures/acceptance/windows/dotnet/obj
lint:
	$(SDK_TOOLING) quality check --dotnet
native: prepare-native
prepare-native:
	$(SDK_TOOLING) xcframework --ensure
native-verify:
	$(SDK_TOOLING) xcframework --verify
check-header: prepare-native
	$(SDK_TOOLING) c-headers check
generate-header:
	$(SDK_TOOLING) c-headers generate
test: prepare-native
	swift test $(SWIFT_FLAGS)
test-consumer: prepare-native
	$(SDK_TOOLING) swift-consumer
test-installed-consumers: prepare-native
	$(SDK_TOOLING) rust-c-consumers
test-nuget: prepare-native
	$(SDK_TOOLING) python -m distribution.nuget
test-distribution-tools:
	$(SDK_TOOLING) python -m unittest discover -s distribution/tests -v
# The Windows x64 fixture binary is built by the native acceptance driver.
test-rust:
	cargo clippy --workspace --exclude desktop-applications-test-target --all-targets --locked --offline -- -D warnings
	cargo test --workspace --locked --offline

.PHONY: format
format:
	$(SDK_TOOLING) quality format --dotnet

ifneq ($(filter check-distribution test-nuget,$(MAKECMDGOALS)),)
# NuGet acceptance runs the same managed source tests before packing.
test-managed: test-nuget
else
test-managed: prepare-native
	$(SDK_TOOLING) python -m distribution.nuget --source-only
endif

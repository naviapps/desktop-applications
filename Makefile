.DEFAULT_GOAL := check
SDK_TOOLING ?= mise run sdk-tooling --
SWIFT_FLAGS := -Xswiftc -warnings-as-errors
.PHONY: check check-source test-managed check-distribution native native-verify check-header generate-header test test-consumer test-installed-consumers test-rust test-distribution-tools test-nuget lint clean
check: check-source test test-consumer

check-source: lint check-header test-rust test-managed

check-distribution: test-distribution-tools test-nuget
clean:
	$(SDK_TOOLING) clean .build target .native-build \
	  fixtures/consumers/swift/.build fixtures/acceptance/macos/.build fixtures/acceptance/windows/target \
	  bindings/dotnet/src/NaviApps.DesktopApplications/bin bindings/dotnet/src/NaviApps.DesktopApplications/obj \
	  bindings/dotnet/tests/DesktopApplications.Tests/bin bindings/dotnet/tests/DesktopApplications.Tests/obj \
	  fixtures/acceptance/windows/dotnet/bin fixtures/acceptance/windows/dotnet/obj
lint:
	$(SDK_TOOLING) quality check --dotnet
native:
	$(SDK_TOOLING) xcframework
generate-header:
	$(SDK_TOOLING) c-headers generate
test:
	swift test $(SWIFT_FLAGS)
test-consumer:
	$(SDK_TOOLING) swift-consumer
# Keep header preparation ordered when other checks share this invocation.
test-installed-consumers: | $(if $(filter-out test-installed-consumers,$(MAKECMDGOALS)),check-header)
	$(SDK_TOOLING) rust-c-consumers
test-nuget:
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
# NuGet acceptance verifies the same declarations and framework before running managed tests.
check-header native-verify test-managed: test-nuget
else
native-verify:
	$(SDK_TOOLING) xcframework --verify
ifneq ($(filter native-verify,$(MAKECMDGOALS)),)
# Native verification also checks the retained headers and module map.
check-header: native-verify
else
check-header:
	$(SDK_TOOLING) c-headers check
endif
test-managed:
	$(SDK_TOOLING) python -m distribution.nuget --source-only
endif

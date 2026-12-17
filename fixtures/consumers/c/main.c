#include <CDesktopApplications/desktop_applications.h>
#include <assert.h>
#include <dlfcn.h>
#include <objc/objc.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static void check_launch_plan(void *context, DesktopApplicationsBundleLaunchKind kind,
                              DesktopApplicationsResourceText file_name) {
    assert(kind == DesktopApplicationsBundleLaunchKind_RegisteredFirst);
    const char expected[] = "Example.APP";
    assert(file_name.data != NULL && file_name.length == sizeof expected - 1);
    assert(memcmp(file_name.data, expected, file_name.length) == 0);
    ++*(unsigned *)context;
}

static DesktopApplicationsResourceText text(const char *value) {
    return (DesktopApplicationsResourceText){(const uint8_t *)value, strlen(value)};
}

static void check_metadata(void *context, DesktopApplicationsBundleResourceView view) {
    assert(view.revision.data == NULL);
    assert(view.metadata != NULL && view.metadata_length == 1);
    const DesktopApplicationsBundleMetadataEntry entry = view.metadata[0];
    const char key[] = "CFBundleName";
    assert(entry.key.data != NULL && entry.key.length == sizeof key - 1);
    assert(memcmp(entry.key.data, key, entry.key.length) == 0);
    assert(entry.value.data != NULL && entry.value.length == 0);
    ++*(unsigned *)context;
}

static void check_bundle_metadata(void) {
    char path[] = "/tmp/desktop-applications-plist.XXXXXX";
    const char plist[] =
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        "<plist version=\"1.0\"><dict><key>CFBundleName</key>"
        "<string></string></dict></plist>";
    int file = mkstemp(path);
    assert(file >= 0);
    assert(write(file, plist, sizeof plist - 1) == (ssize_t)(sizeof plist - 1));
    assert(close(file) == 0);
    unsigned visits = 0;
    desktop_applications_bundle_metadata(text(path), 0, &visits, check_metadata);
    assert(unlink(path) == 0);
    assert(visits == 1);
}

static void check_target_identity(void) {
    // U+2003 and U+3000 are trimmed as Unicode whitespace. The decomposed
    // accent must keep its exact spelling when checking the captured process.
    const char padded[] = "\xe2\x80\x83" "com.Example.Cafe\xcc\x81" "\xe3\x80\x80";
    const char trimmed[] = "com.Example.Cafe\xcc\x81";
    DesktopApplicationsResourceIdentifier identifier = {0, text(padded)};
    DesktopApplicationsIdentifierRange range =
        desktop_applications_normalize_identifier(identifier);
    assert(range.status == DesktopApplicationsValidationStatus_Success);
    assert(range.offset == 3 && range.length == sizeof trimmed - 1);
    assert(memcmp(identifier.value.data + range.offset, trimmed, range.length) == 0);

    DesktopApplicationsResourceIdentifier live_identifier = {0, text(trimmed)};
    DesktopApplicationsTargetView expected = {42, 100, 0, &identifier};
    DesktopApplicationsTargetView actual = {42, 100, 0, &live_identifier};
    assert(desktop_applications_validate_target(expected, actual) ==
           DesktopApplicationsValidationStatus_Success);
    live_identifier.value = text("com.Example.Caf\xc3\xa9");
    assert(desktop_applications_validate_target(expected, actual) ==
           DesktopApplicationsValidationStatus_IdentifierMismatch);
    actual.identifier = NULL;
    assert(desktop_applications_validate_target(expected, actual) ==
           DesktopApplicationsValidationStatus_IdentifierUnavailable);
    actual.start_time = 101;
    assert(desktop_applications_validate_target(expected, actual) ==
           DesktopApplicationsValidationStatus_TargetChanged);
    actual.terminated = 1;
    assert(desktop_applications_validate_target(expected, actual) ==
           DesktopApplicationsValidationStatus_Terminated);
    actual.process_id = 0;
    assert(desktop_applications_validate_target(expected, actual) ==
           DesktopApplicationsValidationStatus_InvalidProcessId);
    actual.process_id = 42;
    actual.start_time = 0;
    actual.terminated = 0;
    assert(desktop_applications_validate_target(expected, actual) ==
           DesktopApplicationsValidationStatus_IdentityUnavailable);
    actual.terminated = 2;
    assert(desktop_applications_validate_target(expected, actual) ==
           DesktopApplicationsValidationStatus_InvalidInput);

    const uint8_t invalid_utf8[] = {0xff};
    identifier.value = (DesktopApplicationsResourceText){invalid_utf8, sizeof invalid_utf8};
    assert(desktop_applications_normalize_identifier(identifier).status ==
           DesktopApplicationsValidationStatus_InvalidInput);
    actual.terminated = 0;
    actual.start_time = expected.start_time;
    assert(desktop_applications_validate_target(expected, actual) ==
           DesktopApplicationsValidationStatus_InvalidInput);
    identifier.value = (DesktopApplicationsResourceText){NULL, 0};
    assert(desktop_applications_normalize_identifier(identifier).status ==
           DesktopApplicationsValidationStatus_InvalidIdentifier);
    assert(desktop_applications_validate_target(expected, actual) ==
           DesktopApplicationsValidationStatus_InvalidIdentifier);
}

static void check_current_snapshot(void *context,
                                   const DesktopApplicationsMacosSnapshotView *snapshot) {
    assert(snapshot != NULL);
    // AppKit may have no live process record for a command-line client.
    assert(snapshot->process_id == 0 || snapshot->process_id == (uint32_t)getpid());
    assert(snapshot->terminated <= 1);
    ++*(unsigned *)context;
}

static void check_current_application(void *context, const void *application) {
    assert(application != NULL);
    desktop_applications_macos_application_snapshot(application, context, check_current_snapshot);
}

static void count_application_label(void *context, DesktopApplicationsResourceText bundle_identifier,
                                    DesktopApplicationsResourceText display_name) {
    assert(bundle_identifier.data != NULL && display_name.data != NULL);
    ++*(unsigned *)context;
}

static void check_application_discovery(void) {
    unsigned visits = 0;
    desktop_applications_macos_application_snapshot(NULL, &visits, check_current_snapshot);
    desktop_applications_macos_running_application(0, &visits, check_current_application);
    desktop_applications_macos_visit_regular_application_labels(NULL, NULL, &visits,
                                                                count_application_label);
    assert(visits == 0);
    desktop_applications_macos_current_application(&visits, check_current_application);
    assert(visits == 1);
}

static void invalidate_running_changes(void *context) {
    (void)context;
}

static void destroy_running_changes_context(void *context) {
    atomic_fetch_add((atomic_uint *)context, 1);
}

static void check_running_changes_subscription(void) {
    // Resolve the workspace through the AppKit loaded by the installed framework.
    Class (*lookup_class)(const char *) = (Class (*)(const char *))dlsym(RTLD_DEFAULT, "objc_getClass");
    SEL (*lookup_selector)(const char *) = (SEL (*)(const char *))dlsym(RTLD_DEFAULT, "sel_registerName");
    id (*send_object)(Class, SEL) = (id (*)(Class, SEL))dlsym(RTLD_DEFAULT, "objc_msgSend");
    assert(lookup_class && lookup_selector && send_object);
    Class workspace_class = lookup_class("NSWorkspace");
    assert(workspace_class != Nil);
    id workspace = send_object(workspace_class, lookup_selector("sharedWorkspace"));
    assert(workspace != nil);

    static atomic_uint releases;
    DesktopApplicationsMacosRunningChanges *changes =
        desktop_applications_macos_observe_running_changes(
            workspace, invalidate_running_changes, &releases, destroy_running_changes_context);
    assert(changes != NULL && atomic_load(&releases) == 0);
    unsigned visits = 0;
    desktop_applications_macos_visit_regular_application_labels(NULL, changes, &visits,
                                                                count_application_label);
    desktop_applications_macos_cancel_running_changes(changes);

    // A concurrently delivered invalidation may still own the callback context.
    const struct timespec delay = {0, 10 * 1000 * 1000};
    for (unsigned retry = 0; retry < 100 && atomic_load(&releases) == 0; ++retry) {
        nanosleep(&delay, NULL);
    }
    assert(atomic_load(&releases) == 1);
}

static void check_instance_identifier(void *context, DesktopApplicationsResourceText identifier) {
    assert(identifier.data != NULL || identifier.length == 0);
    ++*(unsigned *)context;
}

static void check_application_control(void) {
    DesktopApplicationsTargetView invalid = {0, 0, 0, NULL};
    assert(desktop_applications_macos_control(invalid, 1, 0) ==
           DesktopApplicationsMacosControlStatus_InvalidProcessIdentifier);
    assert(desktop_applications_macos_control(invalid, UINT32_MAX, 0) ==
           DesktopApplicationsMacosControlStatus_InvalidInput);
    DesktopApplicationsResourceIdentifier too_long = {0, {NULL, 8 * 1024 * 1024 + 1}};
    invalid.identifier = &too_long;
    assert(desktop_applications_macos_control(invalid, 1, 0) ==
           DesktopApplicationsMacosControlStatus_InvalidProcessIdentifier);
    invalid.process_id = 42;
    invalid.terminated = 1;
    assert(desktop_applications_macos_control(invalid, 1, 0) ==
           DesktopApplicationsMacosControlStatus_ApplicationTerminated);
    invalid.terminated = 0;
    assert(desktop_applications_macos_control(invalid, 1, 0) ==
           DesktopApplicationsMacosControlStatus_InvalidBundleIdentifier);

    unsigned visits = 0;
    assert(desktop_applications_macos_instance_capture(0) == NULL);
    assert(desktop_applications_macos_instance_describe(NULL, &visits, check_instance_identifier) == 0);
    assert(visits == 0);
    assert(desktop_applications_macos_instance_is_current(NULL) == 0);
    assert(desktop_applications_macos_instance_is_current_frontmost(NULL, NULL) == 0);
    desktop_applications_macos_instance_destroy(NULL);

    DesktopApplicationsMacosApplicationInstance *instance =
        desktop_applications_macos_instance_capture(getpid());
    if (instance != NULL) {
        assert(desktop_applications_macos_instance_describe(instance, &visits,
                                                            check_instance_identifier) == getpid());
        assert(visits == 1);
        desktop_applications_macos_instance_destroy(instance);
    }
}

typedef struct {
    unsigned delivered;
    unsigned released;
    DesktopApplicationsMacosOpeningRequestOutcome outcome;
} OpeningResult;

static void complete_opening(void *context, DesktopApplicationsMacosOpeningRequestOutcome outcome) {
    OpeningResult *result = context;
    assert(result->released == 0);
    ++result->delivered;
    result->outcome = outcome;
}

static void release_opening(void *context) {
    ++((OpeningResult *)context)->released;
}

static void check_opening_request(void) {
    const DesktopApplicationsMacosOpeningRequestOutcome outcomes[] = {
        DesktopApplicationsMacosOpeningRequestOutcome_Cancelled,
        DesktopApplicationsMacosOpeningRequestOutcome_Accepted,
        DesktopApplicationsMacosOpeningRequestOutcome_Cancelled,
        DesktopApplicationsMacosOpeningRequestOutcome_Rejected};
    const size_t count = sizeof outcomes / sizeof outcomes[0];
    for (size_t i = 0; i < count; ++i) {
        DesktopApplicationsMacosOpeningRequest *request =
            desktop_applications_macos_opening_request_create();
        OpeningResult result = {0};
        if (i == 0) {
            desktop_applications_macos_opening_request_finish(request, outcomes[i]);
            assert(desktop_applications_macos_opening_request_begin(
                       request, complete_opening, &result, release_opening) == 0);
        } else {
            assert(desktop_applications_macos_opening_request_begin(
                       request, complete_opening, &result, release_opening) == 1);
            assert(result.delivered == 0 && result.released == 0);
            desktop_applications_macos_opening_request_finish(request, outcomes[i]);
        }
        assert(result.delivered == 1 && result.released == 1 && result.outcome == outcomes[i]);
        desktop_applications_macos_opening_request_finish(request, outcomes[(i + 1) % count]);
        desktop_applications_macos_opening_request_destroy(request);
        assert(result.delivered == 1 && result.released == 1 && result.outcome == outcomes[i]);
    }

    DesktopApplicationsMacosOpeningRequest *request =
        desktop_applications_macos_opening_request_create();
    OpeningResult invalid = {0};
    OpeningResult pending = {0};
    OpeningResult duplicate = {0};
    assert(desktop_applications_macos_opening_request_begin(
               NULL, complete_opening, &invalid, release_opening) == 0);
    assert(invalid.delivered == 0 && invalid.released == 1);
    assert(desktop_applications_macos_opening_request_begin(
               request, NULL, &invalid, release_opening) == 0);
    assert(invalid.delivered == 0 && invalid.released == 2);
    assert(desktop_applications_macos_opening_request_begin(
               request, complete_opening, &pending, release_opening) == 1);
    assert(desktop_applications_macos_opening_request_begin(
               request, complete_opening, &duplicate, release_opening) == 0);
    assert(duplicate.delivered == 0 && duplicate.released == 1);
    assert(pending.delivered == 0 && pending.released == 0);
    desktop_applications_macos_opening_request_destroy(request);
    assert(pending.delivered == 0 && pending.released == 1);
}

int main(void) {
    assert(desktop_applications_abi_version() == DESKTOP_APPLICATIONS_ABI_VERSION);
    check_target_identity();
    check_bundle_metadata();
    check_application_discovery();
    check_running_changes_subscription();
    check_application_control();
    check_opening_request();
    unsigned visits = 0;
    desktop_applications_bundle_launch_plan(text("Example.APP"), &visits, check_launch_plan);
    assert(visits == 1);
    assert(desktop_applications_bundle_name_is_usable(text(" Example ")) == 1);
    assert(desktop_applications_bundle_name_is_usable(text("\xe2\x80\x8b")) == 0);

    const uint8_t path_with_nul[] = {'/', 'b', 0, 'd'};
    assert(desktop_applications_bundle_can_open(NULL, 0, NULL) == 0);
    assert(desktop_applications_bundle_can_open(path_with_nul, sizeof path_with_nul, NULL) == 0);

    DesktopApplicationsResourceCache *cache = desktop_applications_resource_cache_create();
    assert(cache != NULL);
    DesktopApplicationsResourceIdentity resource = {
        {0, text(" com.Example.Fixture ")}, text("synthetic-installation"), text("r1"), text("icon")};
    DesktopApplicationsResourceResolution resolution =
        desktop_applications_resource_cache_resolve(cache, &resource);
    assert(resolution.status == 0 && resolution.generation > 0 && resolution.evicted_generation == 0);
    assert(desktop_applications_resource_cache_check_load(cache, resolution.generation, 1) == 1);
    resource.identifier.value = text("com.Example.Fixture");
    DesktopApplicationsResourceResolution hit =
        desktop_applications_resource_cache_resolve(cache, &resource);
    assert(hit.status == 0 && hit.generation == resolution.generation && hit.evicted_generation == 0);
    size_t capacity = desktop_applications_resource_cache_capacity();
    uint64_t *evicted = calloc(capacity, sizeof *evicted);
    assert(evicted != NULL);
    assert(desktop_applications_resource_cache_invalidate(cache, NULL, evicted, capacity - 1) ==
           DESKTOP_APPLICATIONS_CACHE_INVALID_INPUT);
    assert(desktop_applications_resource_cache_check_load(cache, hit.generation, 0) == 1);
    assert(desktop_applications_resource_cache_invalidate(cache, NULL, evicted, capacity) == 1);
    assert(evicted[0] == hit.generation);
    assert(desktop_applications_resource_cache_check_load(cache, hit.generation, 1) == 0);
    free(evicted);
    desktop_applications_resource_cache_destroy(cache);

    puts("Standalone installed C DesktopApplications consumer passed identity, stale target, "
         "observer ownership, cache invalidation and opening completion.");
    return 0;
}

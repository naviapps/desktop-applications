#include <CDesktopApplications/desktop_applications.h>
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { RESPONSE_CAPACITY = 512 };

static void copy_response(DesktopApplicationsBuffer *owner, char *response) {
    assert(owner != NULL);
    size_t length = 0;
    const uint8_t *view = desktop_applications_buffer_data(owner, &length);
    assert(view != NULL && length > 0 && length < RESPONSE_CAPACITY);
    memcpy(response, view, length);
    response[length] = '\0';
    desktop_applications_buffer_free(owner);
}

static DesktopApplicationsResourceText text(const char *value) {
    return (DesktopApplicationsResourceText){(const uint8_t *)value, strlen(value)};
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

int main(void) {
    assert(desktop_applications_abi_version() == DESKTOP_APPLICATIONS_ABI_VERSION);
    check_target_identity();
    char response[RESPONSE_CAPACITY];

    const char launch[] = "{\"kind\":\"launch\",\"target\":\"Example.APP\"}";
    copy_response(desktop_applications_query(5, (const uint8_t *)launch, sizeof launch - 1),
                  response);
    assert(strstr(response, "\"order\":[\"registered\",\"named\"]") != NULL);
    assert(strstr(response, "\"bundleFileName\":\"Example.APP\"") != NULL);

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

    puts("Standalone installed C DesktopApplications consumer passed identity, stale target and "
         "cache invalidation.");
    return 0;
}

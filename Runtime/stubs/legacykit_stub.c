/*
 * legacykit_stub.c — placeholder implementation of the LegacyKit runtime C ABI.
 *
 * Compiled by Scripts/build-stub.sh into Runtime/LegacyCore.xcframework so the
 * Swift package always has a binary target to link, even before the real Rust
 * runtime core has been built by Scripts/build-xcframework.sh.
 *
 * The stub reports itself through legacykit_runtime_version() ("legacykit-stub-0")
 * so LegacyKit can distinguish "runtime not built" from a working backend.
 */

#include "legacykit_runtime.h"

static void (*log_callback)(const char *line) = 0;

const char *legacykit_runtime_version(void) {
    return "legacykit-stub-0";
}

int legacykit_run_guest(const char *bundlePath) {
    (void)bundlePath;
    if (log_callback) {
        log_callback("legacykit: runtime core not built (stub)");
    }
    return -1;
}

void legacykit_set_log_callback(void (*callback)(const char *line)) {
    log_callback = callback;
}

int legacykit_SDL_main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    if (log_callback) {
        log_callback("legacykit: runtime core not built (stub)");
    }
    return 1;
}

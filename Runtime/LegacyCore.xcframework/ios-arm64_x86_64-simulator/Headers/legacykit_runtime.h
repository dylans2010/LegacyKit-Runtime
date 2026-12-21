#ifndef LEGACYKIT_RUNTIME_H
#define LEGACYKIT_RUNTIME_H

#ifdef __cplusplus
extern "C" {
#endif

/*
 * C ABI surface of the LegacyKit runtime core (the vendored touchHLE/iDared32bit
 * Rust static library). These symbols are provided by libLegacyRuntimeCore
 * produced by Scripts/build-xcframework.sh.
 *
 * All functions are synchronous and meant to be called from a dedicated
 * thread. Path arguments are UTF-8 C strings.
 */

/* Returns the runtime version string (static storage), e.g. "legacykit-ffi-1". */
const char *legacykit_runtime_version(void);

/*
 * Runs a guest application bundle until it exits.
 *   bundlePath: path to the guest .app bundle directory.
 * Returns 0 on clean exit, non-zero on failure.
 * This call blocks; it must run on a thread where the host UI/toolkit is
 * initialized (inside SDL_UIKitRunApp on iOS).
 */
int legacykit_run_guest(const char *bundlePath);

/*
 * Registers a callback invoked for each runtime log line.
 *   callback receives a NUL-terminated UTF-8 line; may be NULL to clear.
 * The callback may be invoked from any thread; it must not block.
 */
void legacykit_set_log_callback(void (*callback)(const char *line));

/*
 * SDL_main-compatible entry point for the standalone compatibility host.
 * Pass to SDL_UIKitRunApp(). Reads the guest path from the
 * LEGACYKIT_GUEST_PATH environment variable or argv[1].
 */
int legacykit_SDL_main(int argc, char **argv);

#ifdef __cplusplus
}
#endif

#endif /* LEGACYKIT_RUNTIME_H */

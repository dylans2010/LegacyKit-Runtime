/*
 * CompatibilityHost.c — minimal ARM64 iOS host executable for LegacyKit.
 *
 * Built by Scripts/build-host.sh and embedded into standalone legacy IPAs by
 * LKIPABuilder. At launch it:
 *   1. Locates the guest bundle at <main bundle>/LegacyResources/OriginalApplication.
 *   2. Reads <main bundle>/LegacyConfiguration.plist (informational; the Rust
 *      core applies upstream Options.txt semantics itself).
 *   3. Exports LEGACYKIT_GUEST_PATH and hands control to the emulator via
 *      SDL_UIKitRunApp -> legacykit_SDL_main.
 *
 * This file is compiled together with libLegacyRuntimeCore.a (which contains
 * the SDL2 static library and the touchHLE/iDared32bit Rust core).
 */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <limits.h>
#include <unistd.h>

/* Provided by SDL (inside libLegacyRuntimeCore.a). */
int SDL_UIKitRunApp(int argc, char *argv[], int (*main_function)(int, char **));

/* Provided by the LegacyKit FFI shim inside the Rust core. */
int legacykit_SDL_main(int argc, char **argv);

int main(int argc, char *argv[]) {
    @autoreleasepool {
        NSBundle *bundle = [NSBundle mainBundle];

        /* The Rust core locates bundled resources (Fonts/,
           DefaultOptions.txt) relative to the current directory, so make
           the app bundle the working directory. User data (Options.txt,
           saves, logs) uses absolute paths under the data container and is
           unaffected. */
        char bundlePath[PATH_MAX];
        if (realpath([bundle bundlePath].fileSystemRepresentation, bundlePath) != NULL) {
            chdir(bundlePath);
        }

        NSString *guestPath = [[bundle bundlePath]
            stringByAppendingPathComponent:@"LegacyResources/OriginalApplication"];

        NSFileManager *fm = [NSFileManager defaultManager];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:guestPath isDirectory:&isDir] || !isDir) {
            /* Fall back: maybe the host app itself IS the guest bundle
               (in-signer mode embeds resources at bundle root). */
            guestPath = [bundle bundlePath];
        }

        setenv("LEGACYKIT_GUEST_PATH", [guestPath UTF8String], 1);

        /* Optional: forward a runtime options file if the guest ships one. */
        NSString *optionsPath = [guestPath
            stringByAppendingPathComponent:@"Options.txt"];
        if ([fm fileExistsAtPath:optionsPath]) {
            setenv("LEGACYKIT_OPTIONS_PATH", [optionsPath UTF8String], 1);
        }

        return SDL_UIKitRunApp(argc, argv, legacykit_SDL_main);
    }
}

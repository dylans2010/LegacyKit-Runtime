/*
 * LegacyRuntimeC — C shim for the LegacyKit runtime FFI.
 * The actual symbols are provided by the LegacyRuntimeCore binary target
 * (Rust static library built by Scripts/build-xcframework.sh).
 * This translation unit exists so SwiftPM produces a Clang module.
 */
#include "legacykit_runtime.h"

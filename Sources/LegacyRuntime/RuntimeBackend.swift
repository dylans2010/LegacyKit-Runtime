import Foundation
import LegacyCore
#if canImport(LegacyRuntimeCore)
import LegacyRuntimeCore
#endif

/// Abstraction over the native emulation backend.
protocol RuntimeBackend: AnyObject, Sendable {
    /// Whether the backend binary is present in this build.
    static var isAvailable: Bool { get }
    /// Whether the backend supports pause/resume.
    var supportsPause: Bool { get }
    /// Starts the guest. Returns once the guest has been handed to the
    /// runtime; the guest then runs until it exits or `requestStop` is called.
    func start(bundleAt url: URL, arguments: [String]) throws
    func pause() throws
    func resume() throws
    /// Best-effort asynchronous stop request.
    func requestStop()
}

enum RuntimeBackendFactory {
    /// Whether the real runtime core is present. The committed stub
    /// XCFramework reports "legacykit-stub-0" from
    /// `legacykit_runtime_version()`; the real Rust core reports
    /// "legacykit-ffi-*".
    static var isAvailable: Bool {
        #if canImport(LegacyRuntimeCore)
        let version = String(cString: legacykit_runtime_version())
        return version.hasPrefix("legacykit-ffi")
        #else
        return false
        #endif
    }

    /// Selects the best available backend, or nil when only the stub
    /// XCFramework is present (see Scripts/build-xcframework.sh).
    static func makeDefault() -> (any RuntimeBackend)? {
        #if canImport(LegacyRuntimeCore)
        return isAvailable ? NativeRuntimeBackend() : nil
        #else
        return nil
        #endif
    }
}

/// Backend bridging to the Rust/iDared32bit static library.
///
/// NOTE: the upstream interpreter runs its own run loop inside
/// `legacykit_run_guest`; it does not currently expose pause/resume, so
/// `supportsPause` is false and those calls throw.
#if canImport(LegacyRuntimeCore)
final class NativeRuntimeBackend: RuntimeBackend, @unchecked Sendable {
    static var isAvailable: Bool { RuntimeBackendFactory.isAvailable }
    let supportsPause = false

    private var guestThread: Thread?
    private let lock = NSLock()
    private var stopRequested = false

    func start(bundleAt url: URL, arguments: [String]) throws {
        lock.lock()
        stopRequested = false
        lock.unlock()

        // The guest must run on a thread where the host UI run loop is
        // active (SDL_UIKitRunApp context on iOS). We hand off to a dedicated
        // thread and return; completion is reported via the runtime delegate.
        let thread = Thread { [weak self] in
            guard let self else { return }
            let code = url.path.withCString { legacykit_run_guest($0) }
            self.finish(withExitCode: Int32(code))
        }
        thread.name = "legacykit.guest"
        lock.lock()
        guestThread = thread
        lock.unlock()
        thread.start()
    }

    func pause() throws {
        throw LegacyError.runtimeFailure("interpreter backend does not support pause")
    }

    func resume() throws {
        throw LegacyError.runtimeFailure("interpreter backend does not support resume")
    }

    func requestStop() {
        // The upstream interpreter has no safe mid-instruction interrupt;
        // termination happens when the guest exits or the host tears down.
        lock.lock()
        stopRequested = true
        lock.unlock()
    }

    private func finish(withExitCode code: Int32) {
        lock.lock()
        guestThread = nil
        lock.unlock()
        _ = code
    }
}
#endif

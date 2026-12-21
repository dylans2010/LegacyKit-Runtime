import Foundation
import LegacyCore
import LegacyPackaging

/// Runtime lifecycle states.
public enum LegacyRuntimeState: String, Sendable, Hashable {
    case idle
    case loading
    case ready
    case running
    case paused
    case stopping
    case stopped
    case failed
}

/// Events emitted by a `LegacyRuntime` for UI/diagnostics consumption.
public enum LegacyRuntimeEvent: Sendable {
    case stateChanged(LegacyRuntimeState)
    case log(String)
    case guestCrashed(String)
    case guestExited(Int32)
}

/// Options controlling guest execution.
public struct LegacyRuntimeOptions: Sendable {
    /// Directory used for the isolated guest filesystem root.
    /// Defaults to `<app support>/LegacyKit/GuestData/<bundle id>`.
    public var guestDataRoot: URL?
    /// Whether the guest bundle is copied into isolated storage before launch.
    public var isolateGuestBundle: Bool
    /// Extra arguments appended after the bundle path (passed to the guest's
    /// argv, matching upstream touchHLE behavior).
    public var guestArguments: [String]
    /// Upstream runtime options file name to look for inside the guest bundle.
    public var optionsFileName: String

    public init(
        guestDataRoot: URL? = nil,
        isolateGuestBundle: Bool = true,
        guestArguments: [String] = [],
        optionsFileName: String = "Options.txt"
    ) {
        self.guestDataRoot = guestDataRoot
        self.isolateGuestBundle = isolateGuestBundle
        self.guestArguments = guestArguments
        self.optionsFileName = optionsFileName
    }
}

/// Delegate for runtime events (alternative to AsyncStream consumption).
public protocol LegacyRuntimeDelegate: AnyObject, Sendable {
    func runtime(_ runtime: LegacyRuntime, didEmit event: LegacyRuntimeEvent)
}

/// Manages the lifecycle of a legacy guest application: loading, isolated
/// storage setup, execution via the native runtime core, and diagnostics.
///
/// Thread-safety: all mutable state is guarded by `stateLock`. `start()` must
/// be called from a context where the host process can run the guest's UI
/// loop — in practice this means the standalone compatibility host app (see
/// `LKIPABuilder`), not an arbitrary host process.
public final class LegacyRuntime: @unchecked Sendable {

    // MARK: - Public state

    public private(set) var state: LegacyRuntimeState {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _state }
        set { stateLock.lock(); _state = newValue; stateLock.unlock() }
    }

    /// URL of the loaded guest `.app` bundle (possibly a copy inside the
    /// isolated guest data root).
    public private(set) var loadedBundleURL: URL?

    /// The compatibility configuration in effect.
    public private(set) var configuration: LegacyConfiguration = .default

    /// Whether the native runtime core is available in this build.
    public var isRuntimeCoreAvailable: Bool {
        RuntimeBackendFactory.isAvailable
    }

    // MARK: - Events

    /// Stream of runtime events. Multiple consumers may iterate.
    public let events: AsyncStream<LegacyRuntimeEvent>
    private let eventContinuation: AsyncStream<LegacyRuntimeEvent>.Continuation

    public weak var delegate: (any LegacyRuntimeDelegate)?

    // MARK: - Internals

    private let stateLock = NSLock()
    private var _state: LegacyRuntimeState = .idle
    private var backend: (any RuntimeBackend)?
    private var options = LegacyRuntimeOptions()
    private var guestArguments: [String] = []
    private var executionThread: Thread?

    public init() {
        var cont: AsyncStream<LegacyRuntimeEvent>.Continuation!
        events = AsyncStream { cont = $0 }
        eventContinuation = cont
    }

    deinit {
        eventContinuation.finish()
    }

    // MARK: - Lifecycle

    /// Loads a guest application from an `.app` bundle or `.ipa`.
    ///
    /// - Parameters:
    ///   - applicationAt: URL of the `.app` bundle or `.ipa` file.
    ///   - configuration: optional runtime configuration (defaults are read
    ///     from `LegacyConfiguration.plist` inside the bundle when present).
    ///   - options: runtime options.
    ///   - progress: optional progress callback.
    public func load(
        applicationAt url: URL,
        configuration: LegacyConfiguration? = nil,
        options: LegacyRuntimeOptions = LegacyRuntimeOptions(),
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        try ensureNotCancelled()
        transition(to: .loading)
        defer {
            if state == .loading { transition(to: .idle) }
        }

        self.options = options

        // Resolve the guest bundle: either directly or by extracting the IPA.
        let fm = FileManager.default
        var appBundleURL: URL
        var tempExtractionDir: URL?

        if url.pathExtension.lowercased() == "ipa" {
            let work = fm.temporaryDirectory
                .appendingPathComponent("LegacyKit_\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            tempExtractionDir = work
            appBundleURL = try IPAExtractor.extractAppBundle(from: url, to: work)
            progress?(0.4)
        } else {
            appBundleURL = url
        }

        guard fm.fileExists(
            atPath: appBundleURL.appendingPathComponent("Info.plist").path
        ) else {
            throw LegacyError.underlying("not an app bundle: missing Info.plist")
        }

        // Read embedded configuration if the caller didn't supply one.
        var config = configuration ?? Self.embeddedConfiguration(in: appBundleURL)
        let guestInfo = LegacyGuestMetadata.read(appBundleURL: appBundleURL)
        if config.guestBundleIdentifier == nil { config.guestBundleIdentifier = guestInfo.bundleIdentifier }
        if config.guestDisplayName == nil { config.guestDisplayName = guestInfo.displayName }
        if config.guestVersion == nil { config.guestVersion = guestInfo.shortVersion }
        self.configuration = config

        // Set up the isolated guest data root.
        let dataRoot = try makeGuestDataRoot(for: appBundleURL)
        try prepareGuestFilesystem(appBundle: appBundleURL, dataRoot: dataRoot)

        // Optionally copy the guest bundle into isolated storage so the guest
        // cannot be modified in place and host resources stay separate.
        var launchURL = appBundleURL
        if options.isolateGuestBundle {
            let isolated = dataRoot.appendingPathComponent("Bundle", isDirectory: true)
                .appendingPathComponent(appBundleURL.lastPathComponent, isDirectory: true)
            if fm.fileExists(atPath: isolated.path) {
                try fm.removeItem(at: isolated)
            }
            try fm.copyItem(at: appBundleURL, to: isolated)
            launchURL = isolated
        }

        self.loadedBundleURL = launchURL
        progress?(0.8)

        // Verify the guest executable architecture.
        if let execName = guestInfo.executableName {
            let execURL = launchURL.appendingPathComponent(execName)
            let macho = try MachOParser.parse(url: execURL)
            guard let slice = macho.preferredSlice else {
                throw LegacyError.unsupportedArchitecture("no usable slice")
            }
            if slice.isEncrypted {
                throw LegacyError.encryptedExecutable
            }
            config.guestArchitecture = slice.architecture.rawValue
            self.configuration = config
        }

        // Clean up temp extraction dir only after the bundle copy succeeded.
        if let temp = tempExtractionDir {
            // Keep the extracted bundle; only remove the staging root if the
            // bundle was copied elsewhere. We copied to dataRoot, so remove.
            if options.isolateGuestBundle {
                try? fm.removeItem(at: temp)
            }
        }

        // Select backend.
        self.backend = RuntimeBackendFactory.makeDefault()
        transition(to: .ready)
        progress?(1.0)
    }

    /// Starts guest execution. Must be called from the host's main/UI context.
    public func start() throws {
        guard state == .ready, let bundle = loadedBundleURL else {
            throw LegacyError.runtimeFailure("runtime not loaded (state: \(state.rawValue))")
        }
        guard let backend else {
            throw LegacyError.runtimeUnavailable
        }
        transition(to: .running)
        do {
            try backend.start(bundleAt: bundle, arguments: guestArguments)
        } catch {
            transition(to: .failed)
            emit(.guestCrashed(error.localizedDescription))
            throw error
        }
    }

    /// Pauses guest execution. Only meaningful for backends that support it.
    public func pause() throws {
        guard state == .running else {
            throw LegacyError.runtimeFailure("cannot pause in state \(state.rawValue)")
        }
        guard let backend, backend.supportsPause else {
            throw LegacyError.runtimeFailure("backend does not support pause")
        }
        try backend.pause()
        transition(to: .paused)
    }

    /// Resumes a paused guest.
    public func resume() throws {
        guard state == .paused else {
            throw LegacyError.runtimeFailure("cannot resume in state \(state.rawValue))")
        }
        guard let backend else { throw LegacyError.runtimeUnavailable }
        try backend.resume()
        transition(to: .running)
    }

    /// Requests guest termination. The interpreter backend cannot be
    /// interrupted mid-instruction; `stop()` marks the runtime stopped and
    /// asks the backend to unwind at the next safe point.
    public func stop() {
        guard state == .running || state == .paused else { return }
        transition(to: .stopping)
        backend?.requestStop()
        transition(to: .stopped)
        emit(.stateChanged(.stopped))
    }

    /// Returns a snapshot of runtime diagnostics.
    public func diagnostics() -> LegacyRuntimeDiagnostics {
        LegacyRuntimeDiagnostics(
            state: state,
            bundlePath: loadedBundleURL?.path,
            guestDataRoot: options.guestDataRoot?.path,
            runtimeCoreAvailable: RuntimeBackendFactory.isAvailable,
            configuration: configuration
        )
    }

    // MARK: - Internals

    private func transition(to newState: LegacyRuntimeState) {
        stateLock.lock()
        let old = _state
        _state = newState
        stateLock.unlock()
        if old != newState {
            emit(.stateChanged(newState))
        }
    }

    private func emit(_ event: LegacyRuntimeEvent) {
        eventContinuation.yield(event)
        delegate?.runtime(self, didEmit: event)
    }

    private func ensureNotCancelled() throws {
        if Task.isCancelled { throw LegacyError.cancelled }
    }

    private static func embeddedConfiguration(in appBundleURL: URL) -> LegacyConfiguration {
        // Compatibility host apps embed LegacyConfiguration.plist at the
        // bundle root or inside LegacyResources.
        let candidates = [
            appBundleURL.appendingPathComponent("LegacyConfiguration.plist"),
            appBundleURL.appendingPathComponent("LegacyResources/LegacyConfiguration.plist")
        ]
        for url in candidates {
            if let data = try? Data(contentsOf: url),
               let config = try? PropertyListDecoder().decode(LegacyConfiguration.self, from: data) {
                return config
            }
        }
        return .default
    }

    private func makeGuestDataRoot(for appBundleURL: URL) throws -> URL {
        let fm = FileManager.default
        let base = options.guestDataRoot
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("LegacyKit/GuestData", isDirectory: true)
        let bundleID = configuration.guestBundleIdentifier
            ?? appBundleURL.deletingPathExtension().lastPathComponent
        let root = base.appendingPathComponent(bundleID, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Creates the guest's standard directory layout (Documents, Library,
    /// tmp) inside the isolated data root.
    private func prepareGuestFilesystem(appBundle: URL, dataRoot: URL) throws {
        let fm = FileManager.default
        for dir in ["Documents", "Library", "Library/Preferences", "tmp", "Bundle"] {
            try fm.createDirectory(
                at: dataRoot.appendingPathComponent(dir, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
    }
}

/// Point-in-time diagnostics snapshot.
public struct LegacyRuntimeDiagnostics: Sendable {
    public let state: LegacyRuntimeState
    public let bundlePath: String?
    public let guestDataRoot: String?
    public let runtimeCoreAvailable: Bool
    public let configuration: LegacyConfiguration
}

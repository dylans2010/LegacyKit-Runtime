import Foundation

/// Errors produced by LegacyKit subsystems.
public enum LegacyError: Error, Sendable, CustomStringConvertible {
    /// The file is not a valid ZIP archive / IPA.
    case invalidArchive(String)
    /// The IPA does not contain an application bundle.
    case missingApplicationBundle
    /// A Mach-O binary is malformed or truncated.
    case malformedMachO(String)
    /// No usable architecture slice was found.
    case unsupportedArchitecture(String)
    /// The executable is FairPlay-encrypted; LegacyKit never bypasses DRM.
    case encryptedExecutable
    /// The upstream runtime has not been built (see Scripts/build-xcframework.sh).
    case runtimeUnavailable
    /// The runtime failed to load or initialize the guest.
    case runtimeFailure(String)
    /// A guest path escaped its sandbox root (path traversal).
    case pathTraversalBlocked(String)
    /// Cancellation was requested.
    case cancelled
    /// Any other subsystem failure.
    case underlying(String)

    public var description: String {
        switch self {
        case .invalidArchive(let detail): return "Invalid archive: \(detail)"
        case .missingApplicationBundle: return "IPA does not contain a .app bundle"
        case .malformedMachO(let detail): return "Malformed Mach-O: \(detail)"
        case .unsupportedArchitecture(let detail): return "Unsupported architecture: \(detail)"
        case .encryptedExecutable: return "Executable is encrypted (FairPlay DRM); decryption is not supported"
        case .runtimeUnavailable: return "Legacy runtime is not built. Run LegacyKit/Scripts/build-xcframework.sh"
        case .runtimeFailure(let detail): return "Runtime failure: \(detail)"
        case .pathTraversalBlocked(let path): return "Blocked path traversal: \(path)"
        case .cancelled: return "Operation cancelled"
        case .underlying(let detail): return detail
        }
    }
}

import Foundation

/// A failure KCode can report to the person running it.
///
/// Every case carries enough context to explain itself in a terminal: what
/// was attempted and what went wrong. Front ends print `description` to
/// stderr and exit nonzero.
public enum KCodeError: Error, Sendable, CustomStringConvertible {
  /// An external command exited nonzero.
  case commandFailed(command: String, status: Int32)
  /// A required program is not on `PATH`.
  case programMissing(name: String, hint: String)
  /// A path the request needs does not exist.
  case pathMissing(String)
  /// The directory is not a SwiftPM package (no `Package.swift`).
  case notAPackage(String)
  /// No target or product in the package answers to a scheme or name.
  case schemeNotFound(scheme: String, available: [String])
  /// An xcodebuild-mode option KCode does not support.
  case unsupportedOption(String)
  /// A malformed argument, with what was wrong.
  case invalidArgument(String)
  /// An artifact the build was supposed to produce is absent.
  case artifactMissing(String)

  public var description: String {
    switch self {
    case .commandFailed(let command, let status):
      "`\(command)` failed with exit status \(status)"
    case .programMissing(let name, let hint):
      "`\(name)` was not found. \(hint)"
    case .pathMissing(let path):
      "\(path) does not exist"
    case .notAPackage(let path):
      "\(path) is not a SwiftPM package: KCode builds packages, so it needs a Package.swift there"
    case .schemeNotFound(let scheme, let available):
      if available.isEmpty {
        "the package has no targets or products, so `\(scheme)` matches nothing"
      } else {
        "no target or product named `\(scheme)`; the package declares: \(available.joined(separator: ", "))"
      }
    case .unsupportedOption(let option):
      "KCode does not support `\(option)`"
    case .invalidArgument(let detail):
      detail
    case .artifactMissing(let artifact):
      "the build finished but did not produce \(artifact)"
    }
  }
}

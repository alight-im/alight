import Foundation

/// Where a KCode front end reports progress: diagnostics and build chatter
/// go to standard error so standard output stays usable for results that
/// other tools parse (`kcode list`, `-showBuildSettings`).
public struct Console: Sendable {
  /// The sink each message is written to, one line at a time.
  public var write: @Sendable (String) -> Void

  /// Creates a console writing to `write`.
  public init(write: @escaping @Sendable (String) -> Void) {
    self.write = write
  }

  /// Writes each message to standard error.
  public static let standard = Console { line in
    FileHandle.standardError.write(Data((line + "\n").utf8))
  }

  /// Discards every message; useful in tests.
  public static let quiet = Console { _ in }

  public func callAsFunction(_ line: String) {
    write(line)
  }
}

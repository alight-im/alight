import Foundation

/// An external program to run.
public struct Command: Sendable, Equatable {
  /// A program name looked up on `PATH`, or a path.
  public var executable: String
  /// The arguments, not including the program name.
  public var arguments: [String]
  /// The working directory; the caller's when nil.
  public var directory: URL?
  /// Variables added to (or replacing ones in) the inherited environment.
  public var environment: [String: String]
  /// Variables removed from the inherited environment before `environment`
  /// is applied.
  public var environmentRemovals: Set<String>
  /// Whether the program shares the caller's terminal instead of having its
  /// output captured line by line.
  public var inheritsTerminal: Bool

  /// Creates a command.
  public init(
    executable: String,
    arguments: [String] = [],
    directory: URL? = nil,
    environment: [String: String] = [:],
    environmentRemovals: Set<String> = [],
    inheritsTerminal: Bool = false
  ) {
    self.executable = executable
    self.arguments = arguments
    self.directory = directory
    self.environment = environment
    self.environmentRemovals = environmentRemovals
    self.inheritsTerminal = inheritsTerminal
  }

  /// The command as a user would type it, for messages and `--dry-run`.
  public var display: String {
    ([URL(fileURLWithPath: executable).lastPathComponent] + arguments).joined(separator: " ")
  }
}

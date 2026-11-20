/// Source location captured automatically by `#log`.
///
/// Swift's `#fileID` has the form `Module/File.swift`; the initializer derives
/// the module from that compile-time string rather than requiring authors to
/// repeat it.
public struct LogContext: Equatable, Codable, Sendable {
  /// Short file identity in `Module/File.swift` form.
  public var fileID: String

  /// Complete file path chosen by the compiler.
  public var filePath: String

  /// One-based source line.
  public var line: Int

  /// Enclosing function or accessor name.
  public var function: String

  /// Module that owns the source file.
  public var module: String

  /// Creates a source context from compiler-supplied literals.
  public init(fileID: String, filePath: String, line: Int, function: String) {
    self.fileID = fileID
    self.filePath = filePath
    self.line = line
    self.function = function
    self.module = fileID.split(separator: "/", maxSplits: 1).first.map(String.init) ?? fileID
  }
}

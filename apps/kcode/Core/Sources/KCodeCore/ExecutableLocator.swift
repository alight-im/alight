import Foundation

/// Finds programs on `PATH`.
public enum ExecutableLocator {
  /// The absolute path of `name` on `path` (default: the process `PATH`),
  /// or nil.
  public static func find(_ name: String, path: String? = ProcessInfo.processInfo.environment["PATH"]) -> String? {
    if name.contains("/") {
      return FileManager.default.isExecutableFile(atPath: name) ? name : nil
    }
    for directory in (path ?? "").components(separatedBy: ":") where !directory.isEmpty {
      let candidate = directory + "/" + name
      if FileManager.default.isExecutableFile(atPath: candidate) {
        return candidate
      }
    }
    return nil
  }
}

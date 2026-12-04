import Foundation

/// Finds programs on `PATH`.
public enum ExecutableLocator {
  /// The absolute path of `name` on `path` (default: the process `PATH`),
  /// or nil. Windows `PATH` entries split on semicolons and executable
  /// names may omit their `.exe`/`.bat`/`.cmd` suffix; POSIX platforms split
  /// on colons and use the name exactly. A forward slash remains a valid
  /// directory separator on both families.
  public static func find(_ name: String, path: String? = ProcessInfo.processInfo.environment["PATH"]) -> String? {
    if name.contains("/") || name.contains("\\") {
      return FileManager.default.isExecutableFile(atPath: name) ? name : nil
    }
    #if os(Windows)
    let separator = ";"
    let names: [String]
    if URL(fileURLWithPath: name).pathExtension.isEmpty {
      names = [name + ".exe", name + ".bat", name + ".cmd", name]
    } else {
      names = [name]
    }
    #else
    let separator = ":"
    let names = [name]
    #endif
    for directory in (path ?? "").components(separatedBy: separator) where !directory.isEmpty {
      for executableName in names {
        let candidate = directory + "/" + executableName
        if FileManager.default.isExecutableFile(atPath: candidate) {
          return candidate
        }
      }
    }
    return nil
  }
}

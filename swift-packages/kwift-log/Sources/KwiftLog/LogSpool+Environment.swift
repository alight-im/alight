import Foundation

extension LogSpool {
  /// The spool root a process uses: `KWIFTLOG_SPOOL`, else a folder in the
  /// user's caches (command-line tools and apps).
  public static func root(environment: [String: String]) -> URL {
    if let configured = environment["KWIFTLOG_SPOOL"], !configured.isEmpty {
      return URL(fileURLWithPath: configured, isDirectory: true)
    }
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return caches.appending(path: "kwift-log-spool", directoryHint: .isDirectory)
  }

  /// The limits `KWIFTLOG_SEGMENT_BYTES` and `KWIFTLOG_SPOOL_BYTES` ask for,
  /// the defaults otherwise.
  public static func limits(environment: [String: String]) -> Limits {
    let defaults = Limits()
    return Limits(
      segmentBytes: environment["KWIFTLOG_SEGMENT_BYTES"].flatMap(Int.init) ?? defaults.segmentBytes,
      capacityBytes: environment["KWIFTLOG_SPOOL_BYTES"].flatMap(Int.init) ?? defaults.capacityBytes)
  }

  /// Opens `source.service`'s spool under the environment's spool root.
  public static func open(source: LogSource, environment: [String: String]) throws -> LogSpool {
    try LogSpool(
      directory: root(environment: environment).appending(path: source.service, directoryHint: .isDirectory),
      source: source, limits: limits(environment: environment))
  }
}

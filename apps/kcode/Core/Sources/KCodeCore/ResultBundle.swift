import Foundation

/// Writes `-resultBundlePath` output: a directory holding an `Info.plist`
/// identifying it as a KCode result bundle and `test-results.json` with
/// the run's outcome — KCode's own format (not Xcode's binary
/// `.xcresult`).
public enum ResultBundle {
  /// Creates the result bundle directory at `url` for a completed test
  /// run.
  public static func write(
    at url: URL,
    for request: BuildRequest,
    filter: String?,
    scheme: String?
  ) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    let info: [String: Any] = [
      "Format": "KCodeResultBundle",
      "FormatVersion": 1,
      "ToolName": "kcode",
      "ToolVersion": KCodeVersion.current,
    ]
    try PropertyListSerialization.data(
      fromPropertyList: info, format: .xml, options: 0
    ).write(to: url.appending(path: "Info.plist"))
    var results: [String: Any] = [
      "action": "test",
      "package": request.package.path,
      "configuration": request.configuration.rawValue,
      "outcome": "succeeded",
      "timestamp": ISO8601DateFormatter().string(from: Date()),
    ]
    results["product"] = request.product
    results["target"] = request.target
    results["scheme"] = scheme
    results["filter"] = filter
    try JSONSerialization.data(
      withJSONObject: results, options: [.prettyPrinted, .sortedKeys]
    ).write(to: url.appending(path: "test-results.json"))
  }
}

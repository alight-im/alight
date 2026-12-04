import Foundation

// The evidence format. Two deliberate differences from the acceptance
// formats keep hosted evidence from ever being upgraded into native
// acceptance (TarwinHosted.md HS-017, decision AC-006):
//
//  1. The headers are `tarwin-hosted-conformance` / `tarwin-hosted-case`,
//     which no acceptance definition seals, so the controller's strict
//     prefix parsers reject them outright.
//  2. The result rows name the system `tarwin-hosted`, not `tarwin`, so a
//     row can never be read as a native kernel measurement.
//
// Inside those envelopes the case rows themselves use the exact acceptance
// outcome vocabularies, so a capture diffs row-for-row against what the
// on-target run of the same key will emit.

/// A run's identity: the collection UUID, the host architecture in the
/// acceptance spelling and the build identifier the invocation named.
public struct HostedEvidenceIdentity: Sendable {
  public let collection: String
  public let arch: String
  public let build: String

  public init(collection: String, arch: String, build: String) {
    self.collection = collection
    self.arch = arch
    self.build = build
  }

  /// The host's own architecture in the acceptance vocabulary. Hosted
  /// evidence is never claimed of another ISA: an aarch64 host running the
  /// hosted machine says aarch64, and the HS-017 flagging does the rest.
  public static var hostArch: String {
    #if arch(arm64)
      return "aarch64"
    #elseif arch(x86_64)
      return "x64"
    #else
      return "unknown"
    #endif
  }
}

/// Renders one case's capture: the strict hosted header, the binding rows,
/// the case's own evidence rows in order, the exact terminator, then — when
/// the case reported one — the summary as audit context behind the
/// terminator, never inside the machine-readable prefix.
public func renderCaseCapture(
  identity: HostedEvidenceIdentity, result: HostedCaseResult
) -> String {
  var text = "tarwin-hosted-case\tv1\t26.11.1\n"
  text += "collection\t\(identity.collection)\n"
  text += "key\t\(result.kase.key)\n"
  text += "suite\t\(result.kase.suite)\n"
  text += "arch\t\(identity.arch)\n"
  text += "build\t\(identity.build)\n"
  text += "status\t\(result.outcome.status.rawValue)\n"
  for row in result.outcome.rows {
    text += row + "\n"
  }
  text += "end\ttarwin-hosted-case\n"
  text += "summary\t\(result.outcome.summary.replacingOccurrences(of: "\n", with: " "))\n"
  return text
}

/// Renders the run's machine-readable index: one row per executed case with
/// its outcome, duration and capture file name, inside the strict hosted
/// envelope.
public func renderIndex(identity: HostedEvidenceIdentity, results: [HostedCaseResult]) -> String {
  var text = "tarwin-hosted-conformance\tv1\t26.11.1\n"
  text += "collection\t\(identity.collection)\n"
  text += "arch\t\(identity.arch)\n"
  text += "build\t\(identity.build)\n"
  for result in results {
    text +=
      "case\t\(result.kase.key)\t\(result.kase.suite)\t\(result.outcome.status.rawValue)"
      + "\t\(result.durationMicroseconds)\t\(captureFileName(for: result.kase))\n"
  }
  text += "end\ttarwin-hosted-conformance\n"
  return text
}

/// `<key>.log`, the same capture-per-key layout the acceptance archives
/// use, so audit tooling can pair hosted and native captures by name.
public func captureFileName(for kase: HostedCase) -> String {
  "\(kase.key).log"
}

/// Writes a run's evidence into `directory`, which must not already exist:
/// mixing runs is as meaningless hosted as it is native. Returns the index
/// path on success.
public func writeEvidence(
  results: [HostedCaseResult], identity: HostedEvidenceIdentity, directory: String
) throws -> String {
  let manager = FileManager.default
  if manager.fileExists(atPath: directory) {
    throw HostedEvidenceError("output directory already exists: \(directory)")
  }
  try manager.createDirectory(atPath: directory, withIntermediateDirectories: false)
  for result in results {
    let capture = renderCaseCapture(identity: identity, result: result)
    try capture.write(
      toFile: directory + "/" + captureFileName(for: result.kase), atomically: true,
      encoding: .utf8)
  }
  let index = directory + "/hosted-conformance.tsv"
  try renderIndex(identity: identity, results: results).write(
    toFile: index, atomically: true, encoding: .utf8)
  return index
}

public struct HostedEvidenceError: Error, CustomStringConvertible {
  public let description: String
  public init(_ description: String) { self.description = description }
}

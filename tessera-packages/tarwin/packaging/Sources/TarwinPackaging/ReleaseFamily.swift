import Foundation
import TarwinUpdate

// The release bundle: one directory carrying a complete release layout and
// the two macOS transport artifacts of exactly that layout. Release CI often
// produces the layout, ZIP64 archive and UDIF disk image as separate outputs;
// validating each one separately proves that each is authentic, but not that
// all three came from the same train. The bundle makes the family one layout
// contract instead. Its namespace is fixed:
//
// | Name | Contents |
// | --- | --- |
// | `release/` | the complete TRL1 release layout |
// | `release.zip` | the canonical macOS ZIP64 transport of that layout |
// | `release.dmg` | the canonical macOS UDIF transport of that layout |
//
// The transports remain transports rather than additional install artifacts:
// installation trust still comes from the signed train and recovery boot set
// inside `release/`. Bundle validation first validates that layout end to
// end, then validates both transports end to end and requires the release
// inventory and authenticated report inside each transport to be the layout's
// exactly. A ZIP or disk image for another train, another security version or
// another recovery pair is therefore a family mismatch even when it is a
// valid Tarwin release transport on its own.

/// The complete release layout directory inside a release bundle.
public let trainReleaseBundleReleaseObjectName = "release"
/// The canonical macOS ZIP64 transport inside a release bundle.
public let trainReleaseBundleArchiveObjectName = "release.zip"
/// The canonical macOS UDIF transport inside a release bundle.
public let trainReleaseBundleDiskImageObjectName = "release.dmg"

/// The object names of a release bundle, in contract order.
public let trainReleaseBundleObjectNames = [
  trainReleaseBundleReleaseObjectName,
  trainReleaseBundleArchiveObjectName,
  trainReleaseBundleDiskImageObjectName,
]

/// What staging or validating a release bundle established.
public struct TrainReleaseBundleReport: Equatable {
  public var release: TrainReleaseLayoutReport
  public var archiveBytes: UInt64
  public var diskImageBytes: UInt64

  public init(
    release: TrainReleaseLayoutReport, archiveBytes: UInt64, diskImageBytes: UInt64
  ) {
    self.release = release
    self.archiveBytes = archiveBytes
    self.diskImageBytes = diskImageBytes
  }
}

/// The first way staging or checking a release bundle fails its contract.
public enum TrainReleaseBundleError: Error, Equatable, CustomStringConvertible {
  case unreadable(String)
  case unwritable(String)
  case outputConflict(String)
  case missingObject(String)
  case unexpectedObject(String)
  case nonRegularObject(String)
  case artifactMismatch(String)

  public var description: String {
    switch self {
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .outputConflict(let path): return "release bundle output exists: \(path)"
    case .missingObject(let path): return "missing release bundle object \(path)"
    case .unexpectedObject(let path): return "unexpected release bundle object \(path)"
    case .nonRegularObject(let path): return "release bundle object has the wrong type: \(path)"
    case .artifactMismatch(let path): return "release bundle artifact belongs to another release: \(path)"
    }
  }
}

private func releaseBundleMetadata(_ name: String) -> Bool {
  name == ".DS_Store" || name.hasPrefix("._")
}

private func releaseBundleType(_ url: URL) -> (file: Bool, directory: Bool)? {
  guard let values = try? url.resourceValues(
    forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]),
    values.isSymbolicLink != true
  else { return nil }
  return (values.isRegularFile == true, values.isDirectory == true)
}

private func regularReleaseBundleFile(_ url: URL) -> Bool {
  guard let type = releaseBundleType(url) else { return false }
  return type.file
}

private func regularReleaseBundleDirectory(_ url: URL) -> Bool {
  guard let type = releaseBundleType(url) else { return false }
  return type.directory
}

private func checkReleaseBundleNamespace(_ root: URL) throws {
  guard regularReleaseBundleDirectory(root),
    let names = try? FileManager.default.contentsOfDirectory(atPath: root.path)
  else { throw TrainReleaseBundleError.unreadable(root.path) }
  var present = Set<String>()
  for name in names {
    if releaseBundleMetadata(name) { continue }
    guard trainReleaseBundleObjectNames.contains(name) else {
      throw TrainReleaseBundleError.unexpectedObject(name)
    }
    let url = root.appendingPathComponent(name, isDirectory: name == trainReleaseBundleReleaseObjectName)
    let validType = name == trainReleaseBundleReleaseObjectName
      ? regularReleaseBundleDirectory(url) : regularReleaseBundleFile(url)
    guard validType else { throw TrainReleaseBundleError.nonRegularObject(name) }
    present.insert(name)
  }
  for name in trainReleaseBundleObjectNames where !present.contains(name) {
    throw TrainReleaseBundleError.missingObject(name)
  }
}

private func releaseBundleFileBytes(_ url: URL, name: String) throws -> UInt64 {
  guard regularReleaseBundleFile(url),
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
    let size = attributes[.size] as? NSNumber
  else { throw TrainReleaseBundleError.unreadable(name) }
  return size.uint64Value
}

/// Write one bundle below a private sibling. The release layout is staged
/// once from authenticated input; the two macOS transports then copy that
/// layout in parallel while their per-object digest checks keep every copied
/// byte bound to the authenticated inventory. Neither transport pays for a
/// second installation-trust validation of the layout it just watched being
/// staged, while a replacement made before the copy still fails closed.
private func stageReleaseBundleTree(
  output: String,
  stageRelease: (_ output: String) throws -> TrainReleaseLayoutReport
) throws -> TrainReleaseBundleReport {
  let finalRoot = URL(fileURLWithPath: output, isDirectory: true)
  guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
    throw TrainReleaseBundleError.outputConflict(output)
  }
  let parent = finalRoot.deletingLastPathComponent()
  do { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
  catch { throw TrainReleaseBundleError.unwritable(output) }
  let staging = atomicStagingURL(for: finalRoot)
  var moved = false
  defer { if !moved { try? FileManager.default.removeItem(at: staging) } }
  do { try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true) }
  catch { throw TrainReleaseBundleError.unwritable(output) }

  let releaseURL = staging.appendingPathComponent(trainReleaseBundleReleaseObjectName, isDirectory: true)
  let archiveURL = staging.appendingPathComponent(trainReleaseBundleArchiveObjectName, isDirectory: false)
  let diskImageURL = staging.appendingPathComponent(
    trainReleaseBundleDiskImageObjectName, isDirectory: false)
  let release = try stageRelease(releaseURL.path)
  let transportBytes = try parallelSourceMap(count: 2) { index in
    if index == 0 {
      return try writeMacOSReleaseArchive(
        release: releaseURL, inventory: release.inventory, output: archiveURL.path)
    }
    return try writeMacOSReleaseDiskImage(
      release: releaseURL, inventory: release.inventory, output: diskImageURL.path)
  }
  guard transportBytes.count == 2 else { throw ParallelSourceEvaluationError.missingResult }
  guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
    throw TrainReleaseBundleError.outputConflict(output)
  }
  guard moveAtomicTreeIntoPlace(staging: staging, final: finalRoot) else {
    throw TrainReleaseBundleError.unwritable(output)
  }
  moved = true
  return TrainReleaseBundleReport(
    release: release, archiveBytes: transportBytes[0], diskImageBytes: transportBytes[1])
}

private struct ReleaseBundleTransportValidation {
  var release: TrainReleaseLayoutReport
  var bytes: UInt64
}

/// Validate a bundle tree whose namespace has already been checked. The
/// layout validates first because it is the install contract and the family
/// baseline; the archive and disk image then validate in parallel because
/// they extract and authenticate disjoint private copies. Results remain in
/// contract order, so the first failure identity is the serial contract's.
private func validateReleaseBundleTree(
  root: URL,
  validateRelease: (_ release: String) throws -> TrainReleaseLayoutReport,
  validateArchive: (_ archive: String) throws -> TrainReleaseLayoutReport,
  validateDiskImage: (_ image: String) throws -> MacOSReleaseDiskImageReport
) throws -> TrainReleaseBundleReport {
  let releaseURL = root.appendingPathComponent(trainReleaseBundleReleaseObjectName, isDirectory: true)
  let archiveURL = root.appendingPathComponent(trainReleaseBundleArchiveObjectName, isDirectory: false)
  let diskImageURL = root.appendingPathComponent(
    trainReleaseBundleDiskImageObjectName, isDirectory: false)
  let release = try validateRelease(releaseURL.path)
  let transports = try parallelSourceMap(count: 2) { index in
    if index == 0 {
      return ReleaseBundleTransportValidation(
        release: try validateArchive(archiveURL.path),
        bytes: try releaseBundleFileBytes(archiveURL, name: trainReleaseBundleArchiveObjectName))
    }
    let image = try validateDiskImage(diskImageURL.path)
    return ReleaseBundleTransportValidation(release: image.release, bytes: image.imageBytes)
  }
  guard transports.count == 2 else { throw ParallelSourceEvaluationError.missingResult }
  guard transports[0].release == release else {
    throw TrainReleaseBundleError.artifactMismatch(trainReleaseBundleArchiveObjectName)
  }
  guard transports[1].release == release else {
    throw TrainReleaseBundleError.artifactMismatch(trainReleaseBundleDiskImageObjectName)
  }
  return TrainReleaseBundleReport(
    release: release, archiveBytes: transports[0].bytes, diskImageBytes: transports[1].bytes)
}

/// Stage a complete release bundle. The package and recovery boot-set pair
/// authenticate end to end before the release layout is written; both macOS
/// transports then derive from that same staged layout in one atomic output
/// tree. The bundle root must not already exist.
@discardableResult
public func stageTrainReleaseBundle(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, output: String,
  options: TrainPublicationValidationOptions
) throws -> TrainReleaseBundleReport {
  try stageReleaseBundleTree(output: output) { releaseOutput in
    try stageTrainReleaseLayout(
      package: path, recoveryBootSet: archivePath, recoverySignature: signaturePath,
      output: releaseOutput, options: options)
  }
}

/// Bundle staging with an already composed train authority and recovery
/// authentication boundary, used by tests and automation that compose trust
/// once.
@discardableResult
func stageTrainReleaseBundle(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, output: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> TrainReleaseBundleReport {
  try stageReleaseBundleTree(output: output) { releaseOutput in
    try stageTrainReleaseLayout(
      package: path, recoveryBootSet: archivePath, recoverySignature: signaturePath,
      output: releaseOutput, authority: authority, securityFloor: securityFloor,
      authenticateRecovery: authenticateRecovery)
  }
}

/// Validate a complete release bundle end to end. The layout and both macOS
/// transports each authenticate under installation trust, and the transports'
/// authenticated release reports must be the layout's report exactly. Foreign,
/// missing, non-regular or mixed-release objects fail closed.
@discardableResult
public func validateTrainReleaseBundle(
  bundle: String, options: TrainPublicationValidationOptions
) throws -> TrainReleaseBundleReport {
  let root = URL(fileURLWithPath: bundle, isDirectory: true)
  try checkReleaseBundleNamespace(root)
  return try validateReleaseBundleTree(
    root: root,
    validateRelease: { try validateTrainReleaseLayout(release: $0, options: options) },
    validateArchive: { try validateMacOSTrainReleaseArchive(path: $0, options: options) },
    validateDiskImage: { try validateMacOSTrainReleaseDiskImage(path: $0, options: options) })
}

/// Bundle validation with an already composed train authority and recovery
/// authentication boundary.
@discardableResult
func validateTrainReleaseBundle(
  bundle: String, authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> TrainReleaseBundleReport {
  let root = URL(fileURLWithPath: bundle, isDirectory: true)
  try checkReleaseBundleNamespace(root)
  return try validateReleaseBundleTree(
    root: root,
    validateRelease: {
      try validateTrainReleaseLayout(
        release: $0, authority: authority, securityFloor: securityFloor,
        authenticateRecovery: authenticateRecovery)
    },
    validateArchive: {
      try validateMacOSTrainReleaseArchive(
        path: $0, authority: authority, securityFloor: securityFloor,
        authenticateRecovery: authenticateRecovery)
    },
    validateDiskImage: {
      try validateMacOSTrainReleaseDiskImage(
        path: $0, authority: authority, securityFloor: securityFloor,
        authenticateRecovery: authenticateRecovery)
    })
}

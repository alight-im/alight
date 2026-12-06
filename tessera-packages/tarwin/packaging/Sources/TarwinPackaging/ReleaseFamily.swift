import Foundation
import TarwinBoot
import TarwinUpdate

// The release bundle: one directory carrying a complete release layout, the
// two macOS transport artifacts of exactly that layout, and one canonical
// inventory binding the family. Release CI often produces the layout, ZIP64
// archive and UDIF disk image as separate outputs; validating each one
// separately proves that each is authentic, but not that all three came from
// the same train. The bundle makes the family one layout contract instead.
// Its namespace is fixed:
//
// | Name | Contents |
// | --- | --- |
// | `release/` | the complete TRL1 release layout |
// | `release.zip` | the canonical macOS ZIP64 transport of that layout |
// | `release.dmg` | the canonical macOS UDIF transport of that layout |
// | `release.trb` | the canonical TRB1 family inventory |
//
// The transports remain transports rather than additional install artifacts:
// installation trust still comes from the signed train and recovery boot set
// inside `release/`. Bundle validation first validates that layout end to
// end, then validates both transports end to end and requires the release
// inventory and authenticated report inside each transport to be the layout's
// exactly. A ZIP or disk image for another train, another security version or
// another recovery pair is therefore a family mismatch even when it is a
// valid Tarwin release transport on its own.
//
// TRB1 is the small machine-readable artifact boundary around that proof. It
// names the train, security version and target system root and carries the
// size and whole-object SHA-256 of the layout inventory, ZIP archive and UDIF
// image. A release host can therefore detect a missing, truncated or
// substituted family member before paying for end-to-end authentication, and
// can hand the fixed record to release metadata systems without parsing either
// macOS transport. The record never replaces installation-trust validation:
// its digests are transport evidence, while trust still comes only from the
// signed train and recovery boot set inside the layout.

/// The complete release layout directory inside a release bundle.
public let trainReleaseBundleReleaseObjectName = "release"
/// The canonical macOS ZIP64 transport inside a release bundle.
public let trainReleaseBundleArchiveObjectName = "release.zip"
/// The canonical macOS UDIF transport inside a release bundle.
public let trainReleaseBundleDiskImageObjectName = "release.dmg"
/// The canonical TRB1 release-family inventory inside a release bundle.
public let trainReleaseBundleInventoryObjectName = "release.trb"

/// The object names of a release bundle, in contract order.
public let trainReleaseBundleObjectNames = [
  trainReleaseBundleReleaseObjectName,
  trainReleaseBundleArchiveObjectName,
  trainReleaseBundleDiskImageObjectName,
  trainReleaseBundleInventoryObjectName,
]

public let trainReleaseBundleInventoryFormatVersion: UInt64 = 1
public let trainReleaseBundleInventoryHeaderBytes = 64
public let trainReleaseBundleInventoryRecordBytes = 40
public let trainReleaseBundleInventoryObjectCount = 3
public let trainReleaseBundleInventoryTrailerBytes = 32
public let trainReleaseBundleInventoryBytes =
  trainReleaseBundleInventoryHeaderBytes
  + trainReleaseBundleInventoryObjectCount * trainReleaseBundleInventoryRecordBytes
  + trainReleaseBundleInventoryTrailerBytes

/// The canonical byte records of a release-family inventory. The fixed order
/// is the layout inventory `release/release.trl`, then `release.zip`, then
/// `release.dmg`; their names are part of the contract and are not repeated.
public struct TrainReleaseBundleInventory: Equatable {
  public var train: TarwinTrainVersion
  public var securityVersion: UInt64
  public var systemRoot: Digest256
  public var releaseInventory: TrainReleaseObjectInventory
  public var archive: TrainReleaseObjectInventory
  public var diskImage: TrainReleaseObjectInventory

  public init(
    train: TarwinTrainVersion, securityVersion: UInt64, systemRoot: Digest256,
    releaseInventory: TrainReleaseObjectInventory,
    archive: TrainReleaseObjectInventory,
    diskImage: TrainReleaseObjectInventory
  ) {
    self.train = train
    self.securityVersion = securityVersion
    self.systemRoot = systemRoot
    self.releaseInventory = releaseInventory
    self.archive = archive
    self.diskImage = diskImage
  }

  public var objectsInCanonicalOrder: [TrainReleaseObjectInventory] {
    [releaseInventory, archive, diskImage]
  }
}

/// What staging or validating a release bundle established.
public struct TrainReleaseBundleReport: Equatable {
  public var release: TrainReleaseLayoutReport
  public var archiveBytes: UInt64
  public var diskImageBytes: UInt64
  public var inventory: TrainReleaseBundleInventory

  public init(
    release: TrainReleaseLayoutReport, archiveBytes: UInt64, diskImageBytes: UInt64,
    inventory: TrainReleaseBundleInventory
  ) {
    self.release = release
    self.archiveBytes = archiveBytes
    self.diskImageBytes = diskImageBytes
    self.inventory = inventory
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
  case malformedInventory(String)
  case inventoryDigestMismatch
  case inventoryMismatch(String)
  case objectSizeMismatch(String)
  case objectDigestMismatch(String)

  public var description: String {
    switch self {
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .outputConflict(let path): return "release bundle output exists: \(path)"
    case .missingObject(let path): return "missing release bundle object \(path)"
    case .unexpectedObject(let path): return "unexpected release bundle object \(path)"
    case .nonRegularObject(let path): return "release bundle object has the wrong type: \(path)"
    case .artifactMismatch(let path): return "release bundle artifact belongs to another release: \(path)"
    case .malformedInventory(let detail): return "malformed release bundle inventory: \(detail)"
    case .inventoryDigestMismatch: return "release bundle inventory digest mismatch"
    case .inventoryMismatch(let detail): return "release bundle inventory disagrees with the release: \(detail)"
    case .objectSizeMismatch(let path): return "release bundle object size differs from its inventory: \(path)"
    case .objectDigestMismatch(let path): return "release bundle object digest differs from its inventory: \(path)"
    }
  }
}

private func writeBundleWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count { bytes[offset + index] = UInt8((value >> UInt64(index * 8)) & 0xff) }
}

private func readBundleWord(_ bytes: UnsafeRawBufferPointer, at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

private func copyBundleDigest(_ digest: Digest256, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<32 { bytes[offset + index] = digest.byte(index) }
}

/// The canonical byte encoding of a release-family inventory. The format is
/// fixed-width little-endian:
///
/// | Offset | Field |
/// | --- | --- |
/// | 0 | magic `54 52 42 31` ("TRB1"), `u32` format version 1 |
/// | 8 | `u8` year, month, week of the train; 5 zero bytes |
/// | 16 | `u64` security version |
/// | 24 | target system root |
/// | 56 | `u64` object record count, exactly 3 |
/// | 64 | three 40-byte size/SHA-256 object records |
/// | 184 | SHA-256 of every byte before the trailer |
public func encodeTrainReleaseBundleInventory(_ inventory: TrainReleaseBundleInventory) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: trainReleaseBundleInventoryBytes)
  bytes[0] = 0x54
  bytes[1] = 0x52
  bytes[2] = 0x42
  bytes[3] = 0x31
  writeBundleWord(&bytes, at: 4, value: trainReleaseBundleInventoryFormatVersion, count: 4)
  bytes[8] = inventory.train.year
  bytes[9] = inventory.train.month
  bytes[10] = inventory.train.week
  writeBundleWord(&bytes, at: 16, value: inventory.securityVersion, count: 8)
  copyBundleDigest(inventory.systemRoot, into: &bytes, at: 24)
  writeBundleWord(&bytes, at: 56, value: UInt64(trainReleaseBundleInventoryObjectCount), count: 8)
  for (index, object) in inventory.objectsInCanonicalOrder.enumerated() {
    let base = trainReleaseBundleInventoryHeaderBytes + index * trainReleaseBundleInventoryRecordBytes
    writeBundleWord(&bytes, at: base, value: object.size, count: 8)
    copyBundleDigest(object.digest, into: &bytes, at: base + 8)
  }
  var hash = SHA256()
  bytes[0..<bytes.count - trainReleaseBundleInventoryTrailerBytes].withUnsafeBytes { hash.update($0) }
  copyBundleDigest(hash.finish(), into: &bytes, at: bytes.count - trainReleaseBundleInventoryTrailerBytes)
  return bytes
}

/// Parse a release-family inventory, requiring the exact canonical fixed
/// record layout and its trailing digest. There is no variable-length or
/// host-encoded field for a mirror or host tool to reinterpret.
public func decodeTrainReleaseBundleInventory(_ bytes: [UInt8]) throws -> TrainReleaseBundleInventory {
  guard bytes.count == trainReleaseBundleInventoryBytes else {
    throw TrainReleaseBundleError.malformedInventory("size")
  }
  let headerValid = bytes.withUnsafeBytes { raw in
    raw[0] == 0x54 && raw[1] == 0x52 && raw[2] == 0x42 && raw[3] == 0x31
      && readBundleWord(raw, at: 4, count: 4) == trainReleaseBundleInventoryFormatVersion
  }
  guard headerValid else { throw TrainReleaseBundleError.malformedInventory("magic or version") }
  let parsed = bytes.withUnsafeBytes { raw -> (UInt8, UInt8, UInt8, UInt64, UInt64) in
    (
      raw[8], raw[9], raw[10], readBundleWord(raw, at: 16, count: 8),
      readBundleWord(raw, at: 56, count: 8))
  }
  guard parsed.4 == UInt64(trainReleaseBundleInventoryObjectCount) else {
    throw TrainReleaseBundleError.malformedInventory("object count")
  }
  for index in 11..<16 where bytes[index] != 0 {
    throw TrainReleaseBundleError.malformedInventory("non-canonical header padding")
  }
  var hash = SHA256()
  bytes[0..<bytes.count - trainReleaseBundleInventoryTrailerBytes].withUnsafeBytes { hash.update($0) }
  let stored = bytes.withUnsafeBytes {
    Digest256($0, at: bytes.count - trainReleaseBundleInventoryTrailerBytes)
  }
  guard hash.finish() == stored else { throw TrainReleaseBundleError.inventoryDigestMismatch }
  guard let train = TarwinTrainVersion(year: parsed.0, month: parsed.1, week: parsed.2) else {
    throw TrainReleaseBundleError.malformedInventory("train version")
  }

  var objects: [TrainReleaseObjectInventory] = []
  objects.reserveCapacity(trainReleaseBundleInventoryObjectCount)
  bytes.withUnsafeBytes { raw in
    for index in 0..<trainReleaseBundleInventoryObjectCount {
      let base = trainReleaseBundleInventoryHeaderBytes + index * trainReleaseBundleInventoryRecordBytes
      objects.append(
        TrainReleaseObjectInventory(
          size: readBundleWord(raw, at: base, count: 8),
          digest: Digest256(raw, at: base + 8)))
    }
  }
  guard objects.count == trainReleaseBundleInventoryObjectCount else {
    throw TrainReleaseBundleError.malformedInventory("object records")
  }
  let systemRoot = bytes.withUnsafeBytes { Digest256($0, at: 24) }
  return TrainReleaseBundleInventory(
    train: train, securityVersion: parsed.3, systemRoot: systemRoot,
    releaseInventory: objects[0], archive: objects[1], diskImage: objects[2])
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

/// Hash one bundle object in a single streaming pass. Large transport bytes
/// are never held in memory; the returned counted size is exactly the number
/// of bytes that entered the digest.
private func hashReleaseBundleObject(_ url: URL, name: String) throws -> TrainReleaseObjectInventory {
  guard regularReleaseBundleFile(url), let handle = try? FileHandle(forReadingFrom: url)
  else { throw TrainReleaseBundleError.unreadable(name) }
  defer { try? handle.close() }
  var hash = SHA256()
  var size: UInt64 = 0
  while true {
    let piece: Data?
    do { piece = try handle.read(upToCount: 1024 * 1024) }
    catch { throw TrainReleaseBundleError.unreadable(name) }
    guard let piece, !piece.isEmpty else { break }
    piece.withUnsafeBytes { hash.update($0) }
    size += UInt64(piece.count)
  }
  return TrainReleaseObjectInventory(size: size, digest: hash.finish())
}

private func writeReleaseBundleInventory(_ bytes: [UInt8], to url: URL) throws {
  guard FileManager.default.createFile(atPath: url.path, contents: nil),
    let output = try? FileHandle(forWritingTo: url)
  else { throw TrainReleaseBundleError.unwritable(trainReleaseBundleInventoryObjectName) }
  var complete = false
  defer {
    if !complete {
      try? output.close()
      try? FileManager.default.removeItem(at: url)
    }
  }
  do {
    try output.write(contentsOf: Data(bytes))
    try output.synchronize()
    try output.close()
    complete = true
  } catch {
    throw TrainReleaseBundleError.unwritable(trainReleaseBundleInventoryObjectName)
  }
}

private func makeReleaseBundleInventory(
  release: TrainReleaseLayoutReport, releaseRoot: URL, archiveURL: URL, diskImageURL: URL
) throws -> TrainReleaseBundleInventory {
  let objects = try parallelSourceMap(count: trainReleaseBundleInventoryObjectCount) { index in
    if index == 0 {
      return try hashReleaseBundleObject(
        releaseRoot.appendingPathComponent(trainReleaseInventoryObjectName, isDirectory: false),
        name: "\(trainReleaseBundleReleaseObjectName)/\(trainReleaseInventoryObjectName)")
    }
    if index == 1 {
      return try hashReleaseBundleObject(archiveURL, name: trainReleaseBundleArchiveObjectName)
    }
    return try hashReleaseBundleObject(diskImageURL, name: trainReleaseBundleDiskImageObjectName)
  }
  guard objects.count == trainReleaseBundleInventoryObjectCount else {
    throw ParallelSourceEvaluationError.missingResult
  }
  return TrainReleaseBundleInventory(
    train: release.train.train,
    securityVersion: release.train.securityVersion,
    systemRoot: release.train.systemRoot,
    releaseInventory: objects[0], archive: objects[1], diskImage: objects[2])
}

/// Write one bundle below a private sibling. The release layout is staged
/// once from authenticated input; the two macOS transports then copy that
/// layout in parallel while their per-object digest checks keep every copied
/// byte bound to the authenticated inventory. The family inventory hashes the
/// three disjoint inventory/transport objects in parallel, is written as one
/// small synchronized object, and the whole tree moves into place only after
/// every family member is complete.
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
  let inventoryURL = staging.appendingPathComponent(
    trainReleaseBundleInventoryObjectName, isDirectory: false)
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
  let inventory = try makeReleaseBundleInventory(
    release: release, releaseRoot: releaseURL, archiveURL: archiveURL, diskImageURL: diskImageURL)
  try writeReleaseBundleInventory(encodeTrainReleaseBundleInventory(inventory), to: inventoryURL)
  guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
    throw TrainReleaseBundleError.outputConflict(output)
  }
  guard moveAtomicTreeIntoPlace(staging: staging, final: finalRoot) else {
    throw TrainReleaseBundleError.unwritable(output)
  }
  moved = true
  return TrainReleaseBundleReport(
    release: release, archiveBytes: transportBytes[0], diskImageBytes: transportBytes[1],
    inventory: inventory)
}

private struct ReleaseBundleEvidence {
  var release: TrainReleaseLayoutReport?
  var object: TrainReleaseObjectInventory
}

private func checkBundleInventoryObject(
  _ expected: TrainReleaseObjectInventory, _ actual: TrainReleaseObjectInventory, path: String
) throws {
  guard actual.size == expected.size else {
    throw TrainReleaseBundleError.objectSizeMismatch(path)
  }
  guard actual.digest == expected.digest else {
    throw TrainReleaseBundleError.objectDigestMismatch(path)
  }
}

/// Validate a bundle tree whose namespace has already been checked. The
/// layout validates first because it is the install contract and the family
/// baseline; the archive and disk image then validate in parallel because
/// they extract and authenticate disjoint private copies. Their whole-object
/// inventory hashes are produced in the same parallel evaluation, while the
/// report comparisons and inventory checks remain in contract order, so the
/// first failure identity is the serial contract's.
private func validateReleaseBundleTree(
  root: URL,
  validateRelease: (_ release: String) throws -> TrainReleaseLayoutReport,
  validateArchive: (_ archive: String) throws -> MacOSReleaseArchiveValidationReport,
  validateDiskImage: (_ image: String) throws -> MacOSReleaseDiskImageValidationReport
) throws -> TrainReleaseBundleReport {
  let releaseURL = root.appendingPathComponent(trainReleaseBundleReleaseObjectName, isDirectory: true)
  let archiveURL = root.appendingPathComponent(trainReleaseBundleArchiveObjectName, isDirectory: false)
  let diskImageURL = root.appendingPathComponent(
    trainReleaseBundleDiskImageObjectName, isDirectory: false)
  let inventoryURL = root.appendingPathComponent(
    trainReleaseBundleInventoryObjectName, isDirectory: false)
  let release = try validateRelease(releaseURL.path)
  let evidence = try parallelSourceMap(count: trainReleaseBundleInventoryObjectCount) { index in
    if index == 0 {
      return ReleaseBundleEvidence(
        release: nil,
        object: try hashReleaseBundleObject(
          releaseURL.appendingPathComponent(trainReleaseInventoryObjectName, isDirectory: false),
          name: "\(trainReleaseBundleReleaseObjectName)/\(trainReleaseInventoryObjectName)"))
    }
    if index == 1 {
      let transport = try validateArchive(archiveURL.path)
      return ReleaseBundleEvidence(
        release: transport.release,
        object: try hashReleaseBundleObject(archiveURL, name: trainReleaseBundleArchiveObjectName))
    }
    let image = try validateDiskImage(diskImageURL.path)
    return ReleaseBundleEvidence(
      release: image.release,
      object: try hashReleaseBundleObject(diskImageURL, name: trainReleaseBundleDiskImageObjectName))
  }
  guard evidence.count == trainReleaseBundleInventoryObjectCount,
    let archiveRelease = evidence[1].release,
    let diskRelease = evidence[2].release
  else { throw ParallelSourceEvaluationError.missingResult }
  guard archiveRelease == release else {
    throw TrainReleaseBundleError.artifactMismatch(trainReleaseBundleArchiveObjectName)
  }
  guard diskRelease == release else {
    throw TrainReleaseBundleError.artifactMismatch(trainReleaseBundleDiskImageObjectName)
  }

  guard regularReleaseBundleFile(inventoryURL),
    let inventoryInput = try? FileHandle(forReadingFrom: inventoryURL)
  else { throw TrainReleaseBundleError.unreadable(trainReleaseBundleInventoryObjectName) }
  defer { try? inventoryInput.close() }
  let encodedData: Data?
  do {
    encodedData = try inventoryInput.read(upToCount: trainReleaseBundleInventoryBytes + 1)
  } catch {
    throw TrainReleaseBundleError.unreadable(trainReleaseBundleInventoryObjectName)
  }
  guard let encodedData else {
    throw TrainReleaseBundleError.unreadable(trainReleaseBundleInventoryObjectName)
  }
  let inventory = try decodeTrainReleaseBundleInventory([UInt8](encodedData))
  guard inventory.train == release.train.train,
    inventory.securityVersion == release.train.securityVersion,
    inventory.systemRoot == release.train.systemRoot
  else { throw TrainReleaseBundleError.inventoryMismatch("train facts") }
  try checkBundleInventoryObject(
    inventory.releaseInventory, evidence[0].object,
    path: "\(trainReleaseBundleReleaseObjectName)/\(trainReleaseInventoryObjectName)")
  try checkBundleInventoryObject(
    inventory.archive, evidence[1].object, path: trainReleaseBundleArchiveObjectName)
  try checkBundleInventoryObject(
    inventory.diskImage, evidence[2].object, path: trainReleaseBundleDiskImageObjectName)

  return TrainReleaseBundleReport(
    release: release, archiveBytes: evidence[1].object.size,
    diskImageBytes: evidence[2].object.size, inventory: inventory)
}

/// Stage a complete release bundle. The package and recovery boot-set pair
/// authenticate end to end before the release layout is written; both macOS
/// transports then derive from that same staged layout in one atomic output
/// tree, and the TRB1 inventory binds their exact bytes before publication.
/// The bundle root must not already exist.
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
/// transports each authenticate under installation trust, the transports'
/// authenticated release reports must be the layout's report exactly, and the
/// canonical TRB1 inventory must bind the train facts plus the exact size and
/// whole-object SHA-256 of the layout inventory and both transports. Foreign,
/// missing, non-regular, mixed-release or inventory-substituted objects fail
/// closed.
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

import Foundation
import TarwinBoot
import TarwinUpdate

// The train release layout: the complete self-describing directory release
// automation ships. A train package archive, its canonical TRM1 metadata, a
// bootable recovery volume image, the matching GPT-partitioned physical
// recovery disk image and the exact signed recovery boot-set pair those images
// carry are bound together by one canonical inventory object.
// The inventory uses whole-object SHA-256 digests, so a mirror or release
// host can detect a missing, truncated, reordered or substituted artifact
// before the slower cryptographic validation starts. Artifact bytes are
// already reproducible; one authenticated input therefore produces one
// inventory byte sequence on every host.
//
// | Offset | Field |
// | --- | --- |
// | 0 | magic `54 52 4C 31` ("TRL1"), `u32` format version 2 |
// | 8 | `u8` year, month, week of the train; 5 zero bytes |
// | 16 | `u64` security version |
// | 24 | `u64` object record count, exactly 6 |
// | 32 | six object records, then a 32-byte SHA-256 trailer |
//
// Each object record is 40 bytes: `u64` object size, then the SHA-256 of the
// complete object bytes. Records are in the fixed order `train.tpk`,
// `train.trm`, `recovery.img`, `recovery-disk.img`, `recovery.tir` and
// `recovery.sig`; the layout names are part of the contract, so names are not
// repeated in the record.
// The trailer is SHA-256 of every inventory byte before it.

public let trainReleasePackageObjectName = "train.tpk"
public let trainReleaseMetadataObjectName = "train.trm"
public let trainReleaseRecoveryImageObjectName = "recovery.img"
public let trainReleaseRecoveryDiskImageObjectName = "recovery-disk.img"
public let trainReleaseRecoveryArchiveObjectName = "recovery.tir"
public let trainReleaseRecoverySignatureObjectName = "recovery.sig"
public let trainReleaseInventoryObjectName = "release.trl"

/// The artifact names of a complete release layout, in inventory record
/// order. The inventory itself is last because it is not one of the objects
/// its records describe.
public let trainReleaseLayoutObjectNames = [
  trainReleasePackageObjectName,
  trainReleaseMetadataObjectName,
  trainReleaseRecoveryImageObjectName,
  trainReleaseRecoveryDiskImageObjectName,
  trainReleaseRecoveryArchiveObjectName,
  trainReleaseRecoverySignatureObjectName,
]

public let trainReleaseInventoryHeaderBytes = 32
public let trainReleaseInventoryRecordBytes = 40
public let trainReleaseInventoryObjectCount = 6
public let trainReleaseInventoryTrailerBytes = 32

/// The first way staging or checking a release layout fails its contract.
public enum TrainReleaseLayoutError: Error, Equatable, CustomStringConvertible {
  case unreadable(String)
  case unwritable(String)
  case outputConflict(String)
  case missingObject(String)
  case unexpectedObject(String)
  case nonRegularObject(String)
  case malformedInventory(String)
  case inventoryDigestMismatch
  case objectSizeMismatch(String)
  case objectDigestMismatch(String)
  case artifactMismatch(String)

  public var description: String {
    switch self {
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .outputConflict(let path): return "release layout output exists: \(path)"
    case .missingObject(let path): return "missing release object \(path)"
    case .unexpectedObject(let path): return "unexpected release object \(path)"
    case .nonRegularObject(let path): return "release object is not a regular file \(path)"
    case .malformedInventory(let detail): return "malformed train release inventory: \(detail)"
    case .inventoryDigestMismatch: return "train release inventory digest mismatch"
    case .objectSizeMismatch(let path): return "release object size differs from its inventory: \(path)"
    case .objectDigestMismatch(let path): return "release object digest differs from its inventory: \(path)"
    case .artifactMismatch(let detail): return "release artifacts do not describe the same train: \(detail)"
    }
  }
}

/// Size and whole-object SHA-256 of one release artifact.
public struct TrainReleaseObjectInventory: Equatable {
  public var size: UInt64
  public var digest: Digest256

  public init(size: UInt64, digest: Digest256) {
    self.size = size
    self.digest = digest
  }
}

/// What a release inventory establishes. The artifact fields are in the fixed
/// order documented at the top of this file.
public struct TrainReleaseInventory: Equatable {
  public var train: TarwinTrainVersion
  public var securityVersion: UInt64
  public var package: TrainReleaseObjectInventory
  public var metadata: TrainReleaseObjectInventory
  public var recoveryImage: TrainReleaseObjectInventory
  public var recoveryDiskImage: TrainReleaseObjectInventory
  public var recoveryArchive: TrainReleaseObjectInventory
  public var recoverySignature: TrainReleaseObjectInventory

  public init(
    train: TarwinTrainVersion, securityVersion: UInt64,
    package: TrainReleaseObjectInventory, metadata: TrainReleaseObjectInventory,
    recoveryImage: TrainReleaseObjectInventory,
    recoveryDiskImage: TrainReleaseObjectInventory,
    recoveryArchive: TrainReleaseObjectInventory,
    recoverySignature: TrainReleaseObjectInventory
  ) {
    self.train = train
    self.securityVersion = securityVersion
    self.package = package
    self.metadata = metadata
    self.recoveryImage = recoveryImage
    self.recoveryDiskImage = recoveryDiskImage
    self.recoveryArchive = recoveryArchive
    self.recoverySignature = recoverySignature
  }

  public var objectsInCanonicalOrder: [TrainReleaseObjectInventory] {
    [
      package, metadata, recoveryImage, recoveryDiskImage,
      recoveryArchive, recoverySignature,
    ]
  }
}

/// What validating or staging a complete release layout established.
public struct TrainReleaseLayoutReport: Equatable {
  public var train: TrainPublicationReport
  public var bootSet: RecoveryBootSetReport
  public var inventory: TrainReleaseInventory

  public init(
    train: TrainPublicationReport, bootSet: RecoveryBootSetReport,
    inventory: TrainReleaseInventory
  ) {
    self.train = train
    self.bootSet = bootSet
    self.inventory = inventory
  }
}

private func writeInventoryWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count { bytes[offset + index] = UInt8((value >> UInt64(index * 8)) & 0xff) }
}

private func readInventoryWord(_ bytes: UnsafeRawBufferPointer, at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

private func copyInventoryDigest(_ digest: Digest256, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<32 { bytes[offset + index] = digest.byte(index) }
}

private let trainReleaseInventoryBytes =
  trainReleaseInventoryHeaderBytes
  + trainReleaseInventoryObjectCount * trainReleaseInventoryRecordBytes
  + trainReleaseInventoryTrailerBytes

/// The canonical byte encoding of a train release inventory.
public func encodeTrainReleaseInventory(_ inventory: TrainReleaseInventory) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: trainReleaseInventoryBytes)
  bytes[0] = 0x54
  bytes[1] = 0x52
  bytes[2] = 0x4c
  bytes[3] = 0x31
  writeInventoryWord(&bytes, at: 4, value: 2, count: 4)
  bytes[8] = inventory.train.year
  bytes[9] = inventory.train.month
  bytes[10] = inventory.train.week
  writeInventoryWord(&bytes, at: 16, value: inventory.securityVersion, count: 8)
  writeInventoryWord(&bytes, at: 24, value: UInt64(trainReleaseInventoryObjectCount), count: 8)
  for (index, object) in inventory.objectsInCanonicalOrder.enumerated() {
    let base = trainReleaseInventoryHeaderBytes + index * trainReleaseInventoryRecordBytes
    writeInventoryWord(&bytes, at: base, value: object.size, count: 8)
    copyInventoryDigest(object.digest, into: &bytes, at: base + 8)
  }
  var hash = SHA256()
  bytes[0..<bytes.count - trainReleaseInventoryTrailerBytes].withUnsafeBytes { hash.update($0) }
  copyInventoryDigest(hash.finish(), into: &bytes, at: bytes.count - trainReleaseInventoryTrailerBytes)
  return bytes
}

/// Parse a train release inventory, demanding exactly the canonical fixed
/// layout records and the trailing digest over every preceding byte.
public func decodeTrainReleaseInventory(_ bytes: [UInt8]) throws -> TrainReleaseInventory {
  guard bytes.count == trainReleaseInventoryBytes else {
    throw TrainReleaseLayoutError.malformedInventory("size")
  }
  let parsed = bytes.withUnsafeBytes { raw -> (UInt8, UInt8, UInt8, UInt64, UInt64) in
    guard raw[0] == 0x54, raw[1] == 0x52, raw[2] == 0x4c, raw[3] == 0x31,
      readInventoryWord(raw, at: 4, count: 4) == 2
    else { return (0, 0, 0, 0, 0) }
    return (
      raw[8], raw[9], raw[10], readInventoryWord(raw, at: 16, count: 8),
      readInventoryWord(raw, at: 24, count: 8))
  }
  guard parsed.4 == UInt64(trainReleaseInventoryObjectCount) else {
    throw TrainReleaseLayoutError.malformedInventory("object count")
  }
  for index in 11..<16 where bytes[index] != 0 {
    throw TrainReleaseLayoutError.malformedInventory("non-canonical header padding")
  }
  var hash = SHA256()
  bytes[0..<bytes.count - trainReleaseInventoryTrailerBytes].withUnsafeBytes { hash.update($0) }
  let stored = bytes.withUnsafeBytes { Digest256($0, at: bytes.count - trainReleaseInventoryTrailerBytes) }
  guard hash.finish() == stored else { throw TrainReleaseLayoutError.inventoryDigestMismatch }
  guard let train = TarwinTrainVersion(year: parsed.0, month: parsed.1, week: parsed.2) else {
    throw TrainReleaseLayoutError.malformedInventory("train version")
  }

  var objects: [TrainReleaseObjectInventory] = []
  objects.reserveCapacity(trainReleaseInventoryObjectCount)
  bytes.withUnsafeBytes { raw in
    for index in 0..<trainReleaseInventoryObjectCount {
      let base = trainReleaseInventoryHeaderBytes + index * trainReleaseInventoryRecordBytes
      objects.append(
        TrainReleaseObjectInventory(
          size: readInventoryWord(raw, at: base, count: 8),
          digest: Digest256(raw, at: base + 8)))
    }
  }
  guard objects.count == trainReleaseInventoryObjectCount else {
    throw TrainReleaseLayoutError.malformedInventory("object records")
  }
  return TrainReleaseInventory(
    train: train, securityVersion: parsed.3,
    package: objects[0], metadata: objects[1], recoveryImage: objects[2],
    recoveryDiskImage: objects[3], recoveryArchive: objects[4],
    recoverySignature: objects[5])
}

private func regularReleaseFile(_ url: URL) -> Bool {
  guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
  else { return false }
  return values.isRegularFile == true && values.isSymbolicLink != true
}

private func regularReleaseDirectory(_ url: URL) -> Bool {
  guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
  else { return false }
  return values.isDirectory == true && values.isSymbolicLink != true
}

private func releaseObjectURL(_ root: URL, _ name: String) -> URL {
  root.appendingPathComponent(name, isDirectory: false)
}

/// Hash one artifact in one streaming pass. The counted bytes are the size
/// the inventory names; metadata such as a host file's modification time is
/// never part of the layout.
private func hashReleaseObject(_ url: URL, path: String) throws -> TrainReleaseObjectInventory {
  guard regularReleaseFile(url), let handle = try? FileHandle(forReadingFrom: url)
  else { throw TrainReleaseLayoutError.unreadable(path) }
  defer { try? handle.close() }
  var hash = SHA256()
  var size: UInt64 = 0
  while true {
    let piece: Data?
    do { piece = try handle.read(upToCount: 1024 * 1024) }
    catch { throw TrainReleaseLayoutError.unreadable(path) }
    guard let piece, !piece.isEmpty else { break }
    piece.withUnsafeBytes { hash.update($0) }
    size += UInt64(piece.count)
  }
  return TrainReleaseObjectInventory(size: size, digest: hash.finish())
}

private func writeSmallReleaseObject(_ bytes: [UInt8], to url: URL, path: String) throws {
  guard FileManager.default.createFile(atPath: url.path, contents: nil),
    let output = try? FileHandle(forWritingTo: url)
  else { throw TrainReleaseLayoutError.unwritable(path) }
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
    throw TrainReleaseLayoutError.unwritable(path)
  }
}

private func measureReleaseTree(_ root: URL) throws -> [TrainReleaseObjectInventory] {
  // Every artifact is hashed on disjoint bytes. Keep the inventory order and
  // the lowest-index failure exactly sequential while using the host's
  // processors for what is otherwise six serial whole-object passes.
  try parallelSourceMap(count: trainReleaseLayoutObjectNames.count) { index in
    let name = trainReleaseLayoutObjectNames[index]
    return try hashReleaseObject(releaseObjectURL(root, name), path: name)
  }
}

private func releaseInventory(
  train: TarwinTrainVersion, securityVersion: UInt64, objects: [TrainReleaseObjectInventory]
) throws -> TrainReleaseInventory {
  guard objects.count == trainReleaseInventoryObjectCount else {
    throw TrainReleaseLayoutError.malformedInventory("object records")
  }
  return TrainReleaseInventory(
    train: train, securityVersion: securityVersion,
    package: objects[0], metadata: objects[1], recoveryImage: objects[2],
    recoveryDiskImage: objects[3], recoveryArchive: objects[4],
    recoverySignature: objects[5])
}

/// Write the complete release tree under a temporary sibling and move it
/// into place only once every artifact and the inventory are complete. The
/// package artifact is repacked from the authenticated extraction rather
/// than copied by reopening the input path after validation; because each
/// supported TPK1 format version is canonical, those are the same bytes
/// without a time-of-check/time-of-use gap.
private func stageReleaseTree(
  from extraction: URL, output: String, train: TarwinTrainVersion,
  securityVersion: UInt64, systemRoot: Digest256, packageFormat: UInt64,
  recoveryBootSet: (archive: [UInt8], signature: [UInt8])
) throws -> TrainReleaseInventory {
  let finalRoot = URL(fileURLWithPath: output, isDirectory: true)
  guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
    throw TrainReleaseLayoutError.outputConflict(output)
  }
  let parent = finalRoot.deletingLastPathComponent()
  do { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
  catch { throw TrainReleaseLayoutError.unwritable(output) }
  let staging = parent.appendingPathComponent(
    finalRoot.lastPathComponent + ".partial-" + UUID().uuidString, isDirectory: true)
  var moved = false
  defer { if !moved { try? FileManager.default.removeItem(at: staging) } }
  do { try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true) }
  catch { throw TrainReleaseLayoutError.unwritable(output) }

  let packageURL = releaseObjectURL(staging, trainReleasePackageObjectName)
  let metadataURL = releaseObjectURL(staging, trainReleaseMetadataObjectName)
  let imageURL = releaseObjectURL(staging, trainReleaseRecoveryImageObjectName)
  let diskImageURL = releaseObjectURL(staging, trainReleaseRecoveryDiskImageObjectName)
  let archiveURL = releaseObjectURL(staging, trainReleaseRecoveryArchiveObjectName)
  let signatureURL = releaseObjectURL(staging, trainReleaseRecoverySignatureObjectName)

  // Package/metadata emission and recovery-image generation write disjoint
  // artifacts from read-only authenticated input. They are the two large
  // independent halves of release staging, so they run as parallel lanes;
  // lane zero remains first in failure order exactly as the serial contract
  // reported it, and a failed staging tree is removed before it can publish.
  let lanes: [Result<Void, Error>] = parallelSourceResults(count: 2) { index in
    if index == 0 {
      _ = try packTrainPublication(
        directory: extraction.path, output: packageURL.path, formatVersion: packageFormat)
      _ = try emitTrainReleaseMetadata(package: packageURL.path, output: metadataURL.path)
    } else {
      try stageRecoveryVolumeAndDiskImages(
        from: extraction, volumeOutput: imageURL.path, diskOutput: diskImageURL.path,
        recoveryBootSet: recoveryBootSet, systemRoot: systemRoot)
    }
  }
  var firstStagingError: Error?
  for lane in lanes {
    if case .failure(let error) = lane, firstStagingError == nil { firstStagingError = error }
  }
  if let firstStagingError { throw firstStagingError }
  try writeSmallReleaseObject(
    recoveryBootSet.archive, to: archiveURL, path: trainReleaseRecoveryArchiveObjectName)
  try writeSmallReleaseObject(
    recoveryBootSet.signature, to: signatureURL, path: trainReleaseRecoverySignatureObjectName)

  let inventory = try releaseInventory(
    train: train, securityVersion: securityVersion,
    objects: try measureReleaseTree(staging))
  try writeSmallReleaseObject(
    encodeTrainReleaseInventory(inventory),
    to: releaseObjectURL(staging, trainReleaseInventoryObjectName),
    path: trainReleaseInventoryObjectName)

  guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
    throw TrainReleaseLayoutError.outputConflict(output)
  }
  guard moveAtomicTreeIntoPlace(staging: staging, final: finalRoot) else {
    throw TrainReleaseLayoutError.unwritable(output)
  }
  moved = true
  return inventory
}

/// macOS writes these metadata names when a directory is browsed or copied.
/// Release consumers never interpret them; every other foreign entry is a
/// layout violation.
private func macOSReleaseMetadata(_ name: String) -> Bool {
  name == ".DS_Store" || name.hasPrefix("._")
}

private func checkReleaseNamespace(_ root: URL) throws {
  guard regularReleaseDirectory(root),
    let names = try? FileManager.default.contentsOfDirectory(atPath: root.path)
  else { throw TrainReleaseLayoutError.unreadable(root.path) }
  var expected = Set(trainReleaseLayoutObjectNames)
  expected.insert(trainReleaseInventoryObjectName)
  var present = Set<String>()
  for name in names {
    if macOSReleaseMetadata(name) { continue }
    guard expected.contains(name) else {
      throw TrainReleaseLayoutError.unexpectedObject(name)
    }
    guard regularReleaseFile(releaseObjectURL(root, name)) else {
      throw TrainReleaseLayoutError.nonRegularObject(name)
    }
    present.insert(name)
  }
  for name in expected where !present.contains(name) {
    throw TrainReleaseLayoutError.missingObject(name)
  }
}

private func readReleaseInventory(_ root: URL) throws -> TrainReleaseInventory {
  let path = trainReleaseInventoryObjectName
  let url = releaseObjectURL(root, path)
  guard regularReleaseFile(url), let data = FileManager.default.contents(atPath: url.path)
  else { throw TrainReleaseLayoutError.unreadable(path) }
  return try decodeTrainReleaseInventory([UInt8](data))
}

private func checkReleaseObjectDigests(
  _ root: URL, inventory: TrainReleaseInventory
) throws {
  let actual = try measureReleaseTree(root)
  let expected = inventory.objectsInCanonicalOrder
  guard actual.count == expected.count, actual.count == trainReleaseLayoutObjectNames.count else {
    throw TrainReleaseLayoutError.malformedInventory("object records")
  }
  for index in 0..<actual.count {
    let name = trainReleaseLayoutObjectNames[index]
    guard actual[index].size == expected[index].size else {
      throw TrainReleaseLayoutError.objectSizeMismatch(name)
    }
    guard actual[index].digest == expected[index].digest else {
      throw TrainReleaseLayoutError.objectDigestMismatch(name)
    }
  }
}

private func readExactReleaseChunk(_ handle: FileHandle, count: Int) throws -> Data {
  var result = Data()
  while result.count < count {
    guard let piece = try handle.read(upToCount: count - result.count), !piece.isEmpty else { break }
    result.append(piece)
  }
  return result
}

/// Compare two artifacts in one streaming pass over each. Reproduction checks
/// are byte checks, not merely equal sizes or digests of separately reread
/// objects.
private func exactReleaseFileBytes(_ first: URL, _ second: URL) -> Bool {
  guard regularReleaseFile(first), regularReleaseFile(second),
    let left = try? FileHandle(forReadingFrom: first),
    let right = try? FileHandle(forReadingFrom: second)
  else { return false }
  defer {
    try? left.close()
    try? right.close()
  }
  while true {
    guard let leftPiece = try? readExactReleaseChunk(left, count: 1024 * 1024),
      let rightPiece = try? readExactReleaseChunk(right, count: 1024 * 1024),
      leftPiece.count == rightPiece.count
    else { return false }
    if leftPiece.isEmpty { return true }
    if leftPiece != rightPiece { return false }
  }
}

private enum ReleaseExactArtifactLaneResult {
  case package(TrainReleaseMetadata)
  case recoveryImages
}

/// Reproduce every deterministic artifact from the authenticated extraction
/// and compare it byte for byte with the artifact being validated. This is
/// stronger than accepting any well-formed container with the same logical
/// contents: the layout contract is the exact reproducible release artifact,
/// so a foreign FAT geometry, object order or archive spelling is rejected.
private func checkExactReleaseArtifacts(
  root: URL, extraction: URL,
  recoveryBootSet: (archive: [UInt8], signature: [UInt8]), systemRoot: Digest256
) throws -> TrainReleaseMetadata {
  let work = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: work) }
  do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) }
  catch { throw TrainReleaseLayoutError.unwritable(work.path) }

  // The package/metadata chain and the recovery-image chain read the same
  // authenticated extraction but write and validate disjoint artifacts. Run
  // those independent chains in parallel, then inspect them in the original
  // serial order so the first reported failure and the validation result are
  // unchanged while releasecheck no longer serializes two large I/O lanes.
  let lanes: [Result<ReleaseExactArtifactLaneResult, Error>] = parallelSourceResults(
    count: 2
  ) { index in
    if index == 0 {
      let package = releaseObjectURL(root, trainReleasePackageObjectName)
      guard let packageFormat = trainPackageArchiveFormatVersion(path: package.path) else {
        throw TrainReleaseLayoutError.artifactMismatch(trainReleasePackageObjectName)
      }
      let reproducedPackage = work.appendingPathComponent(trainReleasePackageObjectName)
      _ = try packTrainPublication(
        directory: extraction.path, output: reproducedPackage.path,
        formatVersion: packageFormat)
      guard exactReleaseFileBytes(reproducedPackage, package) else {
        throw TrainReleaseLayoutError.artifactMismatch(trainReleasePackageObjectName)
      }

      let metadataURL = releaseObjectURL(root, trainReleaseMetadataObjectName)
      let reproducedMetadata = work.appendingPathComponent(trainReleaseMetadataObjectName)
      let metadata = try emitTrainReleaseMetadata(
        package: reproducedPackage.path, output: reproducedMetadata.path)
      guard exactReleaseFileBytes(reproducedMetadata, metadataURL) else {
        throw TrainReleaseLayoutError.artifactMismatch(trainReleaseMetadataObjectName)
      }
      return .package(metadata)
    }

    let imagePath = releaseObjectURL(root, trainReleaseRecoveryImageObjectName).path
    try checkBootableVolumeImage(
      imagePath, against: extraction,
      recoveryArchive: recoveryBootSet.archive, recoverySignature: recoveryBootSet.signature)

    let diskImagePath = releaseObjectURL(root, trainReleaseRecoveryDiskImageObjectName).path
    guard let diskMedium = RecoveryVolumeImageFile(updatingAt: diskImagePath) else {
      throw TrainReleaseLayoutError.unreadable(trainReleaseRecoveryDiskImageObjectName)
    }
    defer { try? diskMedium.close() }
    try checkBootableDiskImage(
      medium: diskMedium, image: diskImagePath, against: extraction,
      recoveryArchive: recoveryBootSet.archive, recoverySignature: recoveryBootSet.signature,
      recoveryBootSet: recoveryBootSet, systemRoot: systemRoot)

    let reproducedImage = work.appendingPathComponent(trainReleaseRecoveryImageObjectName)
    let reproducedDiskImage = work.appendingPathComponent(trainReleaseRecoveryDiskImageObjectName)
    try stageRecoveryVolumeAndDiskImages(
      from: extraction, volumeOutput: reproducedImage.path,
      diskOutput: reproducedDiskImage.path,
      recoveryBootSet: recoveryBootSet, systemRoot: systemRoot)
    guard exactReleaseFileBytes(
      reproducedImage, releaseObjectURL(root, trainReleaseRecoveryImageObjectName))
    else { throw TrainReleaseLayoutError.artifactMismatch(trainReleaseRecoveryImageObjectName) }
    guard exactReleaseFileBytes(
      reproducedDiskImage, releaseObjectURL(root, trainReleaseRecoveryDiskImageObjectName))
    else { throw TrainReleaseLayoutError.artifactMismatch(trainReleaseRecoveryDiskImageObjectName) }
    return .recoveryImages
  }
  var firstError: Error?
  for lane in lanes {
    if case .failure(let error) = lane, firstError == nil { firstError = error }
  }
  if let firstError { throw firstError }
  guard case .success(.package(let metadata)) = lanes[0] else {
    throw ParallelSourceEvaluationError.missingResult
  }
  return metadata
}

/// Stage a complete release layout. The package and recovery boot set
/// authenticate end to end before one output byte is staged; the resulting
/// directory is self-contained for distribution and validation.
@discardableResult
public func stageTrainReleaseLayout(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, output: String,
  options: TrainPublicationValidationOptions
) throws -> TrainReleaseLayoutReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  let packageFormat = trainPackageArchiveFormatVersion(path: path) ?? trainPackageFormatVersion
  return try withValidatedTrainPackage(path: path, options: options) { extraction, report in
    let bootSet = try authenticateRecoveryBootSet(
      archive: input.archive, signature: input.signature, options: options, train: report.train)
    try requireMatchingRecoveryArchitecture(train: report, bootSet: bootSet)
    let inventory = try stageReleaseTree(
      from: extraction, output: output, train: report.train,
      securityVersion: report.securityVersion, systemRoot: report.systemRoot,
      packageFormat: packageFormat, recoveryBootSet: input)
    return TrainReleaseLayoutReport(train: report, bootSet: bootSet, inventory: inventory)
  }
}

/// Release staging with an already composed train authority and recovery
/// authentication boundary, used by tests and automation that compose trust
/// once.
@discardableResult
func stageTrainReleaseLayout(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, output: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> TrainReleaseLayoutReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  let packageFormat = trainPackageArchiveFormatVersion(path: path) ?? trainPackageFormatVersion
  return try withValidatedTrainPackage(
    path: path, authority: authority, securityFloor: securityFloor
  ) { extraction, report in
    let bootSet = try authenticateRecovery(input.archive, input.signature, report.train)
    let inventory = try stageReleaseTree(
      from: extraction, output: output, train: report.train,
      securityVersion: report.securityVersion, systemRoot: report.systemRoot,
      packageFormat: packageFormat, recoveryBootSet: input)
    return TrainReleaseLayoutReport(train: report, bootSet: bootSet, inventory: inventory)
  }
}

/// Validate a complete release layout end to end. The inventory first binds
/// every artifact's whole-object bytes, then the package and recovery pair
/// inside the layout authenticate under installation trust. Every deterministic
/// artifact is reproduced from the authenticated extraction and compared byte
/// for byte, so the exact release artifact is validated rather than merely a
/// semantically equivalent container.
@discardableResult
public func validateTrainReleaseLayout(
  release: String, options: TrainPublicationValidationOptions
) throws -> TrainReleaseLayoutReport {
  let root = URL(fileURLWithPath: release, isDirectory: true)
  try checkReleaseNamespace(root)
  let inventory = try readReleaseInventory(root)
  try checkReleaseObjectDigests(root, inventory: inventory)

  let input = try recoveryInputBytes(
    archivePath: releaseObjectURL(root, trainReleaseRecoveryArchiveObjectName).path,
    signaturePath: releaseObjectURL(root, trainReleaseRecoverySignatureObjectName).path)
  return try withValidatedTrainPackage(
    path: releaseObjectURL(root, trainReleasePackageObjectName).path, options: options
  ) { extraction, report in
    let bootSet = try authenticateRecoveryBootSet(
      archive: input.archive, signature: input.signature, options: options, train: report.train)
    try requireMatchingRecoveryArchitecture(train: report, bootSet: bootSet)
    guard report.train == inventory.train else {
      throw TrainReleaseLayoutError.artifactMismatch("train")
    }
    guard report.securityVersion == inventory.securityVersion else {
      throw TrainReleaseLayoutError.artifactMismatch("security version")
    }
    let metadata = try checkExactReleaseArtifacts(
      root: root, extraction: extraction, recoveryBootSet: input,
      systemRoot: report.systemRoot)
    guard metadata.train == report.train,
      metadata.securityVersion == report.securityVersion,
      metadata.systemRoot == report.systemRoot,
      metadata.kernelDigest == report.kernelDigest
    else { throw TrainReleaseLayoutError.artifactMismatch("metadata") }
    return TrainReleaseLayoutReport(train: report, bootSet: bootSet, inventory: inventory)
  }
}

/// Release validation with an already composed train authority and recovery
/// authentication boundary.
@discardableResult
func validateTrainReleaseLayout(
  release: String, authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> TrainReleaseLayoutReport {
  let root = URL(fileURLWithPath: release, isDirectory: true)
  try checkReleaseNamespace(root)
  let inventory = try readReleaseInventory(root)
  try checkReleaseObjectDigests(root, inventory: inventory)

  let input = try recoveryInputBytes(
    archivePath: releaseObjectURL(root, trainReleaseRecoveryArchiveObjectName).path,
    signaturePath: releaseObjectURL(root, trainReleaseRecoverySignatureObjectName).path)
  return try withValidatedTrainPackage(
    path: releaseObjectURL(root, trainReleasePackageObjectName).path,
    authority: authority, securityFloor: securityFloor
  ) { extraction, report in
    let bootSet = try authenticateRecovery(input.archive, input.signature, report.train)
    guard report.train == inventory.train else {
      throw TrainReleaseLayoutError.artifactMismatch("train")
    }
    guard report.securityVersion == inventory.securityVersion else {
      throw TrainReleaseLayoutError.artifactMismatch("security version")
    }
    let metadata = try checkExactReleaseArtifacts(
      root: root, extraction: extraction, recoveryBootSet: input,
      systemRoot: report.systemRoot)
    guard metadata.train == report.train,
      metadata.securityVersion == report.securityVersion,
      metadata.systemRoot == report.systemRoot,
      metadata.kernelDigest == report.kernelDigest
    else { throw TrainReleaseLayoutError.artifactMismatch("metadata") }
    return TrainReleaseLayoutReport(train: report, bootSet: bootSet, inventory: inventory)
  }
}

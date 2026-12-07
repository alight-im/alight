import Foundation
import TarwinBoot
import TarwinImage
import TarwinUpdate
import TarwinUpdateAuthority

// The train release metadata record (TRM1): the small canonical object
// release automation publishes beside a train package archive. A device or
// mirror learns everything an update decision needs - the train, its
// security version, the target system root, the kernel architecture, the
// kernel and system call table digests, the package's own digest and size,
// and the inventory of image editions with each edition's base root, size
// and digest - without downloading the archive. It also carries the signed
// train's update-path facts: whether the train records a kernel/system-call
// table, firmware or tarboot change, and the 52-train window section 33.4
// uses to decide whether a soft reboot can accept the handoff. The same
// archive always produces the same metadata bytes on every host and every
// run.
//
// | Offset | Field |
// | --- | --- |
// | 0 | magic `54 52 4D 31` ("TRM1"), `u32` format version 3 |
// | 8 | `u8` year, month, week of the train; kernel architecture + 1; update flags; `u8` window count; 2 zero bytes |
// | 16 | `u64` security version |
// | 24 | `u64` package bytes |
// | 32 | package digest (the archive's own trailer digest) |
// | 64 | target system root of the train |
// | 96 | kernel digest of the train |
// | 128 | system call table digest of the train |
// | 160 | `u64` edition count (1...53) |
// | 168 | 52 × (`u8` year, month, week): the signed trains ending at this one, zero filled |
// | 324 | edition records, sorted by base root bytes ascending |
//
// All multi-byte integer fields are little-endian. The architecture byte is
// 1 for aarch64, 2 for x64 and 3 for rv64. Zero is
// never valid, so a record cannot silently omit the architecture an update
// decision needs. Update flags use the train manifest's bits: bit 0 is a
// kernel or system-call-table change, bit 1 a firmware change and bit 2 a
// tarboot change; every other bit is reserved. The window count is 1...52
// and its last entry is the train itself.
//
// Each edition record is 72 bytes: base root (zero for the whole-image
// edition), `u64` image size, image SHA-256. The first record is always the
// whole-image edition's zero base root: section 29.1 makes the whole image
// the fallback whenever no delta from the inactive snapshot is published, so
// a train without it is not publishable. At most 52 nonzero delta bases
// follow, the signed-train-window bound of UP-071. The record ends with a
// 32-byte trailer: the SHA-256 of every byte before it.
//
// Emission is a cryptographic cross-check, not a copy: every manifest field
// is decoded from the signed manifests inside the verified archive, each
// manifest's claimed boot-set, signature, kernel and image digests must be
// the digests of the archived objects themselves, and the kernel architecture
// is read from the kernel images whose member digests the manifests name.
// Metadata therefore binds the signed train claims to the exact archived
// bytes. Emission never replaces validation: `tarwin-package-check`
// authenticates the signatures against enrolled roots, which metadata does
// not see.

public let trainReleaseMetadataFormatVersion: UInt64 = 3
public let trainReleaseMetadataHeaderBytes = 324
public let trainReleaseMetadataRecordBytes = 72
public let trainReleaseMetadataTrailerBytes = 32
public let trainReleaseMetadataMaximumEditions = 1 + trainPublicationMaximumDeltaEditions
/// The most bytes a canonical TRM1 document can occupy. Readers use this
/// fixed bound before allocating input storage: suffix garbage or a hostile
/// oversized file is malformed metadata, never a memory-sized input.
public let trainReleaseMetadataMaximumBytes = trainReleaseMetadataHeaderBytes
  + trainReleaseMetadataMaximumEditions * trainReleaseMetadataRecordBytes
  + trainReleaseMetadataTrailerBytes

/// The first way emitting or reading train release metadata fails its
/// contract.
public enum TrainReleaseMetadataError: Error, Equatable, CustomStringConvertible {
  case malformedMetadata(String)
  case metadataDigestMismatch
  case manifestInconsistent(String)
  case imageInconsistent(String)
  case bootSetInconsistent(String)
  case archiveUnverified(String)
  case outputConflict(String)

  public var description: String {
    switch self {
    case .malformedMetadata(let detail): return "malformed train release metadata: \(detail)"
    case .metadataDigestMismatch: return "train release metadata digest mismatch"
    case .manifestInconsistent(let detail): return "train manifests disagree with the archive: \(detail)"
    case .imageInconsistent(let detail): return "image object disagrees with its manifest: \(detail)"
    case .bootSetInconsistent(let detail): return "boot-set object disagrees with the release: \(detail)"
    case .archiveUnverified(let detail): return "archive does not verify: \(detail)"
    case .outputConflict(let path): return "metadata output exists: \(path)"
    }
  }
}

/// One image edition a release offers: the base root it updates from (zero
/// for the whole-image edition) and the exact size and SHA-256 of its image
// object.
public struct TrainReleaseEdition: Equatable {
  public var baseRoot: Digest256
  public var imageSize: UInt64
  public var imageDigest: Digest256

  public init(baseRoot: Digest256, imageSize: UInt64, imageDigest: Digest256) {
    self.baseRoot = baseRoot
    self.imageSize = imageSize
    self.imageDigest = imageDigest
  }
}

/// What a train release metadata record establishes.
public struct TrainReleaseMetadata: Equatable {
  public var train: TarwinTrainVersion
  public var securityVersion: UInt64
  public var kernelArchitecture: KernelImageArchitecture
  public var systemRoot: Digest256
  public var kernelDigest: Digest256
  public var systemCallTable: Digest256
  public var packageDigest: Digest256
  public var packageBytes: UInt64
  /// Whether the signed train records a kernel or system-call-table change
  /// from its previous train (section 29.2).
  public var kernelChanged: Bool
  /// Whether the signed train updates platform firmware (section 29.3).
  public var firmwareChanged: Bool
  /// Whether the signed train updates tarboot (section 29.3).
  public var tarbootChanged: Bool
  /// The signed trains whose boot-information blocks this train accepts
  /// (section 33.4), ending at this train.
  public var trainWindow: TrainWindow
  /// Editions in canonical order, base root bytes ascending; the whole-image
  /// edition's zero base sorts first.
  public var editions: [TrainReleaseEdition]

  public init(
    train: TarwinTrainVersion, securityVersion: UInt64,
    kernelArchitecture: KernelImageArchitecture, systemRoot: Digest256,
    kernelDigest: Digest256, systemCallTable: Digest256, packageDigest: Digest256,
    packageBytes: UInt64, kernelChanged: Bool, firmwareChanged: Bool,
    tarbootChanged: Bool, trainWindow: TrainWindow, editions: [TrainReleaseEdition]
  ) {
    self.train = train
    self.securityVersion = securityVersion
    self.kernelArchitecture = kernelArchitecture
    self.systemRoot = systemRoot
    self.kernelDigest = kernelDigest
    self.systemCallTable = systemCallTable
    self.packageDigest = packageDigest
    self.packageBytes = packageBytes
    self.kernelChanged = kernelChanged
    self.firmwareChanged = firmwareChanged
    self.tarbootChanged = tarbootChanged
    self.trainWindow = trainWindow
    self.editions = editions
  }
}

private func writeMetadataWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count { bytes[offset + index] = UInt8((value >> UInt64(index * 8)) & 0xFF) }
}

private func readMetadataWord(_ bytes: UnsafeRawBufferPointer, at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

private func copyDigest(_ digest: Digest256, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<32 { bytes[offset + index] = digest.byte(index) }
}

/// The canonical byte encoding of a train release metadata record.
public func encodeTrainReleaseMetadata(_ metadata: TrainReleaseMetadata) -> [UInt8] {
  var bytes = [UInt8](
    repeating: 0,
    count: trainReleaseMetadataHeaderBytes
      + metadata.editions.count * trainReleaseMetadataRecordBytes
      + trainReleaseMetadataTrailerBytes)
  bytes[0] = 0x54
  bytes[1] = 0x52
  bytes[2] = 0x4D
  bytes[3] = 0x31
  writeMetadataWord(&bytes, at: 4, value: trainReleaseMetadataFormatVersion, count: 4)
  bytes[8] = metadata.train.year
  bytes[9] = metadata.train.month
  bytes[10] = metadata.train.week
  switch metadata.kernelArchitecture {
  case .aarch64: bytes[11] = 1
  case .x64: bytes[11] = 2
  case .rv64: bytes[11] = 3
  }
  bytes[12] = (metadata.kernelChanged ? 1 : 0)
    | (metadata.firmwareChanged ? 2 : 0)
    | (metadata.tarbootChanged ? 4 : 0)
  bytes[13] = UInt8(metadata.trainWindow.count)
  writeMetadataWord(&bytes, at: 16, value: metadata.securityVersion, count: 8)
  writeMetadataWord(&bytes, at: 24, value: metadata.packageBytes, count: 8)
  copyDigest(metadata.packageDigest, into: &bytes, at: 32)
  copyDigest(metadata.systemRoot, into: &bytes, at: 64)
  copyDigest(metadata.kernelDigest, into: &bytes, at: 96)
  copyDigest(metadata.systemCallTable, into: &bytes, at: 128)
  writeMetadataWord(&bytes, at: 160, value: UInt64(metadata.editions.count), count: 8)
  for index in 0..<metadata.trainWindow.count {
    let train = metadata.trainWindow[index]
    let offset = 168 + index * 3
    bytes[offset] = train.year
    bytes[offset + 1] = train.month
    bytes[offset + 2] = train.week
  }
  for (editionIndex, edition) in metadata.editions.enumerated() {
    let base = trainReleaseMetadataHeaderBytes + editionIndex * trainReleaseMetadataRecordBytes
    copyDigest(edition.baseRoot, into: &bytes, at: base)
    writeMetadataWord(&bytes, at: base + 32, value: edition.imageSize, count: 8)
    copyDigest(edition.imageDigest, into: &bytes, at: base + 40)
  }
  var hash = SHA256()
  bytes[0..<bytes.count - trainReleaseMetadataTrailerBytes].withUnsafeBytes { hash.update($0) }
  let trailer = hash.finish()
  copyDigest(trailer, into: &bytes, at: bytes.count - trainReleaseMetadataTrailerBytes)
  return bytes
}

/// Parse a train release metadata record, demanding the canonical form:
/// exact size, bounded edition count, base roots in ascending order and the
/// trailing digest over every preceding byte.
public func decodeTrainReleaseMetadata(_ bytes: [UInt8]) throws -> TrainReleaseMetadata {
  guard bytes.count >= trainReleaseMetadataHeaderBytes + trainReleaseMetadataTrailerBytes
  else { throw TrainReleaseMetadataError.malformedMetadata("short record") }
  let parsed = bytes.withUnsafeBytes { raw -> (
    UInt64, UInt8, UInt8, UInt8, UInt64, UInt8, UInt8, UInt8
  ) in
    guard raw[0] == 0x54, raw[1] == 0x52, raw[2] == 0x4D, raw[3] == 0x31,
      readMetadataWord(raw, at: 4, count: 4) == trainReleaseMetadataFormatVersion
    else { return (0, 0, 0, 0, 0, 0, 0, 0) }
    return (
      readMetadataWord(raw, at: 160, count: 8), raw[8], raw[9], raw[10],
      readMetadataWord(raw, at: 16, count: 8), raw[11], raw[12], raw[13])
  }
  guard parsed.0 >= 1, parsed.0 <= UInt64(trainReleaseMetadataMaximumEditions) else {
    throw TrainReleaseMetadataError.malformedMetadata("header")
  }
  for index in 14..<16 where bytes[index] != 0 {
    throw TrainReleaseMetadataError.malformedMetadata("non-canonical header padding")
  }
  let updateFlags = parsed.6
  guard updateFlags & 0xf8 == 0 else {
    throw TrainReleaseMetadataError.malformedMetadata("reserved update flags")
  }
  let windowCount = Int(parsed.7)
  guard windowCount >= 1, windowCount <= TrainWindow.capacity else {
    throw TrainReleaseMetadataError.malformedMetadata("train window count")
  }
  let count = Int(parsed.0)
  let expected = trainReleaseMetadataHeaderBytes + count * trainReleaseMetadataRecordBytes
    + trainReleaseMetadataTrailerBytes
  guard bytes.count == expected else {
    throw TrainReleaseMetadataError.malformedMetadata("size")
  }
  var hash = SHA256()
  bytes[0..<bytes.count - trainReleaseMetadataTrailerBytes].withUnsafeBytes { hash.update($0) }
  let trailer = hash.finish()
  let stored = bytes.withUnsafeBytes { Digest256($0, at: bytes.count - trainReleaseMetadataTrailerBytes) }
  guard trailer == stored else { throw TrainReleaseMetadataError.metadataDigestMismatch }
  guard let train = TarwinTrainVersion(year: parsed.1, month: parsed.2, week: parsed.3) else {
    throw TrainReleaseMetadataError.malformedMetadata("train version")
  }
  var history: [TarwinTrainVersion] = []
  history.reserveCapacity(windowCount)
  for index in 0..<TrainWindow.capacity {
    let offset = 168 + index * 3
    let year = bytes[offset]
    let month = bytes[offset + 1]
    let week = bytes[offset + 2]
    if index < windowCount {
      guard let windowTrain = TarwinTrainVersion(year: year, month: month, week: week) else {
        throw TrainReleaseMetadataError.malformedMetadata("train window version")
      }
      history.append(windowTrain)
    } else if year != 0 || month != 0 || week != 0 {
      throw TrainReleaseMetadataError.malformedMetadata("non-canonical train window padding")
    }
  }
  let trainWindow = history.withUnsafeBufferPointer { TrainWindow(history: $0) }
  guard let trainWindow, trainWindow.current == train else {
    throw TrainReleaseMetadataError.malformedMetadata("train window")
  }
  let kernelChanged = updateFlags & 1 != 0
  guard trainWindow.count != 1 || kernelChanged else {
    throw TrainReleaseMetadataError.malformedMetadata("first train cannot be kernel unchanged")
  }
  let kernelArchitecture: KernelImageArchitecture
  switch parsed.5 {
  case 1: kernelArchitecture = .aarch64
  case 2: kernelArchitecture = .x64
  case 3: kernelArchitecture = .rv64
  default: throw TrainReleaseMetadataError.malformedMetadata("kernel architecture")
  }

  var editions: [TrainReleaseEdition] = []
  editions.reserveCapacity(count)
  bytes.withUnsafeBytes { raw in
    for index in 0..<count {
      let base = trainReleaseMetadataHeaderBytes + index * trainReleaseMetadataRecordBytes
      editions.append(
        TrainReleaseEdition(
          baseRoot: Digest256(raw, at: base),
          imageSize: readMetadataWord(raw, at: base + 32, count: 8),
          imageDigest: Digest256(raw, at: base + 40)))
    }
  }
  guard let whole = editions.first, whole.baseRoot.isZero else {
    throw TrainReleaseMetadataError.malformedMetadata("missing whole-image edition")
  }
  for index in 1..<editions.count {
    let before = (0..<32).map { editions[index - 1].baseRoot.byte($0) }
    let after = (0..<32).map { editions[index].baseRoot.byte($0) }
    guard before.lexicographicallyPrecedes(after) else {
      throw TrainReleaseMetadataError.malformedMetadata("non-canonical ordering")
    }
  }
  return TrainReleaseMetadata(
    train: train, securityVersion: parsed.4, kernelArchitecture: kernelArchitecture,
    systemRoot: bytes.withUnsafeBytes { Digest256($0, at: 64) },
    kernelDigest: bytes.withUnsafeBytes { Digest256($0, at: 96) },
    systemCallTable: bytes.withUnsafeBytes { Digest256($0, at: 128) },
    packageDigest: bytes.withUnsafeBytes { Digest256($0, at: 32) },
    packageBytes: bytes.withUnsafeBytes { readMetadataWord($0, at: 24, count: 8) },
    kernelChanged: kernelChanged, firmwareChanged: updateFlags & 2 != 0,
    tarbootChanged: updateFlags & 4 != 0, trainWindow: trainWindow,
    editions: editions)
}

/// Read one metadata object without allowing its host file size to determine
/// allocation. TRM1 is a small discovery document; its byte count must never
/// decide how much memory validation allocates.
private func readBoundedTrainReleaseMetadata(path: String) throws -> [UInt8] {
  try readBoundedSmallObject(
    path: path, maximumBytes: trainReleaseMetadataMaximumBytes,
    unreadable: { TrainReleaseMetadataError.malformedMetadata("unreadable: \($0)") },
    oversized: { TrainReleaseMetadataError.malformedMetadata("size") })
}

/// Verify a train release metadata object is well formed and authentic to
/// its own bytes, returning what it establishes.
public func verifyTrainReleaseMetadata(path: String) throws -> TrainReleaseMetadata {
  try decodeTrainReleaseMetadata(readBoundedTrainReleaseMetadata(path: path))
}

private func readArchiveObject(
  _ handle: FileHandle, path: String, dataStart: UInt64, entry: TrainPackageEntry
) throws -> [UInt8] {
  do { try handle.seek(toOffset: dataStart + entry.dataOffset) } catch {
    throw TrainReleaseMetadataError.archiveUnverified(path)
  }
  var result = Data()
  while UInt64(result.count) < entry.size {
    let amount = min(UInt64(1024 * 1024), entry.size - UInt64(result.count))
    guard let piece = try handle.read(upToCount: Int(amount)), !piece.isEmpty else {
      throw TrainReleaseMetadataError.archiveUnverified(path)
    }
    result.append(piece)
  }
  return [UInt8](result)
}

/// One slot's objects inside an edition of the archive.
private struct ArchiveSlotEditionObjects {
  var manifest: TrainPackageEntry
  var signature: TrainPackageEntry
  var image: TrainPackageEntry
}

/// One edition's slot pairs inside the archive. Metadata names one image
/// digest for an edition, so both slots must prove they carry that same
/// image rather than slot A speaking for an unchecked slot B.
private struct ArchiveEdition {
  var prefix: String
  var baseRoot: Digest256
  var a: ArchiveSlotEditionObjects
  var b: ArchiveSlotEditionObjects
}

/// The root boot-set objects every edition's slot manifests name. Both
/// slots are complete input to emission: release metadata itself names the
/// kernel architecture because an update decision is architecture-specific
/// before any object is downloaded.
private struct ArchiveBootObjects {
  var archiveA: TrainPackageEntry
  var signatureA: TrainPackageEntry
  var archiveB: TrainPackageEntry
  var signatureB: TrainPackageEntry
}

private func entriesByPath(
  _ contents: TrainPackageContents
) -> [String: TrainPackageEntry] {
  var byPath: [String: TrainPackageEntry] = [:]
  for entry in contents.entries { byPath[entry.path] = entry }
  return byPath
}

private func findBootObjects(
  _ contents: TrainPackageContents
) throws -> ArchiveBootObjects {
  let byPath = entriesByPath(contents)
  guard let archiveA = byPath["BOOT-A.TIR"], let signatureA = byPath["BOOT-A.SIG"],
    let archiveB = byPath["BOOT-B.TIR"], let signatureB = byPath["BOOT-B.SIG"]
  else { throw TrainReleaseMetadataError.bootSetInconsistent("root slot objects are missing") }
  return ArchiveBootObjects(
    archiveA: archiveA, signatureA: signatureA, archiveB: archiveB, signatureB: signatureB)
}

private func findEditions(
  _ contents: TrainPackageContents
) throws -> [ArchiveEdition] {
  let byPath = entriesByPath(contents)

  func objects(prefix: String) throws -> (ArchiveSlotEditionObjects, ArchiveSlotEditionObjects) {
    guard let manifestA = byPath[prefix + "TRAIN-A.MAN"],
      let signatureA = byPath[prefix + "TRAIN-A.SIG"],
      let imageA = byPath[prefix + "IMAGE-A.TDL"],
      let manifestB = byPath[prefix + "TRAIN-B.MAN"],
      let signatureB = byPath[prefix + "TRAIN-B.SIG"],
      let imageB = byPath[prefix + "IMAGE-B.TDL"]
    else {
      throw TrainReleaseMetadataError.manifestInconsistent(prefix + "edition objects are missing")
    }
    return (
      ArchiveSlotEditionObjects(manifest: manifestA, signature: signatureA, image: imageA),
      ArchiveSlotEditionObjects(manifest: manifestB, signature: signatureB, image: imageB)
    )
  }

  let rootObjects = try objects(prefix: "")
  var editions = [
    ArchiveEdition(prefix: "", baseRoot: .zero, a: rootObjects.0, b: rootObjects.1)
  ]
  var editionNames: [String] = []
  for entry in contents.entries {
    guard entry.path.hasPrefix("FROM-") else { continue }
    guard let slash = entry.path.firstIndex(of: "/") else {
      throw TrainReleaseMetadataError.manifestInconsistent(entry.path + " is not in an edition")
    }
    let name = String(entry.path[entry.path.startIndex..<slash])
    if !editionNames.contains(name) { editionNames.append(name) }
  }
  for name in editionNames {
    guard let base = digestFromHex(String(name.dropFirst(5))) else {
      throw TrainReleaseMetadataError.manifestInconsistent(name + " does not name a base root")
    }
    guard !base.isZero else {
      throw TrainReleaseMetadataError.manifestInconsistent(
        name + " names the whole-image base as a delta edition")
    }
    let editionObjects = try objects(prefix: name + "/")
    editions.append(
      ArchiveEdition(
        prefix: name + "/", baseRoot: base, a: editionObjects.0, b: editionObjects.1))
  }
  guard editions.count <= trainReleaseMetadataMaximumEditions else {
    throw TrainReleaseMetadataError.manifestInconsistent(
      "archive carries \(editions.count - 1) delta editions, more than the signed train window's 52")
  }
  return editions
}

/// Decode and cross-check one slot's manifest against the exact archived
/// boot-set pair and image objects of that slot. Signer authentication is a
/// separate trust operation; emission's contract here is structural and
/// cryptographic binding to the bytes the verified archive carries.
private func checkedSlotManifest(
  editionPrefix: String, slot: BootSlot, objects: ArchiveSlotEditionObjects,
  bootArchive: TrainPackageEntry, bootSignature: TrainPackageEntry,
  kernelDigest: Digest256, objectBytes: (TrainPackageEntry) throws -> [UInt8]
) throws -> TrainManifest {
  let letter = slot == .a ? "A" : "B"
  let manifestPath = editionPrefix + "TRAIN-\(letter).MAN"
  let signaturePath = editionPrefix + "TRAIN-\(letter).SIG"
  guard objects.signature.size > 0,
    objects.signature.size <= UInt64(trainSignatureCapacity)
  else { throw TrainReleaseMetadataError.manifestInconsistent(signaturePath) }
  guard UInt64(trainManifestBytes) == objects.manifest.size,
    let manifest = try objectBytes(objects.manifest).withUnsafeBytes({
      TrainManifest(decoding: $0)
    })
  else { throw TrainReleaseMetadataError.manifestInconsistent(manifestPath) }
  guard manifest.slot == slot else {
    throw TrainReleaseMetadataError.manifestInconsistent(manifestPath + ": slot")
  }
  guard manifest.bootSetSize == bootArchive.size,
    bootArchive.digest == manifest.bootSetDigest,
    manifest.bootSetSignatureSize == bootSignature.size,
    bootSignature.digest == manifest.bootSetSignatureDigest
  else {
    throw TrainReleaseMetadataError.bootSetInconsistent(editionPrefix + "BOOT-\(letter) objects")
  }
  guard manifest.kernelDigest == kernelDigest else {
    throw TrainReleaseMetadataError.bootSetInconsistent(editionPrefix + "kernel digest")
  }
  guard manifest.deltaSize == objects.image.size,
    manifest.deltaDigest == objects.image.digest
  else {
    throw TrainReleaseMetadataError.imageInconsistent(editionPrefix + "IMAGE-\(letter).TDL")
  }
  return manifest
}

private func manifestsDescribeOneTrain(_ a: TrainManifest, _ b: TrainManifest) -> Bool {
  a.train == b.train && a.window == b.window
    && a.securityVersion == b.securityVersion
    && a.kernelDigest == b.kernelDigest
    && a.systemCallTable == b.systemCallTable
    && a.baseRoot == b.baseRoot
    && a.targetRoot == b.targetRoot
    && a.deltaSize == b.deltaSize
    && a.deltaDigest == b.deltaDigest
    && a.kernelChanged == b.kernelChanged
    && a.firmwareChanged == b.firmwareChanged
    && a.tarbootChanged == b.tarbootChanged
}

/// Derive the release metadata of a verified train package archive. Manifest
/// fields come from the signed manifests inside the archive, cross-checked
/// against the archived boot-set, signature and image objects they name in
/// both slots; the kernel architecture comes from the kernel images whose
/// member digests the manifests name, and every edition must carry one train.
/// Every byte array `objectBytes` returns is itself checked against the entry's
/// indexed size and digest before derivation consumes it. Anything less is not
/// release metadata and emission refuses it.
public func deriveTrainReleaseMetadata(
  contents: TrainPackageContents, objectBytes: (TrainPackageEntry) throws -> [UInt8]
) throws -> TrainReleaseMetadata {
  // Verification establishes what the archive contained during its streaming
  // pass, but metadata derivation necessarily reopens objects of that mutable
  // host file. Re-prove every returned object's exact indexed identity in the
  // same boundary that consumes it; otherwise a replaced boot set or manifest
  // could carry facts the verified bytes never contained.
  func checkedObjectBytes(_ entry: TrainPackageEntry) throws -> [UInt8] {
    let bytes = try objectBytes(entry)
    guard UInt64(bytes.count) == entry.size,
      bytes.withUnsafeBytes({ SHA256.hash($0) }) == entry.digest
    else { throw TrainReleaseMetadataError.archiveUnverified(entry.path) }
    return bytes
  }

  let editions = try findEditions(contents)
  let bootObjects = try findBootObjects(contents)
  let bootA = try checkedObjectBytes(bootObjects.archiveA)
  let bootB = try checkedObjectBytes(bootObjects.archiveB)
  guard let architectureA = bootSetArtifactArchitecture(bootA),
    let architectureB = bootSetArtifactArchitecture(bootB)
  else { throw TrainReleaseMetadataError.bootSetInconsistent("kernel architecture is unknown") }
  guard architectureA == architectureB else {
    throw TrainReleaseMetadataError.bootSetInconsistent("A and B kernel architectures differ")
  }
  guard let kernelDigestA = bootA.withUnsafeBytes({ kernelImageDigest(ofBootSet: $0) }),
    let kernelDigestB = bootB.withUnsafeBytes({ kernelImageDigest(ofBootSet: $0) })
  else { throw TrainReleaseMetadataError.bootSetInconsistent("kernel member is unreadable") }
  guard kernelDigestA == kernelDigestB else {
    throw TrainReleaseMetadataError.bootSetInconsistent("A and B kernel digests differ")
  }
  var releaseEditions: [TrainReleaseEdition] = []
  var header: TrainManifest?
  for edition in editions {
    let manifestA = try checkedSlotManifest(
      editionPrefix: edition.prefix, slot: .a, objects: edition.a,
      bootArchive: bootObjects.archiveA, bootSignature: bootObjects.signatureA,
      kernelDigest: kernelDigestA, objectBytes: checkedObjectBytes)
    let manifestB = try checkedSlotManifest(
      editionPrefix: edition.prefix, slot: .b, objects: edition.b,
      bootArchive: bootObjects.archiveB, bootSignature: bootObjects.signatureB,
      kernelDigest: kernelDigestB, objectBytes: checkedObjectBytes)
    guard manifestA.train == contents.train, manifestB.train == contents.train,
      manifestA.securityVersion == contents.securityVersion,
      manifestB.securityVersion == contents.securityVersion,
      manifestA.targetRoot == contents.systemRoot,
      manifestB.targetRoot == contents.systemRoot
    else {
      throw TrainReleaseMetadataError.manifestInconsistent(edition.prefix + "is not the archive's train")
    }
    guard manifestA.baseRoot == edition.baseRoot, manifestB.baseRoot == edition.baseRoot else {
      throw TrainReleaseMetadataError.manifestInconsistent(edition.prefix + "base root")
    }
    guard manifestsDescribeOneTrain(manifestA, manifestB) else {
      throw TrainReleaseMetadataError.manifestInconsistent(edition.prefix + "TRAIN: slots differ")
    }
    if let established = header {
      guard manifestA.kernelDigest == established.kernelDigest,
        manifestA.systemCallTable == established.systemCallTable,
        manifestA.window == established.window,
        manifestA.kernelChanged == established.kernelChanged,
        manifestA.firmwareChanged == established.firmwareChanged,
        manifestA.tarbootChanged == established.tarbootChanged
      else {
        throw TrainReleaseMetadataError.manifestInconsistent(
          edition.prefix + "kernel, calls or update facts differ")
      }
    } else {
      header = manifestA
    }
    releaseEditions.append(
      TrainReleaseEdition(
        baseRoot: edition.baseRoot, imageSize: edition.a.image.size,
        imageDigest: edition.a.image.digest))
  }
  guard let root = header else {
    throw TrainReleaseMetadataError.manifestInconsistent("no editions")
  }
  releaseEditions.sort { left, right in
    (0..<32).map { left.baseRoot.byte($0) }.lexicographicallyPrecedes(
      (0..<32).map { right.baseRoot.byte($0) })
  }
  return TrainReleaseMetadata(
    train: contents.train, securityVersion: contents.securityVersion,
    kernelArchitecture: architectureA,
    systemRoot: contents.systemRoot, kernelDigest: root.kernelDigest,
    systemCallTable: root.systemCallTable, packageDigest: contents.packageDigest,
    packageBytes: contents.packageBytes, kernelChanged: root.kernelChanged,
    firmwareChanged: root.firmwareChanged, tarbootChanged: root.tarbootChanged,
    trainWindow: root.window, editions: releaseEditions)
}

/// Verify a train package archive end to end, derive its release metadata
/// and write the canonical record. Verification is part of emission: the
/// metadata of an archive whose bytes do not verify is never written. The
/// output must not exist; the record is synchronized below a temporary
/// sibling and moved into place only when complete.
@discardableResult
public func emitTrainReleaseMetadata(package: String, output: String) throws -> TrainReleaseMetadata {
  let contents: TrainPackageContents
  do { contents = try verifyTrainPackage(path: package) } catch let error as TrainPackageArchiveError {
    throw TrainReleaseMetadataError.archiveUnverified(error.description)
  }
  guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: package)) else {
    throw TrainReleaseMetadataError.archiveUnverified(package)
  }
  defer { try? handle.close() }
  let dataStart = UInt64(trainPackageHeaderBytes + contents.entries.count * trainPackageRecordBytes)
  let metadata = try deriveTrainReleaseMetadata(contents: contents) { entry in
    try readArchiveObject(handle, path: package, dataStart: dataStart, entry: entry)
  }
  let encoded = encodeTrainReleaseMetadata(metadata)
  var atomicOutput: AtomicFileOutput
  do { atomicOutput = try openAtomicFileOutput(output) }
  catch AtomicOutputError.conflict { throw TrainReleaseMetadataError.outputConflict(output) }
  catch { throw TrainReleaseMetadataError.malformedMetadata("cannot write \(output)") }
  var finished = false
  defer { if !finished { atomicOutput.abandon() } }
  do {
    try atomicOutput.handle.write(contentsOf: Data(encoded))
    try atomicOutput.finish()
    finished = true
  } catch {
    throw TrainReleaseMetadataError.malformedMetadata("cannot write \(output)")
  }
  return metadata
}

/// Check a metadata record against a package archive byte for byte: the
/// archive verifies, its freshly derived metadata is encoded, and the bytes
/// must equal the record's exactly. This is the reproduction check release
/// automation runs before serving a pair.
public func checkTrainReleaseMetadata(metadata metadataPath: String, package: String) throws
  -> TrainReleaseMetadata
{
  let reproduced = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).path
  defer { try? FileManager.default.removeItem(atPath: reproduced) }
  let derived = try emitTrainReleaseMetadata(package: package, output: reproduced)
  let expected = Data(try readBoundedTrainReleaseMetadata(path: metadataPath))
  guard let actual = FileManager.default.contents(atPath: reproduced), expected == actual
  else { throw TrainReleaseMetadataError.metadataDigestMismatch }
  return derived
}

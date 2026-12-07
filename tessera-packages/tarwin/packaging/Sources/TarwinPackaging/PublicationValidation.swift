import Foundation
import Tarboot
import TarwinBoot
import TarwinImage
import TarwinUpdate
import TarwinUpdateAuthority

/// The most delta base editions one published train may carry. UP-071 bounds
/// publication input to the 52 delta bases of the signed train window; the
/// whole-image edition is separate and always present.
public let trainPublicationMaximumDeltaEditions = 52

/// The first way a published train directory fails the release packaging
/// contract. Validation stops at the first violation: bytes after it are not
/// packaging evidence either way.
public enum TrainPublicationValidationError: Error, Equatable, CustomStringConvertible {
  case unreadable(String)
  case missingObject(String)
  case incompleteObject(String)
  case foreignObject(String)
  case nonRegularObject(String)
  case malformedEditionDirectory(String)
  case tooManyDeltaEditions(Int)
  case malformedManifest(String)
  case manifestSignature(String)
  case bootSetAuthentication(BootSlot)
  case kernelSignature(BootSlot)
  case bootSetArtifact(String)
  case bootSetMismatch(String)
  case manifestMismatch(String)
  case invalidDelta(String)
  case imageMismatch(String)
  case invalidOptions(String)
  /// The object evidence validation established cannot form one canonical
  /// tree transcript. This is an internal consistency failure or a byte-count
  /// overflow, never a reason to weaken the namespace contract.
  case evidenceInconsistent(String)

  public var description: String {
    switch self {
    case .unreadable(let path): return "cannot read \(path)"
    case .missingObject(let path): return "missing publication object \(path)"
    case .incompleteObject(let path): return "incomplete publication object \(path)"
    case .foreignObject(let path): return "foreign publication object \(path)"
    case .nonRegularObject(let path): return "publication object is not a regular file \(path)"
    case .malformedEditionDirectory(let path): return "malformed edition directory \(path)"
    case .tooManyDeltaEditions(let count):
      return "publication carries \(count) delta editions, more than the signed train window's 52"
    case .malformedManifest(let path): return "malformed train manifest \(path)"
    case .manifestSignature(let path): return "train manifest signature does not verify: \(path)"
    case .bootSetAuthentication(let slot):
      return "boot set for slot \(slot == .a ? "A" : "B") does not authenticate"
    case .kernelSignature(let slot):
      return "kernel image for slot \(slot == .a ? "A" : "B") is not signed by the boot set signer"
    case .bootSetArtifact(let detail): return "boot-set artifact does not verify: \(detail)"
    case .bootSetMismatch(let detail): return "boot sets disagree: \(detail)"
    case .manifestMismatch(let detail): return "manifest mismatch: \(detail)"
    case .invalidDelta(let detail): return "invalid system image stream: \(detail)"
    case .imageMismatch(let detail): return "slot image objects differ: \(detail)"
    case .invalidOptions(let detail): return "invalid validation options: \(detail)"
    case .evidenceInconsistent(let detail): return "publication evidence is inconsistent: \(detail)"
    }
  }
}

/// The canonical object-tree binding established while a publication was
/// validated. `bytes` is the aggregate size of every regular publication
/// object. `digest` commits to the sorted path, size and whole-object SHA-256
/// of each object in one framed transcript; large image digests come from the
/// same streaming pass that proves the slots byte-identical, while small
/// objects are digests of the exact bytes already read for authentication.
/// Constructing evidence therefore never reopens a mutable publication object.
public struct TrainPublicationTreeEvidence: Equatable, Sendable {
  public var bytes: UInt64
  public var digest: Digest256

  public init(bytes: UInt64, digest: Digest256) {
    self.bytes = bytes
    self.digest = digest
  }
}

/// What validating a publication established.
public struct TrainPublicationReport: Equatable {
  public var train: TarwinTrainVersion
  public var systemRoot: Digest256
  public var securityVersion: UInt64
  public var kernelDigest: Digest256
  public var wholeImageBytes: UInt64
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
  /// The base roots of validated delta editions, in directory-name order.
  public var deltaBases: [Digest256]
  /// The kernel architecture both slot artifacts verified as, when artifact
  /// validation was part of this proof. The authority-only test seam leaves
  /// this nil; production publication validation always establishes it.
  public var kernelArchitecture: KernelImageArchitecture?
  /// Canonical evidence of the exact object tree validation authenticated.
  /// Reports constructed by outside callers rather than returned by validation
  /// may leave this nil; publication-evidence construction refuses those
  /// reports rather than reopening objects to recreate the binding.
  public var tree: TrainPublicationTreeEvidence?
  /// Whole-object evidence of the canonical TPK1 archive whose verified
  /// extraction produced this report. Direct publication-directory validation
  /// leaves this nil; package-consuming operations use it to prove that one
  /// exact artifact container, not merely one extracted object tree, ran
  /// through a release evidence population.
  public var package: TrainValidationSubjectEvidence?

  public init(
    train: TarwinTrainVersion, systemRoot: Digest256, securityVersion: UInt64,
    kernelDigest: Digest256, wholeImageBytes: UInt64, kernelChanged: Bool,
    firmwareChanged: Bool, tarbootChanged: Bool, trainWindow: TrainWindow,
    deltaBases: [Digest256], kernelArchitecture: KernelImageArchitecture? = nil,
    tree: TrainPublicationTreeEvidence? = nil,
    package: TrainValidationSubjectEvidence? = nil
  ) {
    self.train = train
    self.systemRoot = systemRoot
    self.securityVersion = securityVersion
    self.kernelDigest = kernelDigest
    self.wholeImageBytes = wholeImageBytes
    self.kernelChanged = kernelChanged
    self.firmwareChanged = firmwareChanged
    self.tarbootChanged = tarbootChanged
    self.trainWindow = trainWindow
    self.deltaBases = deltaBases
    self.kernelArchitecture = kernelArchitecture
    self.tree = tree
    self.package = package
  }
}

/// The cryptographic boundary the production validator composes from the
/// platform train authority. Tests substitute a fixture authority, keeping the
/// packaging layout checks independent of fixture key generation.
protocol TrainPackageAuthority {
  func authenticateBootSet(
    archive: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> BootSetClaims?
  func manifestAuthentic(
    manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool
  func kernelImageSigned(
    kernel: UnsafeRawBufferPointer, archive: UnsafeRawBufferPointer,
    signature: UnsafeRawBufferPointer
  ) -> Bool
}

private func slotLetter(_ slot: BootSlot) -> String { slot == .a ? "A" : "B" }

private func publicationError(_ error: TrainPublicationValidationError) -> TrainPublicationValidationError {
  error
}

private func fileURL(_ root: URL, _ path: String) -> URL {
  var url = root
  for component in path.split(separator: "/") { url.appendPathComponent(String(component)) }
  return url
}

private func requireObject(_ root: URL, _ path: String) throws {
  let url = fileURL(root, path)
  guard FileManager.default.fileExists(atPath: url.path) else {
    throw publicationError(.missingObject(path))
  }
  guard objectSize(url.path) != nil else { throw publicationError(.unreadable(path)) }
}

private func readObject(
  _ root: URL, _ path: String,
  maximumBytes: Int? = nil, oversized: TrainPublicationValidationError? = nil
) throws -> [UInt8] {
  let url = fileURL(root, path)
  try requireObject(root, path)
  if let maximumBytes {
    return try readBoundedSmallObject(
      path: url.path, maximumBytes: maximumBytes,
      unreadable: { _ in publicationError(.unreadable(path)) },
      oversized: { oversized ?? publicationError(.unreadable(path)) })
  }
  guard let data = FileManager.default.contents(atPath: url.path) else {
    throw publicationError(.unreadable(path))
  }
  return [UInt8](data)
}

private func sha256(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func publicationTreeWord(_ hash: inout SHA256, _ value: UInt64) {
  var frame = [UInt8](repeating: 0, count: 8)
  for index in 0..<8 { frame[index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
  frame.withUnsafeBytes { hash.update($0) }
}

private func publicationTreeBytes(_ hash: inout SHA256, _ bytes: [UInt8]) {
  bytes.withUnsafeBytes { hash.update($0) }
}

private func publicationTreeDigest(_ hash: inout SHA256, _ digest: Digest256) {
  var bytes = [UInt8](repeating: 0, count: 32)
  for index in 0..<32 { bytes[index] = digest.byte(index) }
  publicationTreeBytes(&hash, bytes)
}

/// Digests established by validation itself, keyed by canonical publication
/// object path. No file is opened again to construct the transcript: small
/// objects are already exact bytes in memory, and a slot image pair's one
/// digest is the digest of the byte-identical streaming comparison.
private struct PublicationTreeRecorder {
  private struct ObjectEvidence {
    var size: UInt64
    var digest: Digest256
  }

  private var objects: [String: ObjectEvidence] = [:]

  mutating func record(path: String, size: UInt64, digest: Digest256) throws {
    guard objects[path] == nil else {
      throw TrainPublicationValidationError.evidenceInconsistent("duplicate object \(path)")
    }
    objects[path] = ObjectEvidence(size: size, digest: digest)
  }

  mutating func record(path: String, bytes: [UInt8]) throws {
    try record(path: path, size: UInt64(bytes.count), digest: sha256(bytes))
  }

  func finish(expectedObjects: Int) throws -> TrainPublicationTreeEvidence {
    guard objects.count == expectedObjects else {
      throw TrainPublicationValidationError.evidenceInconsistent(
        "object population \(objects.count) is not \(expectedObjects)")
    }
    let ordered = objects.keys.sorted {
      Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8))
    }
    var hash = SHA256()
    publicationTreeBytes(&hash, Array("TPK1-publication-tree\0".utf8))
    publicationTreeWord(&hash, UInt64(ordered.count))
    var total: UInt64 = 0
    for path in ordered {
      guard let object = objects[path] else {
        throw TrainPublicationValidationError.evidenceInconsistent("missing object \(path)")
      }
      let pathBytes = Array(path.utf8)
      publicationTreeWord(&hash, UInt64(pathBytes.count))
      publicationTreeBytes(&hash, pathBytes)
      publicationTreeWord(&hash, object.size)
      publicationTreeDigest(&hash, object.digest)
      let added = total.addingReportingOverflow(object.size)
      guard !added.overflow else {
        throw TrainPublicationValidationError.evidenceInconsistent("object byte count overflows")
      }
      total = added.partialValue
    }
    return TrainPublicationTreeEvidence(bytes: total, digest: hash.finish())
  }
}

private func digestHex(_ digest: Digest256) -> String {
  var text = ""
  for index in 0..<32 {
    let byte = digest.byte(index)
    for nibble in [byte >> 4, byte & 15] {
      text.unicodeScalars.append(Unicode.Scalar(nibble < 10 ? 0x30 + nibble : 0x57 + nibble))
    }
  }
  return text
}

func digestFromHex(_ text: String) -> Digest256? {
  let input = Array(text.utf8)
  guard input.count == 64 else { return nil }
  var bytes = [UInt8](repeating: 0, count: 32)
  for index in 0..<32 {
    func nibble(_ byte: UInt8) -> UInt8? {
      if byte >= 0x30, byte <= 0x39 { return byte - 0x30 }
      if byte >= 0x61, byte <= 0x66 { return byte - 0x57 }
      return nil
    }
    guard let high = nibble(input[index * 2]), let low = nibble(input[index * 2 + 1]) else {
      return nil
    }
    bytes[index] = high << 4 | low
  }
  return bytes.withUnsafeBytes { Digest256($0, at: 0) }
}

private func objectSize(_ path: String) -> UInt64? {
  guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
    let size = attributes[.size] as? NSNumber
  else { return nil }
  return size.uint64Value
}

/// Read a full chunk unless the object ends first. `FileHandle` is allowed
/// to answer a short read; callers compare equal byte positions, not however
/// much one system call happened to return.
private func readChunk(_ handle: FileHandle, count: Int) throws -> Data {
  var result = Data()
  while result.count < count {
    guard let piece = try handle.read(upToCount: count - result.count), !piece.isEmpty else {
      break
    }
    result.append(piece)
  }
  return result
}

/// Compare two objects in one pass over each, returning the first object's
/// SHA-256 when they are byte-identical. Nil means unreadable or different.
private func exactFilesDigest(_ firstURL: URL, _ secondURL: URL) -> Digest256? {
  guard
    let firstSize = objectSize(firstURL.path),
    let secondSize = objectSize(secondURL.path),
    firstSize == secondSize,
    let first = try? FileHandle(forReadingFrom: firstURL),
    let second = try? FileHandle(forReadingFrom: secondURL)
  else { return nil }
  defer {
    try? first.close()
    try? second.close()
  }
  var hash = SHA256()
  while true {
    let left: Data
    let right: Data
    do {
      left = try readChunk(first, count: 1024 * 1024)
      right = try readChunk(second, count: 1024 * 1024)
    } catch { return nil }
    guard left.count == right.count else { return nil }
    if left.isEmpty { return hash.finish() }
    if left != right { return nil }
    left.withUnsafeBytes { hash.update($0) }
  }
}

private func littleWord(_ bytes: [UInt8], at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

/// Validate one streamed TDL image against the exact size, digest, extent and
/// roots its signed manifests state. The scan is linear and bounded by the
/// object itself; the image is never held whole.
private func validateDeltaFile(
  _ url: URL, path: String, manifest: TrainManifest, scannedDigest: Digest256? = nil
) throws {
  guard
    let size = objectSize(url.path),
    size == manifest.deltaSize,
    let handle = try? FileHandle(forReadingFrom: url)
  else { throw publicationError(.invalidDelta(path)) }
  defer { try? handle.close() }

  guard let headerData = try? readChunk(handle, count: systemDeltaHeaderBytes),
    headerData.count == systemDeltaHeaderBytes
  else { throw publicationError(.invalidDelta(path + ": short header")) }
  let header = [UInt8](headerData)
  guard header[0] == 0x54, header[1] == 0x44, header[2] == 0x4c, header[3] == 0x54,
    header[4] == 2, header[5] == 0, header[6] == 0, header[7] == 0
  else { throw publicationError(.invalidDelta(path + ": header")) }
  let extent = header.withUnsafeBytes { bytes in
    SystemDeltaExtent(
      baseRoot: Digest256(bytes, at: 16), baseTail: littleWord(header, at: 8, count: 8),
      targetRoot: Digest256(bytes, at: 56), targetHead: littleWord(header, at: 48, count: 8),
      targetTail: littleWord(header, at: 88, count: 8))
  }
  guard extent.valid, extent.baseRoot == manifest.baseRoot,
    extent.targetRoot == manifest.targetRoot,
    let streamBytes = extent.byteCount, UInt64(streamBytes) == manifest.deltaSize
  else { throw publicationError(.invalidDelta(path + ": extent")) }

  let digest: Digest256
  if let scannedDigest {
    digest = scannedDigest
  } else {
    do { try handle.seek(toOffset: 0) } catch { throw publicationError(.invalidDelta(path)) }
    var hash = SHA256()
    while true {
      let piece: Data
      do { piece = try readChunk(handle, count: 1024 * 1024) } catch {
        throw publicationError(.invalidDelta(path))
      }
      if piece.isEmpty { break }
      piece.withUnsafeBytes { hash.update($0) }
    }
    digest = hash.finish()
  }
  guard digest == manifest.deltaDigest else {
    throw publicationError(.invalidDelta(path + ": digest"))
  }

  let headOffset = UInt64(systemDeltaHeaderBytes)
    + (extent.targetHead - extent.baseTail) * UInt64(systemSectorBytes)
  do { try handle.seek(toOffset: headOffset) } catch {
    throw publicationError(.invalidDelta(path + ": target head"))
  }
  guard let sector = try? readChunk(handle, count: systemSectorBytes), sector.count == systemSectorBytes,
    sector.withUnsafeBytes({ SHA256.hash($0) }) == extent.targetRoot
  else { throw publicationError(.invalidDelta(path + ": target root")) }
}

private struct CheckedBootSet {
  var claims: BootSetClaims
  var archive: [UInt8]
  var signature: [UInt8]
}

private struct BootSetPair {
  var a: CheckedBootSet
  var b: CheckedBootSet

  func forSlot(_ slot: BootSlot) -> CheckedBootSet { slot == .a ? a : b }
}

private struct ManifestPair {
  var a: TrainManifest?
  var b: TrainManifest?

  mutating func set(_ manifest: TrainManifest, slot: BootSlot) {
    if slot == .a { a = manifest } else { b = manifest }
  }
}

private func checkBootSet(
  _ root: URL, slot: BootSlot, authority: TrainPackageAuthority,
  recorder: inout PublicationTreeRecorder
) throws -> CheckedBootSet {
  let letter = slotLetter(slot)
  let archive = try readObject(root, "BOOT-\(letter).TIR")
  let signaturePath = "BOOT-\(letter).SIG"
  let signature = try readObject(
    root, signaturePath, maximumBytes: trainSignatureCapacity,
    oversized: .bootSetAuthentication(slot))
  let authenticated = archive.withUnsafeBytes { archiveBytes in
    signature.withUnsafeBytes { signatureBytes in
      authority.authenticateBootSet(archive: archiveBytes, signature: signatureBytes)
    }
  }
  guard let claims = authenticated, claims.slot == slot else {
    throw publicationError(.bootSetAuthentication(slot))
  }
  let kernelSigned = archive.withUnsafeBytes { archiveBytes in
    signature.withUnsafeBytes { signatureBytes in
      guard let member = kernelImage(ofBootSet: archiveBytes) else { return false }
      let kernel = UnsafeRawBufferPointer(
        rebasing: archiveBytes[member.offset..<(member.offset + member.size)])
      return authority.kernelImageSigned(
        kernel: kernel, archive: archiveBytes, signature: signatureBytes)
    }
  }
  guard kernelSigned else { throw publicationError(.kernelSignature(slot)) }
  try recorder.record(path: "BOOT-\(letter).TIR", bytes: archive)
  try recorder.record(path: "BOOT-\(letter).SIG", bytes: signature)
  return CheckedBootSet(claims: claims, archive: archive, signature: signature)
}

private struct EditionOutcome {
  var manifest: TrainManifest
  var wholeImageBytes: UInt64
}

private func checkEdition(
  _ root: URL, prefix: String, expectedBase: Digest256,
  bootSets: BootSetPair, authority: TrainPackageAuthority,
  recorder: inout PublicationTreeRecorder
) throws -> EditionOutcome {
  var manifests = ManifestPair(a: nil, b: nil)
  for slot in [BootSlot.a, BootSlot.b] {
    let letter = slotLetter(slot)
    let manifestPath = prefix + "TRAIN-\(letter).MAN"
    let signaturePath = prefix + "TRAIN-\(letter).SIG"
    guard let manifestSize = objectSize(fileURL(root, manifestPath).path) else {
      throw publicationError(.missingObject(manifestPath))
    }
    guard manifestSize == UInt64(trainManifestBytes) else {
      throw publicationError(.malformedManifest(manifestPath))
    }
    let manifestBytes = try readObject(
      root, manifestPath, maximumBytes: trainManifestBytes,
      oversized: .malformedManifest(manifestPath))
    guard manifestBytes.count == trainManifestBytes else {
      throw publicationError(.malformedManifest(manifestPath))
    }
    let signature = try readObject(
      root, signaturePath, maximumBytes: trainSignatureCapacity,
      oversized: .manifestSignature(signaturePath))
    // Update transports bound the object they offer to a device. A signature
    // past that capacity is not a publishable train object even when its
    // bytes are otherwise a valid envelope.
    guard !signature.isEmpty, signature.count <= trainSignatureCapacity else {
      throw publicationError(.manifestSignature(signaturePath))
    }
    guard let manifest = manifestBytes.withUnsafeBytes({ TrainManifest(decoding: $0) })
    else { throw publicationError(.malformedManifest(manifestPath)) }
    let authentic = manifestBytes.withUnsafeBytes { manifestRaw in
      signature.withUnsafeBytes { signatureRaw in
        authority.manifestAuthentic(manifest: manifestRaw, signature: signatureRaw)
      }
    }
    guard authentic else { throw publicationError(.manifestSignature(manifestPath)) }
    let bootSet = bootSets.forSlot(slot)
    guard bootSet.claims.describe(manifest, slot: slot) else {
      throw publicationError(.manifestMismatch(manifestPath + ": boot set claims"))
    }
    guard UInt64(bootSet.archive.count) == manifest.bootSetSize,
      sha256(bootSet.archive) == manifest.bootSetDigest,
      UInt64(bootSet.signature.count) == manifest.bootSetSignatureSize,
      sha256(bootSet.signature) == manifest.bootSetSignatureDigest
    else { throw publicationError(.manifestMismatch(manifestPath + ": boot set objects")) }
    guard manifest.baseRoot == expectedBase else {
      throw publicationError(.manifestMismatch(manifestPath + ": base root"))
    }
    try recorder.record(path: manifestPath, bytes: manifestBytes)
    try recorder.record(path: signaturePath, bytes: signature)
    manifests.set(manifest, slot: slot)
  }
  guard let manifestA = manifests.a, let manifestB = manifests.b else {
    throw publicationError(.manifestMismatch(prefix + "TRAIN: missing slot"))
  }
  guard manifestA.train == manifestB.train,
    manifestA.window == manifestB.window,
    manifestA.securityVersion == manifestB.securityVersion,
    manifestA.kernelDigest == manifestB.kernelDigest,
    manifestA.systemCallTable == manifestB.systemCallTable,
    manifestA.baseRoot == manifestB.baseRoot,
    manifestA.targetRoot == manifestB.targetRoot,
    manifestA.deltaSize == manifestB.deltaSize,
    manifestA.deltaDigest == manifestB.deltaDigest,
    manifestA.kernelChanged == manifestB.kernelChanged,
    manifestA.firmwareChanged == manifestB.firmwareChanged,
    manifestA.tarbootChanged == manifestB.tarbootChanged
  else { throw publicationError(.manifestMismatch(prefix + "TRAIN: slots differ")) }

  let imageA = prefix + "IMAGE-A.TDL"
  let imageB = prefix + "IMAGE-B.TDL"
  try requireObject(root, imageA)
  try requireObject(root, imageB)
  guard let imageDigest = exactFilesDigest(fileURL(root, imageA), fileURL(root, imageB)) else {
    throw publicationError(.imageMismatch(prefix + "IMAGE-A.TDL/IMAGE-B.TDL"))
  }
  try validateDeltaFile(
    fileURL(root, imageA), path: imageA, manifest: manifestA, scannedDigest: imageDigest)
  try recorder.record(path: imageA, size: manifestA.deltaSize, digest: imageDigest)
  try recorder.record(path: imageB, size: manifestA.deltaSize, digest: imageDigest)
  return EditionOutcome(manifest: manifestA, wholeImageBytes: manifestA.deltaSize)
}

private func rejectPartialObjects(_ root: URL) throws {
  guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
    throw publicationError(.unreadable(root.path))
  }
  for name in names where name.hasSuffix(".partial") {
    throw publicationError(.incompleteObject(name))
  }
  for name in names where name.hasPrefix("FROM-") {
    let url = root.appendingPathComponent(name, isDirectory: true)
    var directory = ObjCBool(false)
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory),
      directory.boolValue,
      let editionNames = try? FileManager.default.contentsOfDirectory(atPath: url.path)
    else { continue }
    for editionName in editionNames where editionName.hasSuffix(".partial") {
      throw publicationError(.incompleteObject(name + "/" + editionName))
    }
  }
}

private let editionPublicationObjects: Set<String> = [
  "TRAIN-A.MAN", "TRAIN-A.SIG", "TRAIN-B.MAN", "TRAIN-B.SIG",
  "IMAGE-A.TDL", "IMAGE-B.TDL",
]

private let rootPublicationObjects: Set<String> = editionPublicationObjects.union([
  "BOOT-A.TIR", "BOOT-A.SIG", "BOOT-B.TIR", "BOOT-B.SIG",
])

private func regularPublicationFile(_ url: URL) -> Bool {
  guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
  else { return false }
  return values.isRegularFile == true && values.isSymbolicLink != true
}

private func publicationDirectoryNotLink(_ url: URL) -> Bool {
  guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
  else { return false }
  return values.isDirectory == true && values.isSymbolicLink != true
}

/// A publication is an exact namespace, not a directory that merely contains
/// the objects validation reads. Foreign bytes must never reach a mirror as
/// part of the train prefix, and a symlink or special file is never a train
/// object even when reading it happens to produce bytes.
private func validatePublicationNamespace(_ root: URL) throws {
  guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
    throw publicationError(.unreadable(root.path))
  }
  for name in names {
    let url = root.appendingPathComponent(name)
    if rootPublicationObjects.contains(name) {
      guard regularPublicationFile(url) else { throw publicationError(.nonRegularObject(name)) }
      continue
    }
    if name.hasPrefix("FROM-") {
      guard let base = digestFromHex(String(name.dropFirst(5))), !base.isZero,
        publicationDirectoryNotLink(url)
      else { throw publicationError(.malformedEditionDirectory(name)) }
      guard let editionNames = try? FileManager.default.contentsOfDirectory(atPath: url.path)
      else { throw publicationError(.unreadable(name)) }
      for editionName in editionNames {
        let path = name + "/" + editionName
        guard editionPublicationObjects.contains(editionName) else {
          throw publicationError(.foreignObject(path))
        }
        guard regularPublicationFile(url.appendingPathComponent(editionName)) else {
          throw publicationError(.nonRegularObject(path))
        }
      }
      continue
    }
    throw publicationError(.foreignObject(name))
  }
}

/// Verify the complete native-image artifact contract of both authenticated
/// boot-set archives when the caller supplies the installation's driver
/// inventory. The authority-only form of validation leaves this seam out so
/// layout tests need not carry native-image fixtures; every production
/// options-based entry point supplies it.
private func checkBootSetArtifacts(
  _ bootA: CheckedBootSet, _ bootB: CheckedBootSet, driverNames: [String]?
) throws -> KernelImageArchitecture? {
  guard let driverNames else { return nil }
  func one(_ bootSet: CheckedBootSet, slot: BootSlot) throws -> KernelImageArchitecture {
    switch checkBootSetArtifact(
      bootSet.archive, driverNames: driverNames, label: "slot \(slotLetter(slot))")
    {
    case .success(let architecture): return architecture
    case .failure(let failure): throw publicationError(.bootSetArtifact(failure.detail))
    }
  }
  let architectureA = try one(bootA, slot: .a)
  let architectureB = try one(bootB, slot: .b)
  guard architectureA == architectureB else {
    throw publicationError(.bootSetMismatch("A and B kernel architectures differ"))
  }
  return architectureA
}

/// Validate a complete publication directory with an already composed train
/// authority. This is the layout and metadata contract independent of how the
/// cryptographic authority is constructed.
func validateTrainPublication(
  directory root: URL, authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  artifactDrivers: [String]? = nil
) throws -> TrainPublicationReport {
  try rejectPartialObjects(root)
  try validatePublicationNamespace(root)
  var recorder = PublicationTreeRecorder()
  let bootA = try checkBootSet(root, slot: .a, authority: authority, recorder: &recorder)
  let bootB = try checkBootSet(root, slot: .b, authority: authority, recorder: &recorder)
  let kernelArchitecture = try checkBootSetArtifacts(bootA, bootB, driverNames: artifactDrivers)
  guard bootA.claims.securityVersion >= securityFloor else {
    throw publicationError(.bootSetMismatch("security version is below the floor"))
  }
  guard bootA.claims.securityVersion == bootB.claims.securityVersion,
    bootA.claims.systemRoot == bootB.claims.systemRoot,
    bootA.claims.kernel == bootB.claims.kernel,
    bootA.claims.kernel != nil
  else { throw publicationError(.bootSetMismatch("A and B are not one train")) }
  let bootSets = BootSetPair(a: bootA, b: bootB)

  let whole = try checkEdition(
    root, prefix: "", expectedBase: .zero, bootSets: bootSets, authority: authority,
    recorder: &recorder)
  guard whole.manifest.baseRoot.isZero else {
    throw publicationError(.manifestMismatch("root edition is not a whole image"))
  }
  var deltaBases: [Digest256] = []
  guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
    throw publicationError(.unreadable(root.path))
  }
  let editionNames = names.filter { $0.hasPrefix("FROM-") }
  guard editionNames.count <= trainPublicationMaximumDeltaEditions else {
    throw publicationError(.tooManyDeltaEditions(editionNames.count))
  }
  for name in editionNames.sorted() {
    let hex = String(name.dropFirst(5))
    guard let base = digestFromHex(hex), !base.isZero else {
      throw publicationError(.malformedEditionDirectory(name))
    }
    var isDirectory = ObjCBool(false)
    guard FileManager.default.fileExists(
      atPath: root.appendingPathComponent(name).path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { throw publicationError(.malformedEditionDirectory(name)) }
    let edition = try checkEdition(
      root, prefix: name + "/", expectedBase: base, bootSets: bootSets, authority: authority,
      recorder: &recorder)
    guard edition.manifest.train == whole.manifest.train,
      edition.manifest.window == whole.manifest.window,
      edition.manifest.targetRoot == whole.manifest.targetRoot,
      edition.manifest.securityVersion == whole.manifest.securityVersion,
      edition.manifest.kernelDigest == whole.manifest.kernelDigest,
      edition.manifest.systemCallTable == whole.manifest.systemCallTable,
      edition.manifest.kernelChanged == whole.manifest.kernelChanged,
      edition.manifest.firmwareChanged == whole.manifest.firmwareChanged,
      edition.manifest.tarbootChanged == whole.manifest.tarbootChanged
    else { throw publicationError(.manifestMismatch(name + " is not the root train")) }
    deltaBases.append(base)
  }
  guard let kernel = bootA.claims.kernel else {
    throw publicationError(.bootSetMismatch("missing kernel digest"))
  }
  let tree = try recorder.finish(expectedObjects: 10 + deltaBases.count * 6)
  return TrainPublicationReport(
    train: whole.manifest.train, systemRoot: whole.manifest.targetRoot,
    securityVersion: whole.manifest.securityVersion, kernelDigest: kernel,
    wholeImageBytes: whole.wholeImageBytes, kernelChanged: whole.manifest.kernelChanged,
    firmwareChanged: whole.manifest.firmwareChanged,
    tarbootChanged: whole.manifest.tarbootChanged, trainWindow: whole.manifest.window,
    deltaBases: deltaBases, kernelArchitecture: kernelArchitecture, tree: tree)
}

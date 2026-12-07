import Foundation
import TarwinBoot
import TarwinImage
import TarwinUpdate

// Carried-media layout. Recovery reads a train from the FAT volume's
// `EFI/TARWIN/TRAIN` directory under 8.3 names: the manifest, detached
// manifest signature, boot-set archive, detached boot-set signature and
// whole-image stream of each slot. tarboot reads the independently signed
// recovery boot set as `EFI/TARWIN/BOOT-RECOVERY.TIR` and its detached
// signature beside it on that same singleton recovery volume. A train package
// archive carries the train objects in its root edition, but it also carries
// delta editions and is a single artifact rather than the filesystem layout
// recovery opens. These operations are the packaging boundary between the
// two: staging writes the exact layout only after the archive and recovery
// boot set have authenticated end to end, and validation checks a prepared
// medium byte for byte against those authenticated inputs. The output is an
// ordinary directory tree so a macOS release host can copy it onto FAT media
// with the system tools.

/// The directory of a FAT volume from which recovery reads a carried train.
public let trainRecoveryMediaDirectory = "EFI/TARWIN/TRAIN"

/// The Tarwin directory of a recovery volume.
public let recoveryMediaTarwinDirectory = "EFI/TARWIN"

/// The recovery boot-set archive path tarboot opens on recovery media.
public let recoveryBootSetArchiveMediaPath = "EFI/TARWIN/BOOT-RECOVERY.TIR"

/// The detached recovery boot-set signature path tarboot opens beside it.
public let recoveryBootSetSignatureMediaPath = "EFI/TARWIN/BOOT-RECOVERY.SIG"

/// The exact train objects of the carried-media layout, in slot order.
/// Every name is already a FAT 8.3 uppercase name.
public let trainRecoveryMediaObjectNames = [
  "TRAIN-A.MAN", "TRAIN-A.SIG", "BOOT-A.TIR", "BOOT-A.SIG", "IMAGE-A.TDL",
  "TRAIN-B.MAN", "TRAIN-B.SIG", "BOOT-B.TIR", "BOOT-B.SIG", "IMAGE-B.TDL",
]

/// The largest object size FAT can carry: 4 GiB less one byte. A train whose
/// whole image is larger is publishable over HTTP but cannot be carried on
/// recovery media.
public let trainRecoveryMediaMaximumFileBytes: UInt64 = 0xFFFF_FFFF

/// Canonical evidence of the exact recovery boot-set archive and detached
/// signature bytes authentication consumed. The digest covers a fixed binary
/// transcript of both object sizes followed by their bytes, so two semantically
/// similar but byte-different recovery inputs are different release inputs.
public struct RecoveryBootSetObjectEvidence: Equatable, Sendable {
  public var bytes: UInt64
  public var digest: Digest256

  public init(bytes: UInt64, digest: Digest256) {
    self.bytes = bytes
    self.digest = digest
  }
}

private func recoveryObjectUpdateWord(_ hash: inout SHA256, _ value: UInt64) {
  var frame = [UInt8](repeating: 0, count: 8)
  for index in 0..<8 { frame[index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
  frame.withUnsafeBytes { hash.update($0) }
}

/// Establish the exact object identity of one recovery boot-set pair. This is
/// evidence over bytes already supplied to authentication; it never reopens
/// the caller's paths and therefore has no time-of-check/time-of-use gap.
public func makeRecoveryBootSetObjectEvidence(
  archive: [UInt8], signature: [UInt8]
) -> RecoveryBootSetObjectEvidence {
  var hash = SHA256()
  recoveryObjectUpdateWord(&hash, UInt64(archive.count))
  archive.withUnsafeBytes { hash.update($0) }
  recoveryObjectUpdateWord(&hash, UInt64(signature.count))
  signature.withUnsafeBytes { hash.update($0) }
  return RecoveryBootSetObjectEvidence(
    bytes: UInt64(archive.count) + UInt64(signature.count), digest: hash.finish())
}

/// What authenticating a recovery boot set established.
public struct RecoveryBootSetReport: Equatable {
  public var securityVersion: UInt64
  public var systemRoot: Digest256
  public var kernelDigest: Digest256
  public var kernelOptions: UInt64
  public var debugImage: Bool
  /// The kernel architecture the complete recovery artifact verified as.
  /// Caller-supplied test authentication boundaries may leave this nil;
  /// production recovery authentication always establishes it.
  public var kernelArchitecture: KernelImageArchitecture?
  /// Exact archive/signature object evidence established over the same bytes
  /// authentication consumed. Reports synthesized outside that boundary may
  /// leave this nil; validation-evidence construction refuses them.
  public var object: RecoveryBootSetObjectEvidence?

  public init(
    securityVersion: UInt64, systemRoot: Digest256, kernelDigest: Digest256,
    kernelOptions: UInt64, debugImage: Bool,
    kernelArchitecture: KernelImageArchitecture? = nil,
    object: RecoveryBootSetObjectEvidence? = nil
  ) {
    self.securityVersion = securityVersion
    self.systemRoot = systemRoot
    self.kernelDigest = kernelDigest
    self.kernelOptions = kernelOptions
    self.debugImage = debugImage
    self.kernelArchitecture = kernelArchitecture
    self.object = object
  }
}

/// Attach exact input-object evidence to a recovery authentication report.
/// The composition already holds the bytes it handed to authentication, so a
/// custom authentication boundary cannot accidentally omit or substitute this
/// binding.
func recoveryBootSetReportWithObjectEvidence(
  _ report: RecoveryBootSetReport, archive: [UInt8], signature: [UInt8]
) -> RecoveryBootSetReport {
  var copy = report
  copy.object = makeRecoveryBootSetObjectEvidence(archive: archive, signature: signature)
  return copy
}

/// What validating a complete bootable recovery medium established.
public struct BootableRecoveryMediaReport: Equatable {
  public var train: TrainPublicationReport
  public var bootSet: RecoveryBootSetReport

  public init(train: TrainPublicationReport, bootSet: RecoveryBootSetReport) {
    self.train = train
    self.bootSet = bootSet
  }
}

/// What end-to-end carried-media validation established about the exact media
/// object tree in addition to the authenticated train. The digest is over a
/// canonical transcript of every contract object path, size and byte in the
/// order validation compares them; ignored macOS metadata never enters it.
public struct TrainRecoveryMediaValidationReport: Equatable {
  public var train: TrainPublicationReport
  public var mediaBytes: UInt64
  public var mediaDigest: Digest256

  public init(train: TrainPublicationReport, mediaBytes: UInt64, mediaDigest: Digest256) {
    self.train = train
    self.mediaBytes = mediaBytes
    self.mediaDigest = mediaDigest
  }
}

/// What end-to-end bootable-media validation established about the exact
/// recovery object tree in addition to the authenticated train and recovery
/// boot set. The digest is the canonical transcript of the recovery pair and
/// all ten train objects validation compared byte for byte.
public struct BootableRecoveryMediaValidationReport: Equatable {
  public var media: BootableRecoveryMediaReport
  public var mediaBytes: UInt64
  public var mediaDigest: Digest256

  public init(
    media: BootableRecoveryMediaReport, mediaBytes: UInt64, mediaDigest: Digest256
  ) {
    self.media = media
    self.mediaBytes = mediaBytes
    self.mediaDigest = mediaDigest
  }
}

/// The first way staging or checking carried media fails its layout
/// contract.
public enum TrainRecoveryMediaError: Error, Equatable, CustomStringConvertible {
  case unreadable(String)
  case unwritable(String)
  case outputConflict(String)
  case missingObject(String)
  case unexpectedObject(String)
  case nonRegularObject(String)
  case objectTooLarge(String)
  case objectMismatch(String)
  case invalidRecoveryBootSet(String)
  case invalidVolumeImage(String)
  case invalidDiskImage(String)

  public var description: String {
    switch self {
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .outputConflict(let path): return "recovery media output exists: \(path)"
    case .missingObject(let path): return "missing recovery media object \(path)"
    case .unexpectedObject(let path): return "unexpected recovery media object \(path)"
    case .nonRegularObject(let path): return "recovery media object is not a regular file \(path)"
    case .objectTooLarge(let path): return "recovery media object is past the FAT file size limit \(path)"
    case .objectMismatch(let path): return "recovery media object differs from its authenticated input: \(path)"
    case .invalidRecoveryBootSet(let detail): return "recovery boot set does not authenticate: \(detail)"
    case .invalidVolumeImage(let detail): return "invalid recovery volume image: \(detail)"
    case .invalidDiskImage(let detail): return "invalid recovery disk image: \(detail)"
    }
  }
}

private func mediaObjectURL(_ root: URL, _ path: String) -> URL {
  var url = root
  for component in path.split(separator: "/") { url.appendPathComponent(String(component)) }
  return url
}

private func mediaTrainURL(_ root: URL) -> URL {
  mediaObjectURL(root, trainRecoveryMediaDirectory)
}

private func mediaTarwinURL(_ root: URL) -> URL {
  mediaObjectURL(root, recoveryMediaTarwinDirectory)
}

private func objectSize(_ url: URL) -> UInt64? {
  guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
    let size = attributes[.size] as? NSNumber
  else { return nil }
  return size.uint64Value
}

private func regularFile(_ url: URL) -> Bool {
  guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
  else { return false }
  return values.isRegularFile == true && values.isSymbolicLink != true
}

private func regularDirectory(_ url: URL) -> Bool {
  guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
  else { return false }
  return values.isDirectory == true && values.isSymbolicLink != true
}

/// Read a full chunk unless the object ends first. `FileHandle` may answer a
/// short read; copying and comparison are over exact byte positions rather
/// than over however much one system call happened to return.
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

/// Copy one object in a streaming pass and flush it before it becomes part
/// of the staged tree. The staging tree itself is still under its temporary
/// sibling name, so a failure never leaves a partial object at the media
/// layout's final location.
private func copyMediaObject(
  named name: String, from source: URL, into directory: URL, mediaPath: String
) throws {
  let target = directory.appendingPathComponent(name)
  guard regularFile(source), let size = objectSize(source),
    let input = try? FileHandle(forReadingFrom: source)
  else { throw TrainRecoveryMediaError.unreadable(mediaPath) }
  guard size <= trainRecoveryMediaMaximumFileBytes else {
    try? input.close()
    throw TrainRecoveryMediaError.objectTooLarge(mediaPath)
  }
  defer { try? input.close() }
  guard FileManager.default.createFile(atPath: target.path, contents: nil),
    let output = try? FileHandle(forWritingTo: target)
  else { throw TrainRecoveryMediaError.unwritable(mediaPath) }
  var complete = false
  defer {
    if !complete {
      try? output.close()
      try? FileManager.default.removeItem(at: target)
    }
  }

  var copied: UInt64 = 0
  while copied < size {
    let amount = min(UInt64(1024 * 1024), size - copied)
    guard let piece = try? readChunk(input, count: Int(amount)), UInt64(piece.count) == amount
    else { throw TrainRecoveryMediaError.unreadable(mediaPath) }
    do { try output.write(contentsOf: piece) } catch {
      throw TrainRecoveryMediaError.unwritable(mediaPath)
    }
    copied += amount
  }
  do {
    try output.synchronize()
    try output.close()
    complete = true
  } catch {
    throw TrainRecoveryMediaError.unwritable(mediaPath)
  }
}

/// Write already authenticated input bytes as one media object. Recovery
/// boot-set inputs are intentionally not reread from their original paths
/// after authentication: copying a path would reopen a time-of-check
/// time-of-use gap between signature verification and staging.
private func writeMediaObject(
  named name: String, bytes: [UInt8], into directory: URL, mediaPath: String
) throws {
  let target = directory.appendingPathComponent(name)
  guard UInt64(bytes.count) <= trainRecoveryMediaMaximumFileBytes,
    FileManager.default.createFile(atPath: target.path, contents: nil),
    let output = try? FileHandle(forWritingTo: target)
  else { throw TrainRecoveryMediaError.unwritable(mediaPath) }
  var complete = false
  defer {
    if !complete {
      try? output.close()
      try? FileManager.default.removeItem(at: target)
    }
  }
  var offset = 0
  while offset < bytes.count {
    let amount = min(1024 * 1024, bytes.count - offset)
    do { try output.write(contentsOf: Data(bytes[offset..<(offset + amount)])) } catch {
      throw TrainRecoveryMediaError.unwritable(mediaPath)
    }
    offset += amount
  }
  do {
    try output.synchronize()
    try output.close()
    complete = true
  } catch {
    throw TrainRecoveryMediaError.unwritable(mediaPath)
  }
}

private func copyTrainObject(_ name: String, from publication: URL, into train: URL) throws {
  try copyMediaObject(
    named: name, from: publication.appendingPathComponent(name), into: train,
    mediaPath: trainRecoveryMediaDirectory + "/" + name)
}

/// Write the media tree under a temporary sibling and move it into place
/// only when every object is complete. The final output must not exist:
/// staging never merges into or overwrites operator-visible media contents.
private func stageMediaTree(
  from publication: URL, output: String,
  recoveryBootSet: (archive: [UInt8], signature: [UInt8])? = nil
) throws {
  let finalRoot = URL(fileURLWithPath: output, isDirectory: true)
  guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
    throw TrainRecoveryMediaError.outputConflict(output)
  }
  let parent = finalRoot.deletingLastPathComponent()
  do {
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
  } catch { throw TrainRecoveryMediaError.unwritable(output) }
  let staging = parent.appendingPathComponent(
    finalRoot.lastPathComponent + ".partial-" + UUID().uuidString, isDirectory: true)
  var moved = false
  defer {
    if !moved { try? FileManager.default.removeItem(at: staging) }
  }
  do {
    let train = mediaTrainURL(staging)
    try FileManager.default.createDirectory(at: train, withIntermediateDirectories: true)
    for name in trainRecoveryMediaObjectNames {
      try copyTrainObject(name, from: publication, into: train)
    }
    if let recoveryBootSet {
      let tarwin = mediaTarwinURL(staging)
      try writeMediaObject(
        named: "BOOT-RECOVERY.TIR", bytes: recoveryBootSet.archive, into: tarwin,
        mediaPath: recoveryBootSetArchiveMediaPath)
      try writeMediaObject(
        named: "BOOT-RECOVERY.SIG", bytes: recoveryBootSet.signature, into: tarwin,
        mediaPath: recoveryBootSetSignatureMediaPath)
    }
    guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
      throw TrainRecoveryMediaError.outputConflict(output)
    }
    guard moveAtomicTreeIntoPlace(staging: staging, final: finalRoot) else {
      throw TrainRecoveryMediaError.unwritable(output)
    }
    moved = true
  } catch let error as TrainRecoveryMediaError {
    throw error
  } catch {
    throw TrainRecoveryMediaError.unwritable(output)
  }
}

/// macOS writes these metadata names when a volume is browsed or when files
/// with extended attributes are copied to FAT. Recovery never interprets
/// them, so they are not train objects; every other foreign entry in the
/// Tarwin directories is a layout violation.
private func macOSMediaMetadata(_ name: String) -> Bool {
  name == ".DS_Store" || name.hasPrefix("._")
}

/// Canonical transcript builder for exact recovery-media validation. The
/// transcript is domain-separated from package and mirror digests, frames the
/// object count, then frames every path and declared size before streaming
/// that object's bytes into the same digest. It exists only while validation
/// is succeeding, so bytes read before a later mismatch never become evidence.
private final class RecoveryMediaTranscript {
  private var hash = SHA256()
  private let objectCount: UInt64
  private var objects: UInt64 = 0
  private(set) var bytes: UInt64 = 0

  init(domain: String, objectCount: Int) {
    self.objectCount = UInt64(objectCount)
    appendBytes(Array(domain.utf8))
    appendWord(self.objectCount)
  }

  private func appendWord(_ value: UInt64) {
    var frame = [UInt8](repeating: 0, count: 8)
    for index in 0..<8 { frame[index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
    appendBytes(frame)
  }

  private func appendBytes(_ bytes: [UInt8]) {
    bytes.withUnsafeBytes { hash.update($0) }
  }

  func beginObject(path: String, size: UInt64) {
    let pathBytes = Array(path.utf8)
    appendWord(UInt64(pathBytes.count))
    appendBytes(pathBytes)
    appendWord(size)
    objects += 1
  }

  func appendObjectBytes(_ piece: Data) {
    piece.withUnsafeBytes { hash.update($0) }
    bytes += UInt64(piece.count)
  }

  func finish() -> (bytes: UInt64, digest: Digest256) {
    (bytes, hash.finish())
  }
}

private func exactFileBytes(
  _ first: URL, _ second: URL, transcript: RecoveryMediaTranscript
) -> Bool {
  guard let firstSize = objectSize(first), let secondSize = objectSize(second),
    firstSize == secondSize,
    let left = try? FileHandle(forReadingFrom: first),
    let right = try? FileHandle(forReadingFrom: second)
  else { return false }
  defer {
    try? left.close()
    try? right.close()
  }
  while true {
    guard let leftPiece = try? readChunk(left, count: 1024 * 1024),
      let rightPiece = try? readChunk(right, count: 1024 * 1024),
      leftPiece.count == rightPiece.count
    else { return false }
    if leftPiece.isEmpty { return true }
    if leftPiece != rightPiece { return false }
    transcript.appendObjectBytes(leftPiece)
  }
}

/// Compare a carried object with the exact authenticated input bytes in one
/// streaming pass. Recovery boot-set objects are small enough for release
/// tools to hold as inputs, while the large train images stay file-to-file.
private func exactFileContents(
  _ file: URL, _ expected: [UInt8], transcript: RecoveryMediaTranscript
) -> Bool {
  guard let size = objectSize(file), size == UInt64(expected.count),
    let handle = try? FileHandle(forReadingFrom: file)
  else { return false }
  defer { try? handle.close() }
  var offset = 0
  while offset < expected.count {
    let amount = min(1024 * 1024, expected.count - offset)
    guard let piece = try? readChunk(handle, count: amount), piece.count == amount
    else { return false }
    if [UInt8](piece) != Array(expected[offset..<(offset + amount)]) { return false }
    transcript.appendObjectBytes(piece)
    offset += amount
  }
  return true
}

/// Check that the train directory holds exactly the ten carried objects,
/// ignoring only the metadata names macOS is known to add, and that every
/// object is byte-identical to the authenticated publication extracted from
/// the package.
private func checkMediaTree(
  _ media: URL, against publication: URL, transcript: RecoveryMediaTranscript
) throws {
  let train = mediaTrainURL(media)
  guard regularDirectory(train),
    let names = try? FileManager.default.contentsOfDirectory(atPath: train.path)
  else { throw TrainRecoveryMediaError.unreadable(trainRecoveryMediaDirectory) }

  let expected = Set(trainRecoveryMediaObjectNames)
  var present = Set<String>()
  for name in names.sorted() {
    if macOSMediaMetadata(name) { continue }
    let path = trainRecoveryMediaDirectory + "/" + name
    guard expected.contains(name) else {
      throw TrainRecoveryMediaError.unexpectedObject(path)
    }
    let url = train.appendingPathComponent(name)
    guard regularFile(url) else {
      throw TrainRecoveryMediaError.nonRegularObject(path)
    }
    present.insert(name)
  }
  for name in trainRecoveryMediaObjectNames where !present.contains(name) {
    throw TrainRecoveryMediaError.missingObject(trainRecoveryMediaDirectory + "/" + name)
  }
  for name in trainRecoveryMediaObjectNames {
    let path = trainRecoveryMediaDirectory + "/" + name
    let carried = train.appendingPathComponent(name)
    guard let carriedSize = objectSize(carried) else {
      throw TrainRecoveryMediaError.unreadable(path)
    }
    guard carriedSize <= trainRecoveryMediaMaximumFileBytes else {
      throw TrainRecoveryMediaError.objectTooLarge(path)
    }
    transcript.beginObject(path: path, size: carriedSize)
    guard exactFileBytes(
      publication.appendingPathComponent(name), carried, transcript: transcript)
    else { throw TrainRecoveryMediaError.objectMismatch(path) }
  }
}

/// Check the complete bootable recovery volume's Tarwin namespace. Objects
/// outside `EFI/TARWIN` are not tarboot's recovery layout and are ignored;
/// inside it only the train directory, the recovery pair and macOS metadata
/// names may appear.
private func checkBootableMediaTree(
  _ media: URL, against publication: URL,
  recoveryArchive: [UInt8], recoverySignature: [UInt8],
  transcript: RecoveryMediaTranscript
) throws {
  let tarwin = mediaTarwinURL(media)
  guard regularDirectory(tarwin),
    let names = try? FileManager.default.contentsOfDirectory(atPath: tarwin.path)
  else { throw TrainRecoveryMediaError.unreadable(recoveryMediaTarwinDirectory) }

  let expected: Set<String> = ["TRAIN", "BOOT-RECOVERY.TIR", "BOOT-RECOVERY.SIG"]
  var present = Set<String>()
  for name in names.sorted() {
    if macOSMediaMetadata(name) { continue }
    let path = recoveryMediaTarwinDirectory + "/" + name
    guard expected.contains(name) else {
      throw TrainRecoveryMediaError.unexpectedObject(path)
    }
    let url = tarwin.appendingPathComponent(name)
    if name == "TRAIN" {
      guard regularDirectory(url) else {
        throw TrainRecoveryMediaError.nonRegularObject(path)
      }
    } else {
      guard regularFile(url) else {
        throw TrainRecoveryMediaError.nonRegularObject(path)
      }
    }
    present.insert(name)
  }
  for name in ["TRAIN", "BOOT-RECOVERY.TIR", "BOOT-RECOVERY.SIG"] where !present.contains(name) {
    throw TrainRecoveryMediaError.missingObject(recoveryMediaTarwinDirectory + "/" + name)
  }

  let archiveURL = mediaObjectURL(media, recoveryBootSetArchiveMediaPath)
  guard let archiveSize = objectSize(archiveURL) else {
    throw TrainRecoveryMediaError.unreadable(recoveryBootSetArchiveMediaPath)
  }
  guard archiveSize <= trainRecoveryMediaMaximumFileBytes else {
    throw TrainRecoveryMediaError.objectTooLarge(recoveryBootSetArchiveMediaPath)
  }
  transcript.beginObject(path: recoveryBootSetArchiveMediaPath, size: archiveSize)
  guard exactFileContents(archiveURL, recoveryArchive, transcript: transcript) else {
    throw TrainRecoveryMediaError.objectMismatch(recoveryBootSetArchiveMediaPath)
  }
  let signatureURL = mediaObjectURL(media, recoveryBootSetSignatureMediaPath)
  guard let signatureSize = objectSize(signatureURL) else {
    throw TrainRecoveryMediaError.unreadable(recoveryBootSetSignatureMediaPath)
  }
  guard signatureSize <= trainRecoveryMediaMaximumFileBytes else {
    throw TrainRecoveryMediaError.objectTooLarge(recoveryBootSetSignatureMediaPath)
  }
  transcript.beginObject(path: recoveryBootSetSignatureMediaPath, size: signatureSize)
  guard exactFileContents(signatureURL, recoverySignature, transcript: transcript) else {
    throw TrainRecoveryMediaError.objectMismatch(recoveryBootSetSignatureMediaPath)
  }
  try checkMediaTree(media, against: publication, transcript: transcript)
}

private func mediaInputBytes(_ path: String) throws -> [UInt8] {
  let url = URL(fileURLWithPath: path)
  guard regularFile(url), let data = FileManager.default.contents(atPath: path)
  else { throw TrainRecoveryMediaError.unreadable(path) }
  guard UInt64(data.count) <= trainRecoveryMediaMaximumFileBytes else {
    throw TrainRecoveryMediaError.objectTooLarge(path)
  }
  return [UInt8](data)
}

func recoveryInputBytes(
  archivePath: String, signaturePath: String
) throws -> (archive: [UInt8], signature: [UInt8]) {
  (
    try mediaInputBytes(archivePath),
    try mediaInputBytes(signaturePath)
  )
}

typealias RecoveryBootSetAuthentication =
  (_ archive: [UInt8], _ signature: [UInt8], _ train: TarwinTrainVersion) throws
    -> RecoveryBootSetReport

/// Bootable media is one machine's train and recovery boot set. Production
/// validation proves both architectures; a cross-architecture pair would be
/// an artifact that either cannot boot recovery or cannot install its train.
func requireMatchingRecoveryArchitecture(
  train: TrainPublicationReport, bootSet: RecoveryBootSetReport
) throws {
  guard let trainArchitecture = train.kernelArchitecture,
    let recoveryArchitecture = bootSet.kernelArchitecture,
    trainArchitecture == recoveryArchitecture
  else { throw TrainRecoveryMediaError.invalidRecoveryBootSet("kernel architecture") }
}

/// Stage a validated train package as carried media. `output` becomes the
/// root of a directory tree whose `EFI/TARWIN/TRAIN` contents may be copied
/// onto FAT media; it must not already exist. The archive authenticates end
/// to end before one output byte is staged.
@discardableResult
public func stageTrainRecoveryMedia(
  package path: String, output: String, options: TrainPublicationValidationOptions
) throws -> TrainPublicationReport {
  try withValidatedTrainPackage(path: path, options: options) { extraction, report in
    try stageMediaTree(from: extraction, output: output)
    return report
  }
}

/// Validate carried media against a train package end to end and return the
/// authenticated train together with size and canonical digest evidence for
/// the exact object tree that validation compared byte for byte. macOS Finder
/// metadata names in that directory are ignored because recovery never
/// interprets them; every other foreign object is rejected before evidence
/// can be produced.
@discardableResult
public func validateTrainRecoveryMediaArtifact(
  package path: String, media: String, options: TrainPublicationValidationOptions
) throws -> TrainRecoveryMediaValidationReport {
  try withValidatedTrainPackage(path: path, options: options) { extraction, report in
    let transcript = RecoveryMediaTranscript(
      domain: "TARWIN-carried-recovery-media\u{0}", objectCount: trainRecoveryMediaObjectNames.count)
    try checkMediaTree(
      URL(fileURLWithPath: media, isDirectory: true), against: extraction,
      transcript: transcript)
    let subject = transcript.finish()
    return TrainRecoveryMediaValidationReport(
      train: report, mediaBytes: subject.bytes, mediaDigest: subject.digest)
  }
}

/// Validate carried media against a train package end to end: the archive
/// authenticates, and the media's train directory contains exactly the whole
/// image objects of both slots byte for byte. macOS Finder metadata names in
/// that directory are ignored because recovery never interprets them; every
/// other foreign object is rejected.
@discardableResult
public func validateTrainRecoveryMedia(
  package path: String, media: String, options: TrainPublicationValidationOptions
) throws -> TrainPublicationReport {
  try validateTrainRecoveryMediaArtifact(package: path, media: media, options: options).train
}

/// Stage a complete bootable recovery medium: the authenticated recovery
/// boot-set pair at the exact paths tarboot opens, plus the authenticated
/// whole-image train of the package. The output must not already exist.
@discardableResult
public func stageBootableRecoveryMedia(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, output: String,
  options: TrainPublicationValidationOptions
) throws -> BootableRecoveryMediaReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  return try withValidatedTrainPackage(path: path, options: options) { extraction, report in
    let bootSet = try authenticateRecoveryBootSet(
      archive: input.archive, signature: input.signature, options: options, train: report.train)
    try requireMatchingRecoveryArchitecture(train: report, bootSet: bootSet)
    try stageMediaTree(
      from: extraction, output: output,
      recoveryBootSet: input)
    return BootableRecoveryMediaReport(train: report, bootSet: bootSet)
  }
}

/// Validate a complete bootable recovery medium end to end and return the
/// authenticated train and recovery boot set together with size and canonical
/// digest evidence for the exact media object tree. The supplied recovery
/// pair authenticates under the same installation trust as the package, and
/// every byte of the medium's recovery pair and train layout must equal those
/// authenticated inputs before evidence can be produced.
@discardableResult
public func validateBootableRecoveryMediaArtifact(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, media: String,
  options: TrainPublicationValidationOptions
) throws -> BootableRecoveryMediaValidationReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  return try withValidatedTrainPackage(path: path, options: options) { extraction, report in
    let bootSet = try authenticateRecoveryBootSet(
      archive: input.archive, signature: input.signature, options: options, train: report.train)
    try requireMatchingRecoveryArchitecture(train: report, bootSet: bootSet)
    let transcript = RecoveryMediaTranscript(
      domain: "TARWIN-bootable-recovery-media\u{0}", objectCount: trainRecoveryMediaObjectNames.count + 2)
    try checkBootableMediaTree(
      URL(fileURLWithPath: media, isDirectory: true), against: extraction,
      recoveryArchive: input.archive, recoverySignature: input.signature,
      transcript: transcript)
    let subject = transcript.finish()
    return BootableRecoveryMediaValidationReport(
      media: BootableRecoveryMediaReport(train: report, bootSet: bootSet),
      mediaBytes: subject.bytes, mediaDigest: subject.digest)
  }
}

/// Validate a complete bootable recovery medium end to end. The supplied
/// recovery pair authenticates under the same installation trust as the
/// package, and every byte of the medium's recovery pair and train layout
/// must equal those authenticated inputs.
@discardableResult
public func validateBootableRecoveryMedia(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, media: String,
  options: TrainPublicationValidationOptions
) throws -> BootableRecoveryMediaReport {
  try validateBootableRecoveryMediaArtifact(
    package: path, recoveryBootSet: archivePath, recoverySignature: signaturePath,
    media: media, options: options).media
}

/// Staging with an already composed train authority. Tests and release
/// automation that separate authority construction from layout production
/// use the same contract as the public operation.
@discardableResult
func stageTrainRecoveryMedia(
  package path: String, output: String, authority: TrainPackageAuthority,
  securityFloor: UInt64 = 0
) throws -> TrainPublicationReport {
  try withValidatedTrainPackage(
    path: path, authority: authority, securityFloor: securityFloor
  ) { extraction, report in
    try stageMediaTree(from: extraction, output: output)
    return report
  }
}

/// Carried-media artifact validation with an already composed train
/// authority. This is the same exact tree comparison and transcript
/// construction as the public operation, with the authority seam explicit for
/// tests and release automation.
@discardableResult
func validateTrainRecoveryMediaArtifact(
  package path: String, media: String, authority: TrainPackageAuthority,
  securityFloor: UInt64 = 0
) throws -> TrainRecoveryMediaValidationReport {
  try withValidatedTrainPackage(
    path: path, authority: authority, securityFloor: securityFloor
  ) { extraction, report in
    let transcript = RecoveryMediaTranscript(
      domain: "TARWIN-carried-recovery-media\u{0}", objectCount: trainRecoveryMediaObjectNames.count)
    try checkMediaTree(
      URL(fileURLWithPath: media, isDirectory: true), against: extraction,
      transcript: transcript)
    let subject = transcript.finish()
    return TrainRecoveryMediaValidationReport(
      train: report, mediaBytes: subject.bytes, mediaDigest: subject.digest)
  }
}

/// Carried-media validation with an already composed train authority.
@discardableResult
func validateTrainRecoveryMedia(
  package path: String, media: String, authority: TrainPackageAuthority,
  securityFloor: UInt64 = 0
) throws -> TrainPublicationReport {
  try validateTrainRecoveryMediaArtifact(
    package: path, media: media, authority: authority, securityFloor: securityFloor).train
}

/// Bootable-media staging with an already composed train authority and a
/// recovery-boot-set authentication boundary supplied by the caller.
@discardableResult
func stageBootableRecoveryMedia(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, output: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> BootableRecoveryMediaReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  return try withValidatedTrainPackage(
    path: path, authority: authority, securityFloor: securityFloor
  ) { extraction, report in
    let bootSet = recoveryBootSetReportWithObjectEvidence(
      try authenticateRecovery(input.archive, input.signature, report.train),
      archive: input.archive, signature: input.signature)
    try stageMediaTree(
      from: extraction, output: output,
      recoveryBootSet: input)
    return BootableRecoveryMediaReport(train: report, bootSet: bootSet)
  }
}

/// Bootable-media artifact validation with an already composed train
/// authority and a recovery-boot-set authentication boundary supplied by the
/// caller. The result carries the exact tree transcript needed for offline
/// validation evidence.
@discardableResult
func validateBootableRecoveryMediaArtifact(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, media: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> BootableRecoveryMediaValidationReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  return try withValidatedTrainPackage(
    path: path, authority: authority, securityFloor: securityFloor
  ) { extraction, report in
    let bootSet = recoveryBootSetReportWithObjectEvidence(
      try authenticateRecovery(input.archive, input.signature, report.train),
      archive: input.archive, signature: input.signature)
    let transcript = RecoveryMediaTranscript(
      domain: "TARWIN-bootable-recovery-media\u{0}", objectCount: trainRecoveryMediaObjectNames.count + 2)
    try checkBootableMediaTree(
      URL(fileURLWithPath: media, isDirectory: true), against: extraction,
      recoveryArchive: input.archive, recoverySignature: input.signature,
      transcript: transcript)
    let subject = transcript.finish()
    return BootableRecoveryMediaValidationReport(
      media: BootableRecoveryMediaReport(train: report, bootSet: bootSet),
      mediaBytes: subject.bytes, mediaDigest: subject.digest)
  }
}

/// Bootable-media validation with an already composed train authority and a
/// recovery-boot-set authentication boundary supplied by the caller.
@discardableResult
func validateBootableRecoveryMedia(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, media: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> BootableRecoveryMediaReport {
  try validateBootableRecoveryMediaArtifact(
    package: path, recoveryBootSet: archivePath, recoverySignature: signaturePath,
    media: media, authority: authority, securityFloor: securityFloor,
    authenticateRecovery: authenticateRecovery).media
}

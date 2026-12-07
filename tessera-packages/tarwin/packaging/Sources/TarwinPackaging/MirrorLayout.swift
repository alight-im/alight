import Foundation

// Local mirror layout staging and validation. The package archive is the
// transport artifact and `validateTrainMirror` proves what a remote HTTP
// mirror serves, but release automation first has to produce the exact
// document tree it uploads. Staging therefore extracts the archive only under
// a temporary sibling, authenticates that extraction end to end under
// installation trust, and moves it into place only then. Layout validation
// compares a prepared document tree byte for byte against the authenticated
// extraction and requires the exact publication namespace, so a stale object,
// foreign file, metadata spill or one changed byte is caught before upload.

/// The first way a local mirror document tree fails staging or validation.
public enum TrainMirrorLayoutError: Error, Equatable, CustomStringConvertible {
  case unreadable(String)
  case unwritable(String)
  case outputConflict(String)
  case notDirectory(String)
  case missingObject(String)
  case unexpectedObject(String)
  case nonRegularObject(String)
  case objectTruncated(String)
  case objectOverlong(String)
  case objectMismatch(String, UInt64)

  public var description: String {
    switch self {
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .outputConflict(let path): return "mirror output exists: \(path)"
    case .notDirectory(let path): return "mirror root is not a directory: \(path)"
    case .missingObject(let path): return "missing mirror object \(path)"
    case .unexpectedObject(let path): return "unexpected mirror object \(path)"
    case .nonRegularObject(let path): return "mirror object is not a regular file \(path)"
    case .objectTruncated(let path):
      return "mirror object \(path) ends before the authenticated object"
    case .objectOverlong(let path):
      return "mirror object \(path) carries bytes past the authenticated object's end"
    case .objectMismatch(let path, let offset):
      return "mirror object \(path) differs from the authenticated object at byte \(offset)"
    }
  }
}

/// What staging or validating a local mirror document tree established.
public struct TrainMirrorLayoutReport: Equatable {
  public var train: TrainPublicationReport
  /// Publication objects present in the exact tree.
  public var objects: Int
  /// Bytes staged or byte-compared, every object once.
  public var bytes: UInt64
  /// Canonical digest of the exact object tree, established while extraction
  /// wrote the objects and carried across the byte-for-byte comparison or
  /// staging boundary. The digest transcript frames every object's path and
  /// size before its bytes in canonical archive order.
  public var treeDigest: Digest256

  public init(
    train: TrainPublicationReport, objects: Int, bytes: UInt64,
    treeDigest: Digest256 = .zero
  ) {
    self.train = train
    self.objects = objects
    self.bytes = bytes
    self.treeDigest = treeDigest
  }
}

private func mirrorLayoutObjectURL(_ root: URL, _ path: String) -> URL {
  var url = root
  for component in path.split(separator: "/") { url.appendPathComponent(String(component)) }
  return url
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

struct MirrorTreeInventory {
  var files: Set<String>
  var directories: Set<String>
}

/// Enumerate a tree in host order but return only its namespace. Callers sort
/// object paths before comparing, so filesystem enumeration order never
/// decides which contract violation is reported.
func mirrorTreeInventory(_ root: URL) throws -> MirrorTreeInventory {
  let objects: [PortableTreeObject]
  do { objects = try enumeratePortableTree(root: root) }
  catch PortableTreeEnumerationError.unreadableRoot {
    throw TrainMirrorLayoutError.unreadable(root.path)
  } catch PortableTreeEnumerationError.unreadableObject(let path) {
    throw TrainMirrorLayoutError.unreadable(path)
  } catch PortableTreeEnumerationError.nonRegularObject(let path) {
    throw TrainMirrorLayoutError.nonRegularObject(path)
  } catch { throw TrainMirrorLayoutError.unreadable(root.path) }

  var inventory = MirrorTreeInventory(files: [], directories: [])
  for object in objects {
    if object.isDirectory {
      inventory.directories.insert(object.path)
    } else {
      inventory.files.insert(object.path)
    }
  }
  return inventory
}

/// Read a full chunk unless the object ends first. Exact comparison is over
/// byte positions, not over however much one system call happened to return.
private func readLayoutChunk(_ handle: FileHandle, count: Int) throws -> Data {
  var result = Data()
  while result.count < count {
    guard let piece = try handle.read(upToCount: count - result.count), !piece.isEmpty else {
      break
    }
    result.append(piece)
  }
  return result
}

/// Compare one object in one streaming pass over both sides, reading to EOF
/// rather than trusting a size sampled before the pass. Length errors are
/// reported after comparing the overlapping bytes so content corruption
/// remains a mismatch at its exact position rather than a size-only failure.
private func compareLayoutObject(
  _ relative: String, extraction: URL, mirror: URL
) throws -> UInt64 {
  let expectedURL = mirrorLayoutObjectURL(extraction, relative)
  let actualURL = mirrorLayoutObjectURL(mirror, relative)
  guard FileManager.default.fileExists(atPath: actualURL.path) else {
    throw TrainMirrorLayoutError.missingObject(relative)
  }
  guard regularFile(actualURL),
    let expected = try? FileHandle(forReadingFrom: expectedURL),
    let actual = try? FileHandle(forReadingFrom: actualURL)
  else {
    if FileManager.default.fileExists(atPath: actualURL.path), !regularFile(actualURL) {
      throw TrainMirrorLayoutError.nonRegularObject(relative)
    }
    throw TrainMirrorLayoutError.unreadable(relative)
  }
  defer {
    try? expected.close()
    try? actual.close()
  }

  var offset: UInt64 = 0
  while true {
    guard let expectedBytes = try? readLayoutChunk(expected, count: 1024 * 1024),
      let actualBytes = try? readLayoutChunk(actual, count: 1024 * 1024)
    else { throw TrainMirrorLayoutError.unreadable(relative) }
    if expectedBytes != actualBytes {
      var at = 0
      let common = min(expectedBytes.count, actualBytes.count)
      expectedBytes.withUnsafeBytes { (expectedBuffer: UnsafeRawBufferPointer) in
        actualBytes.withUnsafeBytes { (actualBuffer: UnsafeRawBufferPointer) in
          while at < common, expectedBuffer[at] == actualBuffer[at] { at += 1 }
        }
      }
      if at < common {
        throw TrainMirrorLayoutError.objectMismatch(relative, offset + UInt64(at))
      }
      if actualBytes.count < expectedBytes.count {
        throw TrainMirrorLayoutError.objectTruncated(relative)
      }
      throw TrainMirrorLayoutError.objectOverlong(relative)
    }
    if expectedBytes.isEmpty { return offset }
    offset += UInt64(expectedBytes.count)
  }
}

/// Compare a document tree with an authenticated extraction. Foreign files
/// and directories fail before object comparison: release automation uploads
/// the tree as a namespace, not merely the objects a device happens to ask
/// for first. Object paths are sorted by UTF-8 bytes for deterministic
/// failure reporting independent of host enumeration order.
func compareMirrorLayout(
  extraction: URL, mirror: String
) throws -> (objects: Int, bytes: UInt64) {
  let mirrorRoot = URL(fileURLWithPath: mirror, isDirectory: true)
  guard regularDirectory(mirrorRoot) else {
    throw TrainMirrorLayoutError.notDirectory(mirror)
  }
  let expected = try mirrorTreeInventory(extraction)
  let actual = try mirrorTreeInventory(mirrorRoot)
  for directory in actual.directories.sorted() where !expected.directories.contains(directory) {
    throw TrainMirrorLayoutError.unexpectedObject(directory)
  }
  for file in actual.files.sorted() where !expected.files.contains(file) {
    throw TrainMirrorLayoutError.unexpectedObject(file)
  }

  let paths = expected.files.sorted {
    Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8))
  }
  var bytes: UInt64 = 0
  for path in paths {
    guard actual.files.contains(path) else {
      throw TrainMirrorLayoutError.missingObject(path)
    }
    bytes += try compareLayoutObject(path, extraction: extraction, mirror: mirrorRoot)
  }
  return (paths.count, bytes)
}

/// Extract, authenticate and stage a mirror tree. Extraction itself verifies
/// the package's object digests before one byte is written; installation
/// trust is checked while the tree is still under its temporary sibling; and
/// the final rename happens only after both boundaries pass. A failure thus
/// never exposes unauthenticated bytes at the operator-visible output path.
private func stageTrainMirrorLayout(
  package: String, output: String,
  validate: (URL) throws -> TrainPublicationReport
) throws -> TrainMirrorLayoutReport {
  let finalRoot = URL(fileURLWithPath: output, isDirectory: true)
  guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
    throw TrainMirrorLayoutError.outputConflict(output)
  }
  let staging = atomicStagingURL(for: finalRoot)
  var moved = false
  defer { if !moved { try? FileManager.default.removeItem(at: staging) } }

  let contents = try extractTrainPackage(path: package, directory: staging.path, durable: false)
  var report = try validate(staging)
  try checkArchiveHeader(contents: contents, report: report)
  // Staging's authenticated extraction pass is also the pass that verified
  // the archive object. Carry that whole-object evidence across the atomic
  // rename so a successful staging report is as exact as a later validation
  // report without reopening the mutable package input.
  report.package = TrainValidationSubjectEvidence(
    bytes: contents.packageBytes, digest: contents.wholePackageDigest)
  guard moveAtomicTreeIntoPlace(staging: staging, final: finalRoot) else {
    throw TrainMirrorLayoutError.unwritable(output)
  }
  moved = true
  let bytes = contents.entries.reduce(UInt64(0)) { $0 + $1.size }
  return TrainMirrorLayoutReport(
    train: report, objects: contents.entries.count, bytes: bytes,
    treeDigest: contents.extractedTreeDigest)
}

/// Stage the exact document tree release automation uploads for one train.
/// The output must not exist. Staging never merges into an existing mirror
/// root because an upload root carrying stale objects is exactly the failure
/// this contract exists to catch. The returned train report carries the
/// package size and whole-object digest established by the same verified
/// extraction pass, so validation evidence does not reopen the mutable input.
@discardableResult
public func stageTrainMirrorLayout(
  package: String, output: String, options: TrainPublicationValidationOptions
) throws -> TrainMirrorLayoutReport {
  try validatedOptions(options)
  return try stageTrainMirrorLayout(package: package, output: output) { extraction in
    try validateTrainExtraction(extraction: extraction, options: options)
  }
}

/// Stage with an already composed authority. Internal: tests drive fixture
/// authorities through the same extraction and atomic-output contract.
func stageTrainMirrorLayout(
  package: String, output: String, authority: TrainPackageAuthority,
  securityFloor: UInt64 = 0
) throws -> TrainMirrorLayoutReport {
  try stageTrainMirrorLayout(package: package, output: output) { extraction in
    try validateTrainPublication(
      directory: extraction, authority: authority, securityFloor: securityFloor)
  }
}

/// Validate that a local mirror document tree is exactly the authenticated
/// extraction of one train package: no missing objects, no foreign entries,
/// no non-regular objects and every byte identical. The package authenticates
/// end to end first, so the tree is never compared against unauthenticated
/// evidence.
@discardableResult
public func validateTrainMirrorLayout(
  package: String, mirror: String, options: TrainPublicationValidationOptions
) throws -> TrainMirrorLayoutReport {
  try validatedOptions(options)
  return try withValidatedTrainPackageArtifact(
    path: package, options: options
  ) { extraction, report, contents in
    let compared = try compareMirrorLayout(extraction: extraction, mirror: mirror)
    return TrainMirrorLayoutReport(
      train: report, objects: compared.objects, bytes: compared.bytes,
      treeDigest: contents.extractedTreeDigest)
  }
}

/// Validate a local mirror layout with an already composed authority.
/// Internal: tests drive fixture authorities through it.
func validateTrainMirrorLayout(
  package: String, mirror: String, authority: TrainPackageAuthority,
  securityFloor: UInt64 = 0
) throws -> TrainMirrorLayoutReport {
  try withValidatedExtractedArchive(
    path: package,
    validate: { extraction in
      try validateTrainPublication(
        directory: extraction, authority: authority, securityFloor: securityFloor)
    }
  ) { extraction, report, contents in
    let compared = try compareMirrorLayout(extraction: extraction, mirror: mirror)
    return TrainMirrorLayoutReport(
      train: report, objects: compared.objects, bytes: compared.bytes,
      treeDigest: contents.extractedTreeDigest)
  }
}

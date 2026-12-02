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

  public init(train: TrainPublicationReport, objects: Int, bytes: UInt64) {
    self.train = train
    self.objects = objects
    self.bytes = bytes
  }
}

private func mirrorLayoutObjectURL(_ root: URL, _ path: String) -> URL {
  var url = root
  for component in path.split(separator: "/") { url.appendPathComponent(String(component)) }
  return url
}

private func normalizedLayoutPath(_ path: String) -> String {
  path.replacingOccurrences(of: "\\", with: "/")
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

private struct MirrorTreeInventory {
  var files: Set<String>
  var directories: Set<String>
}

/// Enumerate a tree in host order but return only its namespace. Callers sort
/// object paths before comparing, so filesystem enumeration order never
/// decides which contract violation is reported.
private func mirrorTreeInventory(_ root: URL) throws -> MirrorTreeInventory {
  guard let enumerator = FileManager.default.enumerator(atPath: root.path) else {
    throw TrainMirrorLayoutError.unreadable(root.path)
  }
  var inventory = MirrorTreeInventory(files: [], directories: [])
  while let enumerated = enumerator.nextObject() as? String {
    let relative = normalizedLayoutPath(enumerated)
    let url = root.appendingPathComponent(enumerated)
    guard let values = try? url.resourceValues(forKeys: [
      .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
    ]) else { throw TrainMirrorLayoutError.unreadable(relative) }
    guard values.isSymbolicLink != true else {
      throw TrainMirrorLayoutError.nonRegularObject(relative)
    }
    if values.isRegularFile == true {
      inventory.files.insert(relative)
    } else if values.isDirectory == true {
      inventory.directories.insert(relative)
    } else {
      throw TrainMirrorLayoutError.nonRegularObject(relative)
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

private func objectSize(_ url: URL) -> UInt64? {
  guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
    let size = attributes[.size] as? NSNumber
  else { return nil }
  return size.uint64Value
}

/// Compare one object in one streaming pass over both sides. Length errors
/// are reported after comparing the overlapping bytes so content corruption
/// remains a mismatch at its exact position rather than a size-only failure.
private func compareLayoutObject(
  _ relative: String, extraction: URL, mirror: URL
) throws -> UInt64 {
  let expectedURL = mirrorLayoutObjectURL(extraction, relative)
  let actualURL = mirrorLayoutObjectURL(mirror, relative)
  guard FileManager.default.fileExists(atPath: actualURL.path) else {
    throw TrainMirrorLayoutError.missingObject(relative)
  }
  guard regularFile(actualURL), let expectedSize = objectSize(expectedURL),
    let actualSize = objectSize(actualURL),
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
  let common = min(expectedSize, actualSize)
  while offset < common {
    let amount = min(UInt64(1024 * 1024), common - offset)
    guard let expectedBytes = try? readLayoutChunk(expected, count: Int(amount)),
      let actualBytes = try? readLayoutChunk(actual, count: Int(amount)),
      UInt64(expectedBytes.count) == amount, UInt64(actualBytes.count) == amount
    else { throw TrainMirrorLayoutError.unreadable(relative) }
    if expectedBytes != actualBytes {
      var at = 0
      expectedBytes.withUnsafeBytes { expectedBuffer in
        actualBytes.withUnsafeBytes { actualBuffer in
          while at < Int(amount), expectedBuffer[at] == actualBuffer[at] { at += 1 }
        }
      }
      throw TrainMirrorLayoutError.objectMismatch(relative, offset + UInt64(at))
    }
    offset += amount
  }
  if actualSize < expectedSize {
    throw TrainMirrorLayoutError.objectTruncated(relative)
  }
  if actualSize > expectedSize {
    throw TrainMirrorLayoutError.objectOverlong(relative)
  }
  return expectedSize
}

/// Compare a document tree with an authenticated extraction. Foreign files
/// and directories fail before object comparison: release automation uploads
/// the tree as a namespace, not merely the objects a device happens to ask
/// for first. Object paths are sorted by UTF-8 bytes for deterministic
/// failure reporting independent of host enumeration order.
private func compareMirrorLayout(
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

  let contents = try extractTrainPackage(path: package, directory: staging.path)
  let report = try validate(staging)
  try checkArchiveHeader(contents: contents, report: report)
  do { try FileManager.default.moveItem(at: staging, to: finalRoot) }
  catch { throw TrainMirrorLayoutError.unwritable(output) }
  moved = true
  let bytes = contents.entries.reduce(UInt64(0)) { $0 + $1.size }
  return TrainMirrorLayoutReport(
    train: report, objects: contents.entries.count, bytes: bytes)
}

/// Stage the exact document tree release automation uploads for one train.
/// The output must not exist. Staging never merges into an existing mirror
/// root because an upload root carrying stale objects is exactly the failure
/// this contract exists to catch.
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
  return try withValidatedTrainPackage(path: package, options: options) { extraction, report in
    let compared = try compareMirrorLayout(extraction: extraction, mirror: mirror)
    return TrainMirrorLayoutReport(
      train: report, objects: compared.objects, bytes: compared.bytes)
  }
}

/// Validate a local mirror layout with an already composed authority.
/// Internal: tests drive fixture authorities through it.
func validateTrainMirrorLayout(
  package: String, mirror: String, authority: TrainPackageAuthority,
  securityFloor: UInt64 = 0
) throws -> TrainMirrorLayoutReport {
  try withValidatedTrainPackage(
    path: package, authority: authority, securityFloor: securityFloor
  ) { extraction, report in
    let compared = try compareMirrorLayout(extraction: extraction, mirror: mirror)
    return TrainMirrorLayoutReport(
      train: report, objects: compared.objects, bytes: compared.bytes)
  }
}

import Foundation

// Carried-media layout. Recovery reads a train from the FAT volume's
// `EFI/TARWIN/TRAIN` directory under 8.3 names: the manifest, detached
// manifest signature, boot-set archive, detached boot-set signature and
// whole-image stream of each slot. A train package archive carries those
// objects in its root edition, but it also carries delta editions and is a
// single artifact rather than the filesystem layout recovery opens. These
// operations are the packaging boundary between the two: staging writes the
// exact layout only after the archive has authenticated end to end, and
// validation checks a prepared medium byte for byte against that
// authenticated publication. The output is an ordinary directory tree so a
// macOS release host can copy it onto FAT media with the system tools.

/// The directory of a FAT volume from which recovery reads a carried train.
public let trainRecoveryMediaDirectory = "EFI/TARWIN/TRAIN"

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

  public var description: String {
    switch self {
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .outputConflict(let path): return "recovery media output exists: \(path)"
    case .missingObject(let path): return "missing recovery media object \(path)"
    case .unexpectedObject(let path): return "unexpected recovery media object \(path)"
    case .nonRegularObject(let path): return "recovery media object is not a regular file \(path)"
    case .objectTooLarge(let path): return "recovery media object is past the FAT file size limit \(path)"
    case .objectMismatch(let path): return "recovery media object differs from the package: \(path)"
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

private func objectSize(_ url: URL) -> UInt64? {
  guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
    let size = attributes[.size] as? NSNumber
  else { return nil }
  return size.uint64Value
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
private func copyMediaObject(_ name: String, from publication: URL, into train: URL) throws {
  let source = publication.appendingPathComponent(name)
  let target = train.appendingPathComponent(name)
  guard let size = objectSize(source), let input = try? FileHandle(forReadingFrom: source) else {
    throw TrainRecoveryMediaError.unreadable(name)
  }
  guard size <= trainRecoveryMediaMaximumFileBytes else {
    try? input.close()
    throw TrainRecoveryMediaError.objectTooLarge(trainRecoveryMediaDirectory + "/" + name)
  }
  defer { try? input.close() }
  guard FileManager.default.createFile(atPath: target.path, contents: nil),
    let output = try? FileHandle(forWritingTo: target)
  else { throw TrainRecoveryMediaError.unwritable(name) }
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
    else { throw TrainRecoveryMediaError.unreadable(name) }
    do { try output.write(contentsOf: piece) } catch {
      throw TrainRecoveryMediaError.unwritable(name)
    }
    copied += amount
  }
  do {
    try output.synchronize()
    try output.close()
    complete = true
  } catch {
    throw TrainRecoveryMediaError.unwritable(name)
  }
}

/// Write the media tree under a temporary sibling and move it into place
/// only when every object is complete. The final output must not exist:
/// staging never merges into or overwrites operator-visible media contents.
private func stageMediaTree(from publication: URL, output: String) throws {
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
      try copyMediaObject(name, from: publication, into: train)
    }
    guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
      throw TrainRecoveryMediaError.outputConflict(output)
    }
    try FileManager.default.moveItem(at: staging, to: finalRoot)
    moved = true
  } catch let error as TrainRecoveryMediaError {
    throw error
  } catch {
    throw TrainRecoveryMediaError.unwritable(output)
  }
}

private func regularFile(_ url: URL) -> Bool {
  guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
  else { return false }
  return values.isRegularFile == true && values.isSymbolicLink != true
}

/// macOS writes these metadata names when a volume is browsed or when files
/// with extended attributes are copied to FAT. Recovery never interprets
/// them, so they are not train objects; every other foreign entry in the
/// train directory is a layout violation.
private func macOSMediaMetadata(_ name: String) -> Bool {
  name == ".DS_Store" || name.hasPrefix("._")
}

private func exactFileBytes(_ first: URL, _ second: URL) -> Bool {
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
  }
}

/// Check that the train directory holds exactly the ten carried objects,
/// ignoring only the metadata names macOS is known to add, and that every
/// object is byte-identical to the authenticated publication extracted from
/// the package.
private func checkMediaTree(_ media: URL, against publication: URL) throws {
  let train = mediaTrainURL(media)
  var directory = ObjCBool(false)
  guard FileManager.default.fileExists(atPath: train.path, isDirectory: &directory),
    directory.boolValue,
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
    guard exactFileBytes(publication.appendingPathComponent(name), carried)
    else { throw TrainRecoveryMediaError.objectMismatch(path) }
  }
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

/// Validate carried media against a train package end to end: the archive
/// authenticates, and the media's train directory contains exactly the whole
/// image objects of both slots byte for byte. macOS Finder metadata names in
/// that directory are ignored because recovery never interprets them; every
/// other foreign object is rejected.
@discardableResult
public func validateTrainRecoveryMedia(
  package path: String, media: String, options: TrainPublicationValidationOptions
) throws -> TrainPublicationReport {
  try withValidatedTrainPackage(path: path, options: options) { extraction, report in
    try checkMediaTree(URL(fileURLWithPath: media, isDirectory: true), against: extraction)
    return report
  }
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

/// Carried-media validation with an already composed train authority.
@discardableResult
func validateTrainRecoveryMedia(
  package path: String, media: String, authority: TrainPackageAuthority,
  securityFloor: UInt64 = 0
) throws -> TrainPublicationReport {
  try withValidatedTrainPackage(
    path: path, authority: authority, securityFloor: securityFloor
  ) { extraction, report in
    try checkMediaTree(URL(fileURLWithPath: media, isDirectory: true), against: extraction)
    return report
  }
}

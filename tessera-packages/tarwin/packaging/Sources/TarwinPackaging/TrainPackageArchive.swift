import Foundation
import TarwinBoot
import TarwinUpdate

// The train package archive (TPK1): the single-file reproducible artifact
// release automation produces from a validated publication directory. The
// same publication bytes pack to the same archive bytes on every host and
// every run: entries are ordered by path bytes, no timestamps, permissions,
// host paths or enumeration order enter the output, and distinct objects are
// concatenated in canonical extent order with no padding.
//
// | Offset | Field |
// | --- | --- |
// | 0 | magic `54 50 4B 31` ("TPK1"), `u32` format version 1 or 2 |
// | 8 | `u64` entry count (1...4096) |
// | 16 | `u8` year, month, week of the train; 5 zero bytes |
// | 24 | `u64` security version |
// | 32 | target system root of the train |
// | 64 | entry records, sorted by path bytes ascending |
//
// Each entry record is 256 bytes: `u64` object size, object SHA-256,
// `u64` offset in the data section, `u16` path byte count, path bytes zero
// padded to 206. The data section starts at 64 + count x 256. Format
// version 1 concatenates one object per record in record order. Format
// version 2 stores one extent for each distinct size/digest object identity:
// the first record in path order that names an identity assigns the next
// contiguous offset, and later records for the same object repeat that
// offset. A train's A and B image objects are byte-identical by the
// publication contract, so version 2 keeps the archive self-describing
// without carrying the system image twice. Extraction still writes every
// record's path independently. The archive ends with a 32-byte trailer: the
// SHA-256 of every byte before it.

public let trainPackageFormatVersion: UInt64 = 2
public let trainPackageHeaderBytes = 64
public let trainPackageRecordBytes = 256
public let trainPackageTrailerBytes = 32
public let trainPackageMaximumEntries = 4096
let trainPackagePathCapacity = 206

/// The content identity a format-version-2 archive stores once. The digest
/// is the same whole-object SHA-256 every other packaging contract uses as
/// object identity; size is included so the identity is the exact indexed
/// extent rather than a digest field alone.
private struct TrainPackageObjectKey: Hashable {
  var size: UInt64
  var digestBytes: [UInt8]

  init(size: UInt64, digest: Digest256) {
    self.size = size
    digestBytes = (0..<32).map { digest.byte($0) }
  }

  init(entry: TrainPackageEntry) {
    self.init(size: entry.size, digest: entry.digest)
  }
}

/// The first way a train package archive or its input publication fails the
/// packaging contract.
public enum TrainPackageArchiveError: Error, Equatable, CustomStringConvertible {
  case unreadable(String)
  case unwritable(String)
  case notPublication(String)
  case partialObject(String)
  case invalidObjectPath(String)
  case nonRegularObject(String)
  case malformedArchive(String)
  case objectDigestMismatch(String)
  case packageDigestMismatch
  case extractionConflict(String)
  case outputConflict(String)
  /// The archive namespace is byte-distinct but this host filesystem resolves
  /// one object or parent directory to another object's namespace entry.
  case unrepresentableObjectPath(String)
  case objectChanged(String)
  case archiveChanged(String)

  public var description: String {
    switch self {
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .notPublication(let detail): return "not a train publication: \(detail)"
    case .partialObject(let path): return "incomplete publication object \(path)"
    case .invalidObjectPath(let path): return "invalid object path \(path)"
    case .nonRegularObject(let path): return "publication object is not a regular file \(path)"
    case .malformedArchive(let detail): return "malformed train package archive: \(detail)"
    case .objectDigestMismatch(let path): return "object digest mismatch: \(path)"
    case .packageDigestMismatch: return "package digest mismatch"
    case .extractionConflict(let path): return "extraction target exists: \(path)"
    case .outputConflict(let path): return "package output exists: \(path)"
    case .unrepresentableObjectPath(let path):
      return "archive object path cannot be represented distinctly on this host filesystem: \(path)"
    case .objectChanged(let path): return "publication object changed while packing: \(path)"
    case .archiveChanged(let detail): return "train package archive changed while verifying: \(detail)"
    }
  }
}

/// One object path a train package carries. In format version 2 several
/// entries can name one shared data extent when their size and digest are
/// the same object identity.
public struct TrainPackageEntry: Equatable {
  public var path: String
  public var size: UInt64
  public var digest: Digest256
  public var dataOffset: UInt64

  public init(path: String, size: UInt64, digest: Digest256, dataOffset: UInt64) {
    self.path = path
    self.size = size
    self.digest = digest
    self.dataOffset = dataOffset
  }
}

/// What a packed or verified train package establishes.
public struct TrainPackageContents: Equatable {
  public var train: TarwinTrainVersion
  public var securityVersion: UInt64
  public var systemRoot: Digest256
  public var entries: [TrainPackageEntry]
  /// SHA-256 of every archive byte before the trailer: the artifact's name
  /// in release metadata and the tag reproduction is checked against.
  public var packageDigest: Digest256
  /// SHA-256 of the complete archive object, including its trailer. Parsing
  /// alone leaves this zero; verification, extraction and packing establish it.
  public var wholePackageDigest: Digest256
  public var packageBytes: UInt64
  /// Canonical digest of the publication tree as extraction wrote it: every
  /// entry in archive order, framed by path and declared size, followed by
  /// the bytes written for that entry. Parsing or verifying the archive does
  /// not write a tree and leaves this zero; extraction establishes it in the
  /// same pass that writes and rehashes every object.
  public var extractedTreeDigest: Digest256

  public init(
    train: TarwinTrainVersion, securityVersion: UInt64, systemRoot: Digest256,
    entries: [TrainPackageEntry], packageDigest: Digest256, packageBytes: UInt64,
    wholePackageDigest: Digest256 = .zero, extractedTreeDigest: Digest256 = .zero
  ) {
    self.train = train
    self.securityVersion = securityVersion
    self.systemRoot = systemRoot
    self.entries = entries
    self.packageDigest = packageDigest
    self.wholePackageDigest = wholePackageDigest
    self.packageBytes = packageBytes
    self.extractedTreeDigest = extractedTreeDigest
  }
}

private func writeWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count { bytes[offset + index] = UInt8((value >> UInt64(index * 8)) & 0xFF) }
}

private func readWord(_ bytes: UnsafeRawBufferPointer, at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

/// Object paths are portable relative names: no empty or dot components, no
/// separators a host could reinterpret, no bytes a shell or wire format
/// treats specially. One rule set serves packing and extraction, so an
/// archive can never write outside its target directory.
func validTrainPackageObjectPath(_ path: String) -> Bool {
  let bytes = Array(path.utf8)
  guard !bytes.isEmpty, bytes.count <= trainPackagePathCapacity else { return false }
  if bytes.contains(0) || bytes.contains(0x5C) { return false }
  for component in path.split(separator: "/", omittingEmptySubsequences: false) {
    if component.isEmpty || component == "." || component == ".." { return false }
  }
  return true
}

private func objectFileURL(_ root: URL, _ path: String) -> URL {
  var url = root
  for component in path.split(separator: "/") { url.appendPathComponent(String(component)) }
  return url
}

/// The logical directory namespace extraction has already created. Host
/// filesystems may resolve case or Unicode-spelling variants to one object
/// even though the archive namespace correctly treats their bytes as distinct
/// names. Track the exact archive paths extraction meant to create and ask
/// the host whether a not-yet-created variant already resolves: when it does,
/// writing through that spelling would merge two archive objects or put a
/// child below the wrong logical parent. This is a host-representation
/// failure, never permission to overwrite or merge the colliding namespace.
private struct ExtractionNamespace {
  private var directories = Set<String>([""])

  mutating func requireDirectory(root: URL, path: String) throws {
    guard !path.isEmpty, !directories.contains(path) else { return }
    var prefix = ""
    for component in path.split(separator: "/") {
      if !prefix.isEmpty { prefix += "/" }
      prefix += String(component)
      guard !directories.contains(prefix) else { continue }
      let url = objectFileURL(root, prefix)
      guard !atomicOutputExists(at: url) else {
        throw TrainPackageArchiveError.unrepresentableObjectPath(prefix)
      }
      do {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
      } catch {
        throw TrainPackageArchiveError.unwritable(prefix)
      }
      directories.insert(prefix)
    }
  }

  func requireDistinctObject(root: URL, path: String) throws {
    guard !atomicOutputExists(at: objectFileURL(root, path)) else {
      throw TrainPackageArchiveError.unrepresentableObjectPath(path)
    }
  }
}

private func archiveParentPath(_ path: String) -> String {
  guard let separator = path.lastIndex(of: "/") else { return "" }
  return String(path[..<separator])
}

private func fileSize(_ path: String) -> UInt64? {
  guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
    let size = attributes[.size] as? NSNumber
  else { return nil }
  return size.uint64Value
}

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

/// Enumerate the publication's regular files as archive-order paths. The
/// filesystem's enumeration order never enters the result: paths are sorted
/// by their UTF-8 bytes, which is also the ordering a reader demands.
private func publicationObjectPaths(_ root: URL) throws -> [String] {
  let objects: [PortableTreeObject]
  do { objects = try enumeratePortableTree(root: root) }
  catch PortableTreeEnumerationError.unreadableRoot {
    throw TrainPackageArchiveError.unreadable(root.path)
  } catch PortableTreeEnumerationError.unreadableObject(let path) {
    throw TrainPackageArchiveError.unreadable(path)
  } catch PortableTreeEnumerationError.nonRegularObject(let path) {
    throw TrainPackageArchiveError.nonRegularObject(path)
  } catch { throw TrainPackageArchiveError.unreadable(root.path) }

  var paths: [String] = []
  for object in objects where !object.isDirectory {
    let relative = object.path
    if relative.hasSuffix(".partial") {
      throw TrainPackageArchiveError.partialObject(relative)
    }
    guard validTrainPackageObjectPath(relative) else {
      throw TrainPackageArchiveError.invalidObjectPath(relative)
    }
    paths.append(relative)
  }
  paths.sort { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
  return paths
}

private func publicationTrain(_ root: URL) throws -> TrainManifest {
  let manifestURL = root.appendingPathComponent("TRAIN-A.MAN")
  let failure = TrainPackageArchiveError.notPublication("TRAIN-A.MAN is not one train manifest")
  guard let bytes = try? readBoundedSmallObject(
    path: manifestURL.path, maximumBytes: trainManifestBytes,
    unreadable: { _ in failure }, oversized: { failure }),
    let manifest = bytes.withUnsafeBytes({ TrainManifest(decoding: $0) })
  else { throw failure }
  return manifest
}

private func streamDigest(_ handle: FileHandle) throws -> (Digest256, UInt64) {
  var hash = SHA256()
  var total: UInt64 = 0
  while true {
    let piece = try readChunk(handle, count: 1024 * 1024)
    if piece.isEmpty { break }
    piece.withUnsafeBytes { hash.update($0) }
    total += UInt64(piece.count)
  }
  return (hash.finish(), total)
}

private enum CopyObjectFailure: Error {
  case read
  case write
}

private func writeObjectStream(
  _ output: FileHandle, source: FileHandle, expectedBytes: UInt64, packageHash: inout SHA256
) throws -> (digest: Digest256, bytes: UInt64) {
  var objectHash = SHA256()
  var total: UInt64 = 0
  while total < expectedBytes {
    let amount = min(UInt64(1024 * 1024), expectedBytes - total)
    let piece: Data
    do { piece = try readChunk(source, count: Int(amount)) }
    catch { throw CopyObjectFailure.read }
    if piece.isEmpty { break }
    piece.withUnsafeBytes { bytes in
      packageHash.update(bytes)
      objectHash.update(bytes)
    }
    do { try output.write(contentsOf: piece) }
    catch { throw CopyObjectFailure.write }
    total += UInt64(piece.count)
  }
  if total == expectedBytes {
    let extra: Data
    do { extra = try readChunk(source, count: 1) }
    catch { throw CopyObjectFailure.read }
    if !extra.isEmpty { total += 1 }
  }
  return (objectHash.finish(), total)
}

// Separating the copy from the packing loop lets the mutation contract be
// exercised directly: the bytes that reached the artifact, not the bytes an
// earlier hashing pass saw, are the bytes the index must name.
func copyPublicationObject(
  source: FileHandle, output: FileHandle, entry: TrainPackageEntry, packageHash: inout SHA256
) throws {
  let copied = try writeObjectStream(
    output, source: source, expectedBytes: entry.size, packageHash: &packageHash)
  guard copied.bytes == entry.size, copied.digest == entry.digest else {
    throw TrainPackageArchiveError.objectChanged(entry.path)
  }
}

/// Pack a publication directory into one reproducible train package
/// archive. Every publication object is hashed once; each distinct object
/// identity is then copied once, in streaming passes, so no image object is
/// ever held whole and a byte-identical slot image does not double the
/// artifact. The copy pass proves the bytes written are still the indexed
/// bytes, refusing a changed publication object rather than emitting an
/// inconsistent artifact. The
/// output must not exist; its bytes are synchronized below a temporary
/// sibling and moved into place only when complete. The train metadata in
/// the header comes from the root edition's decoded manifest, so the
/// artifact is self-describing without trusting its filename.
@discardableResult
public func packTrainPublication(directory: String, output: String) throws -> TrainPackageContents {
  return try packTrainPublication(
    directory: directory, output: output, formatVersion: trainPackageFormatVersion)
}

/// Pack in one supported archive format. Version 2 is the current output
/// contract; version 1 remains implementable so exact validation of a
/// historical canonical release can reproduce the format that release used.
@discardableResult
func packTrainPublication(
  directory: String, output: String, formatVersion: UInt64
) throws -> TrainPackageContents {
  guard formatVersion == 1 || formatVersion == 2 else {
    throw TrainPackageArchiveError.notPublication("unsupported archive format version")
  }
  let root = URL(fileURLWithPath: directory, isDirectory: true)
  let manifest = try publicationTrain(root)
  let paths = try publicationObjectPaths(root)
  guard !paths.isEmpty, paths.count <= trainPackageMaximumEntries else {
    throw TrainPackageArchiveError.notPublication("object count is outside the archive's capacity")
  }

  var entries: [TrainPackageEntry] = []
  entries.reserveCapacity(paths.count)
  var extentOffsets: [TrainPackageObjectKey: UInt64] = [:]
  var dataOffset: UInt64 = 0
  for path in paths {
    let url = objectFileURL(root, path)
    guard let handle = try? FileHandle(forReadingFrom: url) else {
      throw TrainPackageArchiveError.unreadable(path)
    }
    let hashed: (Digest256, UInt64)
    do {
      hashed = try streamDigest(handle)
      try handle.close()
    } catch {
      try? handle.close()
      throw TrainPackageArchiveError.unreadable(path)
    }
    let key = TrainPackageObjectKey(size: hashed.1, digest: hashed.0)
    let objectOffset: UInt64
    if formatVersion == 2, let existing = extentOffsets[key] {
      objectOffset = existing
    } else {
      objectOffset = dataOffset
      extentOffsets[key] = objectOffset
      let advanced = dataOffset.addingReportingOverflow(hashed.1)
      guard !advanced.overflow else {
        throw TrainPackageArchiveError.notPublication("objects exceed the archive's capacity")
      }
      dataOffset = advanced.partialValue
    }
    entries.append(
      TrainPackageEntry(path: path, size: hashed.1, digest: hashed.0, dataOffset: objectOffset))
  }

  var atomicOutput: AtomicFileOutput
  do { atomicOutput = try openAtomicFileOutput(output) }
  catch AtomicOutputError.conflict { throw TrainPackageArchiveError.outputConflict(output) }
  catch { throw TrainPackageArchiveError.unwritable(output) }
  var finished = false
  defer { if !finished { atomicOutput.abandon() } }
  let outputHandle = atomicOutput.handle
  var written: UInt64 = 0
  do {
    var hash = SHA256()
    var header = [UInt8](repeating: 0, count: trainPackageHeaderBytes)
    header[0] = 0x54
    header[1] = 0x50
    header[2] = 0x4B
    header[3] = 0x31
    writeWord(&header, at: 4, value: formatVersion, count: 4)
    writeWord(&header, at: 8, value: UInt64(entries.count), count: 8)
    header[16] = manifest.train.year
    header[17] = manifest.train.month
    header[18] = manifest.train.week
    writeWord(&header, at: 24, value: manifest.securityVersion, count: 8)
    for index in 0..<32 { header[32 + index] = manifest.targetRoot.byte(index) }
    var indexBytes = header
    for entry in entries {
      var record = [UInt8](repeating: 0, count: trainPackageRecordBytes)
      writeWord(&record, at: 0, value: entry.size, count: 8)
      for index in 0..<32 { record[8 + index] = entry.digest.byte(index) }
      writeWord(&record, at: 40, value: entry.dataOffset, count: 8)
      let pathBytes = Array(entry.path.utf8)
      writeWord(&record, at: 48, value: UInt64(pathBytes.count), count: 2)
      for index in 0..<pathBytes.count { record[50 + index] = pathBytes[index] }
      indexBytes += record
    }
    indexBytes.withUnsafeBytes { hash.update($0) }
    try outputHandle.write(contentsOf: indexBytes)
    written += UInt64(indexBytes.count)

    var copiedExtents = Set<TrainPackageObjectKey>()
    for entry in entries {
      if formatVersion == 2,
        !copiedExtents.insert(TrainPackageObjectKey(entry: entry)).inserted
      { continue }
      let url = objectFileURL(root, entry.path)
      guard let source = try? FileHandle(forReadingFrom: url) else {
        throw TrainPackageArchiveError.unreadable(entry.path)
      }
      do {
        try copyPublicationObject(source: source, output: outputHandle, entry: entry, packageHash: &hash)
        try source.close()
      } catch CopyObjectFailure.read {
        try? source.close()
        throw TrainPackageArchiveError.unreadable(entry.path)
      } catch CopyObjectFailure.write {
        try? source.close()
        throw TrainPackageArchiveError.unwritable(output)
      } catch let error as TrainPackageArchiveError {
        try? source.close()
        throw error
      } catch {
        try? source.close()
        throw TrainPackageArchiveError.unreadable(entry.path)
      }
      written += entry.size
    }
    var trailer = [UInt8](repeating: 0, count: trainPackageTrailerBytes)
    var wholeHash = hash
    let packageDigest = hash.finish()
    for index in 0..<32 { trailer[index] = packageDigest.byte(index) }
    try outputHandle.write(contentsOf: trailer)
    trailer.withUnsafeBytes { wholeHash.update($0) }
    let wholePackageDigest = wholeHash.finish()
    written += UInt64(trainPackageTrailerBytes)
    do { try atomicOutput.finish() }
    catch { throw TrainPackageArchiveError.unwritable(output) }
    finished = true
    return TrainPackageContents(
      train: manifest.train, securityVersion: manifest.securityVersion,
      systemRoot: manifest.targetRoot, entries: entries, packageDigest: packageDigest,
      packageBytes: written, wholePackageDigest: wholePackageDigest)
  } catch let error as TrainPackageArchiveError {
    throw error
  } catch {
    throw TrainPackageArchiveError.unwritable(output)
  }
}

/// The archive format version of a readable TPK1 header, without trusting
/// the rest of the file. Exact release validation uses this only to choose
/// which already supported canonical spelling it must reproduce; the full
/// parser still authenticates the archive before that choice is used.
func trainPackageArchiveFormatVersion(path: String) -> UInt64? {
  guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)),
    let header = try? handle.read(upToCount: 8), header.count == 8
  else { return nil }
  defer { try? handle.close() }
  return header.withUnsafeBytes { bytes in
    guard bytes[0] == 0x54, bytes[1] == 0x50, bytes[2] == 0x4B, bytes[3] == 0x31
    else { return nil }
    let version = readWord(bytes, at: 4, count: 4)
    return version == 1 || version == 2 ? version : nil
  }
}

private struct ParsedArchive {
  var contents: TrainPackageContents
  var dataStart: UInt64
  var formatVersion: UInt64
  var header: Data
  var records: Data
}

private func parseTrainPackage(path: String) throws -> ParsedArchive {
  let url = URL(fileURLWithPath: path)
  guard let totalBytes = fileSize(path),
    totalBytes >= UInt64(trainPackageHeaderBytes + trainPackageTrailerBytes)
  else { throw TrainPackageArchiveError.malformedArchive("short archive") }
  guard let handle = try? FileHandle(forReadingFrom: url) else {
    throw TrainPackageArchiveError.unreadable(path)
  }
  defer { try? handle.close() }

  guard let headerData = try? readChunk(handle, count: trainPackageHeaderBytes),
    headerData.count == trainPackageHeaderBytes
  else { throw TrainPackageArchiveError.malformedArchive("short header") }
  let parsed = headerData.withUnsafeBytes {
    bytes -> (UInt64, UInt64, UInt8, UInt8, UInt8, UInt64, Digest256) in
    let formatVersion = readWord(bytes, at: 4, count: 4)
    // Bytes 19...23 are the fixed header layout's zero padding between the
    // train fields and the security version; a canonical archive carries
    // nothing there.
    guard bytes[0] == 0x54, bytes[1] == 0x50, bytes[2] == 0x4B, bytes[3] == 0x31,
      formatVersion == 1 || formatVersion == 2,
      bytes[19] == 0, bytes[20] == 0, bytes[21] == 0, bytes[22] == 0, bytes[23] == 0
    else { return (0, 0, 0, 0, 0, 0, .zero) }
    return (
      readWord(bytes, at: 8, count: 8), formatVersion, bytes[16], bytes[17], bytes[18],
      readWord(bytes, at: 24, count: 8), Digest256(bytes, at: 32))
  }
  guard parsed.0 != 0, parsed.0 <= UInt64(trainPackageMaximumEntries) else {
    throw TrainPackageArchiveError.malformedArchive("header")
  }
  let count = Int(parsed.0)
  let indexBytes = UInt64(trainPackageHeaderBytes + count * trainPackageRecordBytes)
  guard totalBytes >= indexBytes + UInt64(trainPackageTrailerBytes) else {
    throw TrainPackageArchiveError.malformedArchive("short index")
  }
  guard let recordsData = try? readChunk(handle, count: count * trainPackageRecordBytes),
    recordsData.count == count * trainPackageRecordBytes
  else { throw TrainPackageArchiveError.malformedArchive("short index") }

  var entries: [TrainPackageEntry] = []
  entries.reserveCapacity(count)
  var expectedOffset: UInt64 = 0
  recordsData.withUnsafeBytes { bytes in
    for entryIndex in 0..<count {
      let base = entryIndex * trainPackageRecordBytes
      let size = readWord(bytes, at: base, count: 8)
      let digest = Digest256(bytes, at: base + 8)
      let offset = readWord(bytes, at: base + 40, count: 8)
      let pathCount = Int(readWord(bytes, at: base + 48, count: 2))
      guard pathCount >= 1, pathCount <= trainPackagePathCapacity else { return }
      var pathBytes = [UInt8]()
      pathBytes.reserveCapacity(pathCount)
      var zeroPadded = true
      for index in 0..<trainPackagePathCapacity {
        let byte = bytes[base + 50 + index]
        if index < pathCount {
          pathBytes.append(byte)
        } else if byte != 0 {
          zeroPadded = false
        }
      }
      // A NUL inside the path bytes is rejected by path validation below.
      guard zeroPadded, let path = String(bytes: pathBytes, encoding: .utf8),
        validTrainPackageObjectPath(path)
      else { return }
      entries.append(
        TrainPackageEntry(path: path, size: size, digest: digest, dataOffset: offset))
    }
  }
  guard entries.count == count else {
    throw TrainPackageArchiveError.malformedArchive("index")
  }
  // Canonical archives order records by path bytes. They also form one
  // filesystem namespace: because records denote files and their parent
  // directories are implicit, no earlier file may be a path component of a
  // later file. Such an archive cannot be the canonical packing of any
  // publication tree, even when its index arithmetic and digests agree.
  var filePaths = Set<String>()
  for entry in entries {
    var prefix = ""
    for component in entry.path.split(separator: "/", omittingEmptySubsequences: false).dropLast() {
      if !prefix.isEmpty { prefix += "/" }
      prefix += String(component)
      guard !filePaths.contains(prefix) else {
        throw TrainPackageArchiveError.malformedArchive("namespace conflict")
      }
    }
    filePaths.insert(entry.path)
  }

  // Version 1 packs one object per record back to back. Version 2 assigns
  // one contiguous extent when an object identity first appears and requires
  // every later record of that identity to repeat exactly that extent;
  // anything else is not an output of this packaging and the reader must not
  // guess at its layout.
  var extentOffsets: [TrainPackageObjectKey: UInt64] = [:]
  for index in 0..<entries.count {
    let entry = entries[index]
    if index != 0 {
      let before = Array(entries[index - 1].path.utf8)
      let after = Array(entry.path.utf8)
      guard before.lexicographicallyPrecedes(after) else {
        throw TrainPackageArchiveError.malformedArchive("non-canonical ordering")
      }
    }
    let allocatesExtent: Bool
    if parsed.1 == 2 {
      let key = TrainPackageObjectKey(entry: entry)
      if let aliasedOffset = extentOffsets[key] {
        guard entry.dataOffset == aliasedOffset else {
          throw TrainPackageArchiveError.malformedArchive("non-canonical data offsets")
        }
        allocatesExtent = false
      } else {
        guard entry.dataOffset == expectedOffset else {
          throw TrainPackageArchiveError.malformedArchive("non-canonical data offsets")
        }
        extentOffsets[key] = entry.dataOffset
        allocatesExtent = true
      }
    } else {
      guard entry.dataOffset == expectedOffset else {
        throw TrainPackageArchiveError.malformedArchive("non-canonical data offsets")
      }
      allocatesExtent = true
    }
    if allocatesExtent {
      let advanced = expectedOffset.addingReportingOverflow(entry.size)
      guard !advanced.overflow else {
        throw TrainPackageArchiveError.malformedArchive("size")
      }
      expectedOffset = advanced.partialValue
    }
  }
  let dataEnd = indexBytes.addingReportingOverflow(expectedOffset)
  let expectedTotal = dataEnd.partialValue.addingReportingOverflow(
    UInt64(trainPackageTrailerBytes))
  guard !dataEnd.overflow, !expectedTotal.overflow, totalBytes == expectedTotal.partialValue else {
    throw TrainPackageArchiveError.malformedArchive("size")
  }
  guard let train = TarwinTrainVersion(year: parsed.2, month: parsed.3, week: parsed.4) else {
    throw TrainPackageArchiveError.malformedArchive("train version")
  }
  return ParsedArchive(
    contents: TrainPackageContents(
      train: train, securityVersion: parsed.5, systemRoot: parsed.6, entries: entries,
      packageDigest: .zero, packageBytes: totalBytes),
    dataStart: indexBytes, formatVersion: parsed.1, header: headerData, records: recordsData)
}

/// Verify a train package archive in one streaming pass over its large object
/// bytes: the bounded header and index are reread into that same authenticated
/// pass rather than trusted from the separate structural parse, while every
/// object extent is read once. Verification therefore stays linear in archive
/// size without holding an image in memory. Returns the archive's contents
/// with its digest filled in.
@discardableResult
public func verifyTrainPackage(path: String) throws -> TrainPackageContents {
  try verifyTrainPackage(path: path, beforeVerificationRead: {})
}

/// Verify an archive, with `beforeVerificationRead` internal test machinery
/// running after the structural parse and before the authenticated streaming
/// pass. The pass rereads the bounded header and index rather than hashing the
/// bytes parsing happened to see: without that reread, replacing those small
/// records between the passes could make one archive's train facts attest
/// another archive's object bytes.
@discardableResult
func verifyTrainPackage(
  path: String, beforeVerificationRead: () throws -> Void
) throws -> TrainPackageContents {
  let parsed = try parseTrainPackage(path: path)
  try beforeVerificationRead()
  let url = URL(fileURLWithPath: path)
  guard let handle = try? FileHandle(forReadingFrom: url) else {
    throw TrainPackageArchiveError.unreadable(path)
  }
  defer { try? handle.close() }

  func readPiece(_ amount: UInt64) throws -> Data {
    let piece: Data
    do { piece = try readChunk(handle, count: Int(amount)) } catch {
      throw TrainPackageArchiveError.unreadable(path)
    }
    guard UInt64(piece.count) == amount else {
      throw TrainPackageArchiveError.malformedArchive("short read")
    }
    return piece
  }

  let objectEnd = parsed.contents.packageBytes - UInt64(trainPackageTrailerBytes)
  var hash = SHA256()
  let verifiedHeader = try readPiece(UInt64(trainPackageHeaderBytes))
  guard verifiedHeader == parsed.header else {
    throw TrainPackageArchiveError.archiveChanged("header")
  }
  verifiedHeader.withUnsafeBytes { hash.update($0) }
  let verifiedRecords = try readPiece(UInt64(parsed.records.count))
  guard verifiedRecords == parsed.records else {
    throw TrainPackageArchiveError.archiveChanged("index")
  }
  verifiedRecords.withUnsafeBytes { hash.update($0) }
  var position = parsed.dataStart

  // Stored extents are canonical and
  // contiguous; in version 2 that means each object identity is verified at
  // its first record while aliased records share the proof rather than
  // rereading the extent. Object digests and the whole-package digest share
  // one sequential pass over the data. Remember a mismatch instead of
  // throwing it immediately: a package whose trailer does not reproduce is
  // a package-digest failure first, while an attacker who rewrote the trailer
  // is still held to every indexed object digest.
  let verificationEntries: [TrainPackageEntry]
  if parsed.formatVersion == 2 {
    var seenExtents = Set<TrainPackageObjectKey>()
    verificationEntries = parsed.contents.entries.filter {
      seenExtents.insert(TrainPackageObjectKey(entry: $0)).inserted
    }
  } else {
    verificationEntries = parsed.contents.entries
  }
  var firstObjectMismatch: String?
  for entry in verificationEntries {
    var objectHash = SHA256()
    var remaining = entry.size
    while remaining != 0 {
      let amount = min(UInt64(1024 * 1024), remaining)
      let piece = try readPiece(amount)
      piece.withUnsafeBytes { bytes in
        hash.update(bytes)
        objectHash.update(bytes)
      }
      position += amount
      remaining -= amount
    }
    if objectHash.finish() != entry.digest, firstObjectMismatch == nil {
      firstObjectMismatch = entry.path
    }
  }
  guard position == objectEnd else {
    throw TrainPackageArchiveError.malformedArchive("size")
  }
  guard let trailerData = try? readChunk(handle, count: trainPackageTrailerBytes),
    trailerData.count == trainPackageTrailerBytes
  else { throw TrainPackageArchiveError.malformedArchive("short trailer") }
  let trailerDigest = trailerData.withUnsafeBytes { Digest256($0, at: 0) }
  var wholeHash = hash
  trailerData.withUnsafeBytes { wholeHash.update($0) }
  let wholePackageDigest = wholeHash.finish()
  let packageDigest = hash.finish()
  guard packageDigest == trailerDigest else {
    throw TrainPackageArchiveError.packageDigestMismatch
  }
  if let object = firstObjectMismatch {
    throw TrainPackageArchiveError.objectDigestMismatch(object)
  }
  var contents = parsed.contents
  contents.packageDigest = packageDigest
  contents.wholePackageDigest = wholePackageDigest
  return contents
}

private func updateTreeDigestWord(_ hash: inout SHA256, _ value: UInt64) {
  var frame = [UInt8](repeating: 0, count: 8)
  for index in 0..<8 { frame[index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
  frame.withUnsafeBytes { hash.update($0) }
}

private func updateTreeDigestBytes(_ hash: inout SHA256, _ bytes: [UInt8]) {
  bytes.withUnsafeBytes { hash.update($0) }
}

private func updateTreeDigestEntryHeader(
  _ hash: inout SHA256, path: String, size: UInt64
) {
  let pathBytes = Array(path.utf8)
  updateTreeDigestWord(&hash, UInt64(pathBytes.count))
  updateTreeDigestBytes(&hash, pathBytes)
  updateTreeDigestWord(&hash, size)
}

/// Verify an archive and extract its objects into a directory, reproducing
/// the original publication tree byte for byte. The directory must not
/// exist: extraction never merges into or overwrites existing content. Object
/// and parent paths that this host filesystem resolves onto one another are
/// refused rather than merged, because the archive namespace is byte-exact
/// even on case-insensitive or normalizing filesystems. The tree is written
/// below a temporary sibling and moved into place only when every object is
/// complete.
@discardableResult
public func extractTrainPackage(path: String, directory: String) throws -> TrainPackageContents {
  try extractTrainPackage(path: path, directory: directory, durable: true)
}

/// Extract an archive, choosing whether the output boundary itself needs the
/// package's power-cut durability barrier. Validation scratch extractions and
/// objects inside a larger staging tree do not: the former never become an
/// output and the latter are synchronized at their outer publication boundary.
@discardableResult
func extractTrainPackage(
  path: String, directory: String, durable: Bool
) throws -> TrainPackageContents {
  var contents = try verifyTrainPackage(path: path)
  let root = URL(fileURLWithPath: directory, isDirectory: true)
  guard !atomicOutputExists(at: root) else {
    throw TrainPackageArchiveError.extractionConflict(directory)
  }
  let stagingRoot = atomicStagingURL(for: root)
  var moved = false
  defer { if !moved { try? FileManager.default.removeItem(at: stagingRoot) } }
  do {
    try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
  } catch { throw TrainPackageArchiveError.unwritable(directory) }

  guard let source = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
    throw TrainPackageArchiveError.unreadable(path)
  }
  defer { try? source.close() }
  let dataStart = UInt64(trainPackageHeaderBytes + contents.entries.count * trainPackageRecordBytes)
  var treeHash = SHA256()
  // Domain-separate the logical publication-tree transcript from every whole
  // archive digest. Entry order is already canonical archive order, and each
  // object's declared size is framed before its bytes, so concatenated object
  // data cannot shift a record boundary without changing the digest input.
  updateTreeDigestBytes(&treeHash, Array("TPK1-extracted-tree\0".utf8))
  updateTreeDigestWord(&treeHash, UInt64(contents.entries.count))
  var extractionNamespace = ExtractionNamespace()
  for entry in contents.entries {
    updateTreeDigestEntryHeader(&treeHash, path: entry.path, size: entry.size)
    let target = objectFileURL(stagingRoot, entry.path)
    try extractionNamespace.requireDirectory(
      root: stagingRoot, path: archiveParentPath(entry.path))
    try extractionNamespace.requireDistinctObject(root: stagingRoot, path: entry.path)
    guard FileManager.default.createFile(atPath: target.path, contents: nil),
      let output = try? FileHandle(forWritingTo: target)
    else { throw TrainPackageArchiveError.unwritable(entry.path) }
    do { try source.seek(toOffset: dataStart + entry.dataOffset) } catch {
      try? output.close()
      throw TrainPackageArchiveError.unreadable(path)
    }
    var remaining = entry.size
    var extractedHash = SHA256()
    do {
      while remaining != 0 {
        let amount = min(UInt64(1024 * 1024), remaining)
        let piece = try readChunk(source, count: Int(amount))
        guard UInt64(piece.count) == amount else {
          throw TrainPackageArchiveError.malformedArchive("short object " + entry.path)
        }
        piece.withUnsafeBytes {
          extractedHash.update($0)
          treeHash.update($0)
        }
        try output.write(contentsOf: piece)
        remaining -= amount
      }
      // Verification and extraction are separate passes over the archive so a
      // multi-gigabyte image is never held in memory. Hashing the bytes as
      // they are written keeps those passes bound together: an archive object
      // replaced after verification cannot become extraction output merely
      // because its first pass authenticated.
      guard extractedHash.finish() == entry.digest else {
        throw TrainPackageArchiveError.objectDigestMismatch(entry.path)
      }
      try output.close()
    } catch let error as TrainPackageArchiveError {
      try? output.close()
      throw error
    } catch {
      try? output.close()
      throw TrainPackageArchiveError.unwritable(entry.path)
    }
  }
  if durable {
    guard moveAtomicTreeIntoPlace(staging: stagingRoot, final: root) else {
      throw TrainPackageArchiveError.unwritable(directory)
    }
  } else {
    do { try FileManager.default.moveItem(at: stagingRoot, to: root) }
    catch { throw TrainPackageArchiveError.unwritable(directory) }
  }
  moved = true
  contents.extractedTreeDigest = treeHash.finish()
  return contents
}

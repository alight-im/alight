import Foundation
import TarwinBoot
import TarwinImage
import TarwinUpdate

// Train release catalogs (TRC1): the small discovery record release
// automation publishes as `catalog.trc` at a mirror root when more than one
// train or kernel architecture is available. A catalog entry names one
// release prefix. The prefix is a layout contract: `<prefix>train.trm` is
// the canonical TRM1 metadata whose bytes the entry binds, and
// `<prefix>objects/` is the exact train object tree `mirrorstage` produces;
// a device uses that object-tree prefix as its `HttpTrainSource` prefix. A
// client can therefore select an entry for its
// architecture and security rules, fetch the small metadata record, make an
// update decision and only then download train objects.
//
// | Offset | Field |
// | --- | --- |
// | 0 | magic `54 52 43 31` ("TRC1"), `u32` format version 1 |
// | 8 | `u64` entry count (1...1024) |
// | 16 | entry records in canonical order |
//
// Each entry starts with this 132-byte fixed record:
//
// | Offset | Field |
// | --- | --- |
// | 0 | `u8` train year, month, week; kernel architecture + 1 |
// | 4 | `u64` security version |
// | 12 | `u64` package bytes |
// | 20 | package digest |
// | 52 | target system root |
// | 84 | `u64` metadata bytes |
// | 92 | metadata SHA-256 |
// | 124 | `u64` release-prefix byte count (1...512) |
//
// The release prefix's UTF-8 bytes follow immediately. A prefix starts and
// ends with `/`; its path components contain only ASCII letters, digits,
// `-`, `.`, `_` or `~`, and no component is empty, `.` or `..`. This is a
// URL path rather than a host path, so separators, traversal and host-specific
// spellings cannot enter the publication contract.
//
// Entries are ordered by kernel architecture byte ascending, then train
// version descending, then release-prefix bytes ascending. One catalog is one
// linear release channel: a release prefix may appear once, the same
// architecture and train may appear once, every architecture's security
// version is nonincreasing as entries get older, and one train carries the
// same security version on every
// architecture. Release prefixes are disjoint document namespaces: one
// prefix may not nest inside another, because each prefix carries the fixed
// `train.trm` and `objects/` namespace and overlap would make foreign-object
// validation ambiguous. Input order is therefore irrelevant to emission,
// while the resulting bytes are reproducible on every host. The catalog ends
// with a 32-byte SHA-256 trailer over every preceding byte.
//
// A catalog is discovery evidence, not installation authentication. Its
// metadata digests bind the exact TRM1 bytes, and TRM1 binds package bytes;
// signer authentication remains the end-to-end package validation gate.

public let trainReleaseCatalogFormatVersion: UInt64 = 1
public let trainReleaseCatalogHeaderBytes = 16
public let trainReleaseCatalogFixedRecordBytes = 132
public let trainReleaseCatalogTrailerBytes = 32
public let trainReleaseCatalogMaximumEntries = 1024
public let trainReleaseCatalogMaximumPrefixBytes = 512
/// The largest byte spelling the fixed-width catalog format can encode.
public let trainReleaseCatalogMaximumBytes = trainReleaseCatalogHeaderBytes
  + trainReleaseCatalogMaximumEntries
  * (trainReleaseCatalogFixedRecordBytes + trainReleaseCatalogMaximumPrefixBytes)
  + trainReleaseCatalogTrailerBytes
/// The fixed name of the discovery catalog at a mirror's document root.
public let trainReleaseCatalogObjectName = "catalog.trc"

/// The first way catalog emission or validation fails its contract.
public enum TrainReleaseCatalogError: Error, Equatable, CustomStringConvertible {
  case malformedCatalog(String)
  case catalogDigestMismatch
  case catalogMismatch
  case invalidReleasePrefix(String)
  case duplicateRelease(String)
  case duplicateReleasePrefix(String)
  case nestedReleasePrefix(String)
  case securityRegression(String)
  case trainInconsistent(String)
  case unreadable(String)
  case unwritable(String)
  case outputConflict(String)

  public var description: String {
    switch self {
    case .malformedCatalog(let detail): return "malformed train release catalog: \(detail)"
    case .catalogDigestMismatch: return "train release catalog digest mismatch"
    case .catalogMismatch: return "train release catalog does not reproduce from its metadata"
    case .invalidReleasePrefix(let prefix): return "invalid train release prefix: \(prefix)"
    case .duplicateRelease(let detail): return "duplicate train release catalog entry: \(detail)"
    case .duplicateReleasePrefix(let prefix): return "duplicate train release prefix: \(prefix)"
    case .nestedReleasePrefix(let prefix): return "nested train release prefix: \(prefix)"
    case .securityRegression(let detail): return "train release catalog security regression: \(detail)"
    case .trainInconsistent(let detail): return "train release catalog train inconsistency: \(detail)"
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .outputConflict(let path): return "catalog output exists: \(path)"
    }
  }
}

/// One release a catalog offers. The metadata facts are copied into the
/// fixed record so architecture and anti-rollback selection never require
/// downloading every TRM1 object first; the metadata size and digest bind
/// the exact object at `<prefix>train.trm`.
public struct TrainReleaseCatalogEntry: Equatable {
  public var releasePrefix: String
  public var train: TarwinTrainVersion
  public var securityVersion: UInt64
  public var kernelArchitecture: KernelImageArchitecture
  public var systemRoot: Digest256
  public var packageDigest: Digest256
  public var packageBytes: UInt64
  public var metadataBytes: UInt64
  public var metadataDigest: Digest256

  public init(
    releasePrefix: String, train: TarwinTrainVersion, securityVersion: UInt64,
    kernelArchitecture: KernelImageArchitecture, systemRoot: Digest256,
    packageDigest: Digest256, packageBytes: UInt64,
    metadataBytes: UInt64, metadataDigest: Digest256
  ) {
    self.releasePrefix = releasePrefix
    self.train = train
    self.securityVersion = securityVersion
    self.kernelArchitecture = kernelArchitecture
    self.systemRoot = systemRoot
    self.packageDigest = packageDigest
    self.packageBytes = packageBytes
    self.metadataBytes = metadataBytes
    self.metadataDigest = metadataDigest
  }
}

/// A canonical train release catalog. Entries are in canonical order.
public struct TrainReleaseCatalog: Equatable {
  public var entries: [TrainReleaseCatalogEntry]

  public init(entries: [TrainReleaseCatalogEntry]) {
    self.entries = entries
  }
}

/// The canonical bytes of one metadata object plus the mirror prefix whose
/// release it describes. Keeping the bytes here makes the catalog input
/// self-authenticating: the decoded fields and the object binding cannot be
/// supplied as separate, disagreeing facts.
public struct TrainReleaseCatalogInput: Equatable {
  public var releasePrefix: String
  public var encodedMetadata: [UInt8]

  public init(releasePrefix: String, encodedMetadata: [UInt8]) {
    self.releasePrefix = releasePrefix
    self.encodedMetadata = encodedMetadata
  }
}

/// One metadata file catalog emission reads for one release prefix.
public struct TrainReleaseCatalogSource: Equatable {
  public var releasePrefix: String
  public var metadataPath: String

  public init(releasePrefix: String, metadataPath: String) {
    self.releasePrefix = releasePrefix
    self.metadataPath = metadataPath
  }
}

private func catalogWord(_ bytes: [UInt8], at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

private func writeCatalogWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count { bytes[offset + index] = UInt8((value >> UInt64(index * 8)) & 0xff) }
}

private func copyCatalogDigest(_ digest: Digest256, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<32 { bytes[offset + index] = digest.byte(index) }
}

private func catalogDigest(_ bytes: [UInt8], at offset: Int) -> Digest256 {
  bytes.withUnsafeBytes { Digest256($0, at: offset) }
}

private func catalogArchitectureByte(_ architecture: KernelImageArchitecture) -> UInt8 {
  switch architecture {
  case .aarch64: return 1
  case .x64: return 2
  case .rv64: return 3
  }
}

private func catalogArchitecture(_ byte: UInt8) -> KernelImageArchitecture? {
  switch byte {
  case 1: return .aarch64
  case 2: return .x64
  case 3: return .rv64
  default: return nil
  }
}

private func trainPrecedesCatalog(_ lhs: TarwinTrainVersion, _ rhs: TarwinTrainVersion) -> Bool {
  if lhs.year != rhs.year { return lhs.year < rhs.year }
  if lhs.month != rhs.month { return lhs.month < rhs.month }
  return lhs.week < rhs.week
}

func validCatalogPrefix(_ prefix: String) -> Bool {
  let bytes = Array(prefix.utf8)
  guard bytes.count >= 1, bytes.count <= trainReleaseCatalogMaximumPrefixBytes,
    bytes.first == 0x2f, bytes.last == 0x2f
  else { return false }
  if bytes.count == 1 { return true }
  let inner = bytes.dropFirst().dropLast()
  guard !inner.isEmpty else { return false }
  var component: [UInt8] = []
  var components: [[UInt8]] = []
  for byte in inner {
    if byte == 0x2f {
      components.append(component)
      component.removeAll(keepingCapacity: true)
    } else {
      component.append(byte)
    }
  }
  components.append(component)
  for part in components {
    guard !part.isEmpty else { return false }
    if part == [0x2e] || part == [0x2e, 0x2e] { return false }
    for byte in part {
      let digit = byte >= 0x30 && byte <= 0x39
      let upper = byte >= 0x41 && byte <= 0x5a
      let lower = byte >= 0x61 && byte <= 0x7a
      let punctuation = byte == 0x2d || byte == 0x2e || byte == 0x5f || byte == 0x7e
      guard digit || upper || lower || punctuation else { return false }
    }
  }
  return true
}

private func catalogEntryOrdered(
  _ lhs: TrainReleaseCatalogEntry, _ rhs: TrainReleaseCatalogEntry
) -> Bool {
  let leftArchitecture = catalogArchitectureByte(lhs.kernelArchitecture)
  let rightArchitecture = catalogArchitectureByte(rhs.kernelArchitecture)
  if leftArchitecture != rightArchitecture { return leftArchitecture < rightArchitecture }
  if lhs.train != rhs.train { return trainPrecedesCatalog(rhs.train, lhs.train) }
  let leftPrefix = Array(lhs.releasePrefix.utf8)
  let rightPrefix = Array(rhs.releasePrefix.utf8)
  return leftPrefix.lexicographicallyPrecedes(rightPrefix)
}

private func catalogReleaseName(_ entry: TrainReleaseCatalogEntry) -> String {
  "\(entry.kernelArchitecture) \(entry.train.year).\(entry.train.month).\(entry.train.week)"
}

private func validateCatalogEntries(_ entries: [TrainReleaseCatalogEntry]) throws {
  guard !entries.isEmpty, entries.count <= trainReleaseCatalogMaximumEntries else {
    throw TrainReleaseCatalogError.malformedCatalog("entry count")
  }
  var trainSecurity: [String: UInt64] = [:]
  for entry in entries {
    guard validCatalogPrefix(entry.releasePrefix) else {
      throw TrainReleaseCatalogError.invalidReleasePrefix(entry.releasePrefix)
    }
    let trainName = "\(entry.train.year).\(entry.train.month).\(entry.train.week)"
    if let security = trainSecurity[trainName], security != entry.securityVersion {
      throw TrainReleaseCatalogError.trainInconsistent(trainName)
    }
    trainSecurity[trainName] = entry.securityVersion
  }
  var seen = Set<String>()
  var seenPrefixes = Set<String>()
  for entry in entries {
    guard seenPrefixes.insert(entry.releasePrefix).inserted else {
      throw TrainReleaseCatalogError.duplicateReleasePrefix(entry.releasePrefix)
    }
    let trainName = "\(entry.train.year).\(entry.train.month).\(entry.train.week)"
    let key = "\(catalogArchitectureByte(entry.kernelArchitecture)):\(trainName)"
    guard seen.insert(key).inserted else {
      throw TrainReleaseCatalogError.duplicateRelease(catalogReleaseName(entry))
    }
  }
  let orderedPrefixes = entries.map(\.releasePrefix).sorted()
  for index in 1..<orderedPrefixes.count
  where orderedPrefixes[index].hasPrefix(orderedPrefixes[index - 1]) {
    throw TrainReleaseCatalogError.nestedReleasePrefix(orderedPrefixes[index - 1])
  }
  for index in 1..<entries.count {
    guard catalogEntryOrdered(entries[index - 1], entries[index]) else {
      throw TrainReleaseCatalogError.malformedCatalog("non-canonical ordering")
    }
  }
  var architecture: UInt8?
  var newestSecurity: UInt64?
  for entry in entries {
    let byte = catalogArchitectureByte(entry.kernelArchitecture)
    if architecture != byte {
      architecture = byte
      newestSecurity = entry.securityVersion
      continue
    }
    if let newest = newestSecurity, entry.securityVersion > newest {
      throw TrainReleaseCatalogError.securityRegression(catalogReleaseName(entry))
    }
    newestSecurity = entry.securityVersion
  }
}

/// Construct the canonical catalog of metadata inputs. Input order is not
/// publication order; sorting and channel invariants are part of derivation.
public func makeTrainReleaseCatalog(
  inputs: [TrainReleaseCatalogInput]
) throws -> TrainReleaseCatalog {
  var entries: [TrainReleaseCatalogEntry] = []
  entries.reserveCapacity(inputs.count)
  for input in inputs {
    let metadata = try decodeTrainReleaseMetadata(input.encodedMetadata)
    var hash = SHA256()
    input.encodedMetadata.withUnsafeBytes { hash.update($0) }
    entries.append(
      TrainReleaseCatalogEntry(
        releasePrefix: input.releasePrefix,
        train: metadata.train,
        securityVersion: metadata.securityVersion,
        kernelArchitecture: metadata.kernelArchitecture,
        systemRoot: metadata.systemRoot,
        packageDigest: metadata.packageDigest,
        packageBytes: metadata.packageBytes,
        metadataBytes: UInt64(input.encodedMetadata.count),
        metadataDigest: hash.finish()))
  }
  let ordered = entries.sorted { catalogEntryOrdered($0, $1) }
  try validateCatalogEntries(ordered)
  return TrainReleaseCatalog(entries: ordered)
}

/// The canonical byte encoding of a train release catalog.
public func encodeTrainReleaseCatalog(_ catalog: TrainReleaseCatalog) -> [UInt8] {
  var size = trainReleaseCatalogHeaderBytes + trainReleaseCatalogTrailerBytes
  for entry in catalog.entries {
    size += trainReleaseCatalogFixedRecordBytes + Array(entry.releasePrefix.utf8).count
  }
  var bytes = [UInt8](repeating: 0, count: size)
  bytes[0] = 0x54
  bytes[1] = 0x52
  bytes[2] = 0x43
  bytes[3] = 0x31
  writeCatalogWord(&bytes, at: 4, value: trainReleaseCatalogFormatVersion, count: 4)
  writeCatalogWord(&bytes, at: 8, value: UInt64(catalog.entries.count), count: 8)
  var offset = trainReleaseCatalogHeaderBytes
  for entry in catalog.entries {
    bytes[offset] = entry.train.year
    bytes[offset + 1] = entry.train.month
    bytes[offset + 2] = entry.train.week
    bytes[offset + 3] = catalogArchitectureByte(entry.kernelArchitecture)
    writeCatalogWord(&bytes, at: offset + 4, value: entry.securityVersion, count: 8)
    writeCatalogWord(&bytes, at: offset + 12, value: entry.packageBytes, count: 8)
    copyCatalogDigest(entry.packageDigest, into: &bytes, at: offset + 20)
    copyCatalogDigest(entry.systemRoot, into: &bytes, at: offset + 52)
    writeCatalogWord(&bytes, at: offset + 84, value: entry.metadataBytes, count: 8)
    copyCatalogDigest(entry.metadataDigest, into: &bytes, at: offset + 92)
    let prefix = Array(entry.releasePrefix.utf8)
    writeCatalogWord(&bytes, at: offset + 124, value: UInt64(prefix.count), count: 8)
    let prefixStart = offset + trainReleaseCatalogFixedRecordBytes
    bytes.replaceSubrange(prefixStart..<(prefixStart + prefix.count), with: prefix)
    offset += trainReleaseCatalogFixedRecordBytes + prefix.count
  }
  var hash = SHA256()
  bytes[0..<bytes.count - trainReleaseCatalogTrailerBytes].withUnsafeBytes { hash.update($0) }
  copyCatalogDigest(hash.finish(), into: &bytes, at: bytes.count - trainReleaseCatalogTrailerBytes)
  return bytes
}

/// Parse a train release catalog, demanding canonical ordering, exact record
/// placement, valid release prefixes, channel invariants and the trailing
/// digest over every preceding byte.
public func decodeTrainReleaseCatalog(_ bytes: [UInt8]) throws -> TrainReleaseCatalog {
  guard bytes.count >= trainReleaseCatalogHeaderBytes + trainReleaseCatalogTrailerBytes
  else { throw TrainReleaseCatalogError.malformedCatalog("short record") }
  guard bytes[0] == 0x54, bytes[1] == 0x52, bytes[2] == 0x43, bytes[3] == 0x31,
    catalogWord(bytes, at: 4, count: 4) == trainReleaseCatalogFormatVersion
  else { throw TrainReleaseCatalogError.malformedCatalog("header") }
  let count = catalogWord(bytes, at: 8, count: 8)
  guard count >= 1, count <= UInt64(trainReleaseCatalogMaximumEntries) else {
    throw TrainReleaseCatalogError.malformedCatalog("entry count")
  }
  var hash = SHA256()
  bytes[0..<bytes.count - trainReleaseCatalogTrailerBytes].withUnsafeBytes { hash.update($0) }
  guard hash.finish() == catalogDigest(bytes, at: bytes.count - trainReleaseCatalogTrailerBytes)
  else { throw TrainReleaseCatalogError.catalogDigestMismatch }

  let bodyEnd = bytes.count - trainReleaseCatalogTrailerBytes
  var offset = trainReleaseCatalogHeaderBytes
  var entries: [TrainReleaseCatalogEntry] = []
  entries.reserveCapacity(Int(count))
  for _ in 0..<count {
    guard offset + trainReleaseCatalogFixedRecordBytes <= bodyEnd else {
      throw TrainReleaseCatalogError.malformedCatalog("truncated entry")
    }
    guard let train = TarwinTrainVersion(
      year: bytes[offset], month: bytes[offset + 1], week: bytes[offset + 2]),
      let architecture = catalogArchitecture(bytes[offset + 3])
    else { throw TrainReleaseCatalogError.malformedCatalog("entry header") }
    let prefixBytes = catalogWord(bytes, at: offset + 124, count: 8)
    guard prefixBytes >= 1, prefixBytes <= UInt64(trainReleaseCatalogMaximumPrefixBytes)
    else { throw TrainReleaseCatalogError.malformedCatalog("release prefix length") }
    let prefixEnd = offset + trainReleaseCatalogFixedRecordBytes + Int(prefixBytes)
    guard prefixEnd <= bodyEnd else {
      throw TrainReleaseCatalogError.malformedCatalog("truncated release prefix")
    }
    let prefixStart = offset + trainReleaseCatalogFixedRecordBytes
    guard let prefix = String(bytes: bytes[prefixStart..<prefixEnd], encoding: .utf8)
    else { throw TrainReleaseCatalogError.malformedCatalog("release prefix encoding") }
    entries.append(
      TrainReleaseCatalogEntry(
        releasePrefix: prefix,
        train: train,
        securityVersion: catalogWord(bytes, at: offset + 4, count: 8),
        kernelArchitecture: architecture,
        systemRoot: catalogDigest(bytes, at: offset + 52),
        packageDigest: catalogDigest(bytes, at: offset + 20),
        packageBytes: catalogWord(bytes, at: offset + 12, count: 8),
        metadataBytes: catalogWord(bytes, at: offset + 84, count: 8),
        metadataDigest: catalogDigest(bytes, at: offset + 92)))
    offset = prefixEnd
  }
  guard offset == bodyEnd else { throw TrainReleaseCatalogError.malformedCatalog("size") }
  try validateCatalogEntries(entries)
  return TrainReleaseCatalog(entries: entries)
}

/// Verify that a catalog object is well formed and authentic to its own
/// bytes, returning what it establishes.
public func verifyTrainReleaseCatalog(path: String) throws -> TrainReleaseCatalog {
  try decodeTrainReleaseCatalog(readBoundedSmallObject(
    path: path, maximumBytes: trainReleaseCatalogMaximumBytes,
    unreadable: { TrainReleaseCatalogError.unreadable($0) },
    oversized: { TrainReleaseCatalogError.malformedCatalog("size") }))
}

private func readCatalogMetadataInput(
  source: TrainReleaseCatalogSource
) throws -> TrainReleaseCatalogInput {
  let bytes = try readBoundedSmallObject(
    path: source.metadataPath, maximumBytes: trainReleaseMetadataMaximumBytes,
    unreadable: { TrainReleaseCatalogError.unreadable($0) },
    oversized: { TrainReleaseCatalogError.malformedCatalog("metadata size") })
  return TrainReleaseCatalogInput(
    releasePrefix: source.releasePrefix, encodedMetadata: bytes)
}

private func makeCatalogFromSources(
  _ sources: [TrainReleaseCatalogSource]
) throws -> TrainReleaseCatalog {
  var inputs: [TrainReleaseCatalogInput] = []
  inputs.reserveCapacity(sources.count)
  for source in sources { inputs.append(try readCatalogMetadataInput(source: source)) }
  return try makeTrainReleaseCatalog(inputs: inputs)
}

/// Emit the canonical catalog of verified TRM1 metadata objects. The output
/// never replaces an existing file and appears under its final name only
/// after its complete bytes are synchronized.
@discardableResult
public func emitTrainReleaseCatalog(
  sources: [TrainReleaseCatalogSource], output: String
) throws -> TrainReleaseCatalog {
  let catalog = try makeCatalogFromSources(sources)
  let encoded = encodeTrainReleaseCatalog(catalog)
  var file: AtomicFileOutput
  do { file = try openAtomicFileOutput(output) }
  catch AtomicOutputError.conflict { throw TrainReleaseCatalogError.outputConflict(output) }
  catch { throw TrainReleaseCatalogError.unwritable(output) }
  var finished = false
  defer { if !finished { file.abandon() } }
  do { try file.handle.write(contentsOf: Data(encoded)) }
  catch { throw TrainReleaseCatalogError.unwritable(output) }
  do { try file.finish() }
  catch { throw TrainReleaseCatalogError.unwritable(output) }
  finished = true
  return catalog
}

/// Validate a served or stored catalog by deriving the canonical catalog
/// from the same metadata objects again and comparing the complete bytes.
@discardableResult
public func checkTrainReleaseCatalog(
  catalog path: String, sources: [TrainReleaseCatalogSource]
) throws -> TrainReleaseCatalog {
  let catalog = try verifyTrainReleaseCatalog(path: path)
  let reproduced = try makeCatalogFromSources(sources)
  let bytes = try readBoundedSmallObject(
    path: path, maximumBytes: trainReleaseCatalogMaximumBytes,
    unreadable: { TrainReleaseCatalogError.unreadable($0) },
    oversized: { TrainReleaseCatalogError.malformedCatalog("size") })
  guard bytes == encodeTrainReleaseCatalog(reproduced)
  else { throw TrainReleaseCatalogError.catalogMismatch }
  return catalog
}

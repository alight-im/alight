import Foundation
import TarwinUpdate

// Complete mirror release document trees. `mirrorstage` prepares the object
// payload of one train, but the mirror root a device discovers is larger:
// the fixed discovery catalog `catalog.trc`, then for every catalog release
// prefix the canonical `<prefix>train.trm` metadata object and the exact
// train object tree at `<prefix>objects/`. These operations stage and
// validate that whole document tree rather than leaving operators to assemble
// three separately correct pieces into an incorrect namespace.
//
// Every package authenticates end to end before the output root appears.
// Metadata is derived from the same digest-bound extraction that is staged or
// byte-compared, never from a second copy of the package, and the catalog is
// derived from those exact metadata bytes. Release prefixes are disjoint URL
// namespaces, so no release can appear inside another release's fixed
// `train.trm`/`objects/` contract. A mirror tree is exact: foreign files,
// foreign directories, metadata spill, links and non-regular objects fail
// validation rather than being uploaded as part of the machine contract.

/// The first way complete mirror release staging or validation fails outside
/// the package, catalog, metadata and object-layout contracts it composes.
public enum TrainMirrorReleaseError: Error, Equatable, CustomStringConvertible {
  case invalidArguments(String)
  case outputConflict(String)
  case notDirectory(String)
  case unreadable(String)
  case unwritable(String)
  case metadataMismatch(String)
  case catalogMismatch

  public var description: String {
    switch self {
    case .invalidArguments(let detail): return "invalid mirror release arguments: \(detail)"
    case .outputConflict(let path): return "mirror release output exists: \(path)"
    case .notDirectory(let path): return "mirror release root is not a directory: \(path)"
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .metadataMismatch(let prefix):
      return "mirror release metadata at \(prefix)train.trm does not reproduce"
    case .catalogMismatch: return "mirror release catalog does not reproduce from its releases"
    }
  }
}

/// One authenticated train package and the mirror URL prefix it is published
/// under. The prefix is the catalog layout prefix, never a host path.
/// `revocations` is this train's canonical TRV1 member when the release
/// population does not share one member; nil inherits the operation-wide
/// validation option, or the train's empty member when that is nil too.
public struct TrainMirrorReleaseSource: Equatable {
  public var releasePrefix: String
  public var packagePath: String
  public var revocations: [UInt8]?

  public init(releasePrefix: String, packagePath: String, revocations: [UInt8]? = nil) {
    self.releasePrefix = releasePrefix
    self.packagePath = packagePath
    self.revocations = revocations
  }
}

/// What staging or validating a complete mirror release tree established.
public struct TrainMirrorReleaseReport: Equatable {
  /// The canonical discovery catalog, in canonical entry order.
  public var catalog: TrainReleaseCatalog
  /// Authenticated train reports in the catalog's canonical entry order.
  public var trains: [TrainPublicationReport]
  /// Publication objects staged or byte-compared across every release.
  public var publicationObjects: Int
  /// Publication object bytes staged or byte-compared across every release.
  public var publicationBytes: UInt64
  /// Combined byte count of the canonical per-release metadata objects.
  public var metadataBytes: UInt64
  /// Byte count of the canonical discovery catalog.
  public var catalogBytes: UInt64
  /// Combined byte count of every regular file in the complete document tree:
  /// publication objects, per-release metadata and the catalog.
  public var treeBytes: UInt64
  /// Canonical digest of the complete document tree. The transcript frames the
  /// root-relative path, byte count and whole-file SHA-256 of every regular
  /// file in UTF-8 path order. Publication-object digests are the archive
  /// object digests extraction verified while writing and exact validation
  /// carried across byte comparison; metadata and catalog digests are computed
  /// from their exact canonical bytes. The digest therefore binds the upload
  /// tree validation proved without another large-object pass.
  public var treeDigest: Digest256

  public init(
    catalog: TrainReleaseCatalog, trains: [TrainPublicationReport],
    publicationObjects: Int, publicationBytes: UInt64,
    metadataBytes: UInt64, catalogBytes: UInt64,
    treeBytes: UInt64, treeDigest: Digest256
  ) {
    self.catalog = catalog
    self.trains = trains
    self.publicationObjects = publicationObjects
    self.publicationBytes = publicationBytes
    self.metadataBytes = metadataBytes
    self.catalogBytes = catalogBytes
    self.treeBytes = treeBytes
    self.treeDigest = treeDigest
  }
}

struct MirrorReleaseLeaf {
  var source: TrainMirrorReleaseSource
  var contents: TrainPackageContents
  var report: TrainPublicationReport
  var encodedMetadata: [UInt8]
  var publicationObjects: Int
  var publicationBytes: UInt64
}

private func mirrorReleasePrefixComponents(_ prefix: String) -> [String] {
  let inner = prefix.dropFirst().dropLast()
  guard !inner.isEmpty else { return [] }
  return inner.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
}

private func mirrorReleaseRootURL(_ root: URL, prefix: String) -> URL {
  var url = root
  for component in mirrorReleasePrefixComponents(prefix) {
    url.appendPathComponent(component, isDirectory: true)
  }
  return url
}

private func sortedMirrorReleaseSources(
  _ sources: [TrainMirrorReleaseSource]
) -> [TrainMirrorReleaseSource] {
  sources.sorted {
    Array($0.releasePrefix.utf8).lexicographicallyPrecedes(Array($1.releasePrefix.utf8))
  }
}

private func validateMirrorReleasePrefixes(_ sources: [TrainMirrorReleaseSource]) throws {
  guard !sources.isEmpty, sources.count <= trainReleaseCatalogMaximumEntries else {
    throw TrainMirrorReleaseError.invalidArguments("release count")
  }
  var prefixes = Set<String>()
  for source in sources {
    guard validCatalogPrefix(source.releasePrefix) else {
      throw TrainMirrorReleaseError.invalidArguments("release prefix \(source.releasePrefix)")
    }
    guard prefixes.insert(source.releasePrefix).inserted else {
      throw TrainMirrorReleaseError.invalidArguments(
        "duplicate release prefix \(source.releasePrefix)")
    }
  }
  let orderedPrefixes = sources.map(\.releasePrefix).sorted()
  for index in 1..<orderedPrefixes.count
  where orderedPrefixes[index].hasPrefix(orderedPrefixes[index - 1]) {
    throw TrainMirrorReleaseError.invalidArguments(
      "nested release prefix \(orderedPrefixes[index - 1])")
  }
}

private func writeMirrorReleaseFile(_ url: URL, bytes: [UInt8]) throws {
  do {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  } catch { throw TrainMirrorReleaseError.unwritable(url.path) }
  guard FileManager.default.createFile(atPath: url.path, contents: nil),
    let handle = try? FileHandle(forWritingTo: url)
  else { throw TrainMirrorReleaseError.unwritable(url.path) }
  do {
    try handle.write(contentsOf: Data(bytes))
    try handle.synchronize()
    try handle.close()
  } catch {
    try? handle.close()
    throw TrainMirrorReleaseError.unwritable(url.path)
  }
}

private func mirrorReleaseObjectURL(_ root: URL, _ path: String) -> URL {
  var url = root
  for component in path.split(separator: "/") { url.appendPathComponent(String(component)) }
  return url
}

private func deriveMirrorReleaseMetadata(
  contents: TrainPackageContents, extraction: URL
) throws -> TrainReleaseMetadata {
  try deriveTrainReleaseMetadata(contents: contents) { entry in
    let url = mirrorReleaseObjectURL(extraction, entry.path)
    guard let data = FileManager.default.contents(atPath: url.path) else {
      throw TrainReleaseMetadataError.archiveUnverified(entry.path)
    }
    return [UInt8](data)
  }
}

private func exactSmallFile(_ url: URL, expected: [UInt8]) throws -> Bool {
  guard let handle = try? FileHandle(forReadingFrom: url) else {
    throw TrainMirrorReleaseError.unreadable(url.path)
  }
  defer { try? handle.close() }
  guard let size = try? handle.seekToEnd(), size == UInt64(expected.count) else {
    return false
  }
  do { try handle.seek(toOffset: 0) } catch {
    throw TrainMirrorReleaseError.unreadable(url.path)
  }
  let data = handle.readDataToEndOfFile()
  return [UInt8](data) == expected
}

private func insertParentDirectories(of path: String, into directories: inout Set<String>) {
  var components = path.split(separator: "/").map(String.init)
  guard components.count > 1 else { return }
  components.removeLast()
  var current = ""
  for component in components {
    current = current.isEmpty ? component : current + "/" + component
    directories.insert(current)
  }
}

private func expectedMirrorReleaseNamespace(
  leaves: [MirrorReleaseLeaf]
) -> (files: Set<String>, directories: Set<String>) {
  var files = Set<String>([trainReleaseCatalogObjectName])
  var directories = Set<String>()
  for leaf in leaves {
    let base = mirrorReleasePrefixComponents(leaf.source.releasePrefix).joined(separator: "/")
    func prefixed(_ path: String) -> String {
      base.isEmpty ? path : base + "/" + path
    }
    let metadataPath = prefixed("train.trm")
    files.insert(metadataPath)
    insertParentDirectories(of: metadataPath, into: &directories)
    for entry in leaf.contents.entries {
      let objectPath = prefixed("objects/" + entry.path)
      files.insert(objectPath)
      insertParentDirectories(of: objectPath, into: &directories)
    }
  }
  return (files, directories)
}

private func checkMirrorReleaseNamespace(
  root: URL, leaves: [MirrorReleaseLeaf]
) throws {
  let expected = expectedMirrorReleaseNamespace(leaves: leaves)
  let actual = try mirrorTreeInventory(root)
  for directory in actual.directories.sorted() where !expected.directories.contains(directory) {
    throw TrainMirrorLayoutError.unexpectedObject(directory)
  }
  for file in actual.files.sorted() where !expected.files.contains(file) {
    throw TrainMirrorLayoutError.unexpectedObject(file)
  }
  for directory in expected.directories.sorted() where !actual.directories.contains(directory) {
    throw TrainMirrorLayoutError.missingObject(directory)
  }
  for file in expected.files.sorted() where !actual.files.contains(file) {
    throw TrainMirrorLayoutError.missingObject(file)
  }
}

struct MirrorReleaseTreeFile {
  var path: [UInt8]
  var size: UInt64
  var digest: Digest256
}

private func mirrorReleaseSHA256(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func updateMirrorReleaseTreeWord(_ hash: inout SHA256, _ value: UInt64) {
  var frame = [UInt8](repeating: 0, count: 8)
  for index in 0..<8 { frame[index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
  frame.withUnsafeBytes { hash.update($0) }
}

private func updateMirrorReleaseTreeBytes(_ hash: inout SHA256, _ bytes: [UInt8]) {
  bytes.withUnsafeBytes { hash.update($0) }
}

private func updateMirrorReleaseTreeDigest(_ hash: inout SHA256, _ digest: Digest256) {
  var bytes = [UInt8](repeating: 0, count: 32)
  for index in 0..<32 { bytes[index] = digest.byte(index) }
  updateMirrorReleaseTreeBytes(&hash, bytes)
}

/// Commit to the exact regular-file population of a complete mirror document
/// tree. Large publication objects enter through their already verified
/// whole-object SHA-256 rather than being reread solely for audit evidence;
/// exact validation has already carried those digests across a byte-for-byte
/// comparison. Framing the path length, path bytes, size and digest in one
/// canonical order makes concatenation or boundary shifting visible.
func mirrorReleaseTreeEvidence(
  encodedCatalog: [UInt8], leaves: [MirrorReleaseLeaf]
) -> (bytes: UInt64, digest: Digest256) {
  var files = [
    MirrorReleaseTreeFile(
      path: Array(trainReleaseCatalogObjectName.utf8), size: UInt64(encodedCatalog.count),
      digest: mirrorReleaseSHA256(encodedCatalog))
  ]
  for leaf in leaves {
    let base = mirrorReleasePrefixComponents(leaf.source.releasePrefix).joined(separator: "/")
    func prefixed(_ path: String) -> String {
      base.isEmpty ? path : base + "/" + path
    }
    files.append(MirrorReleaseTreeFile(
      path: Array(prefixed("train.trm").utf8), size: UInt64(leaf.encodedMetadata.count),
      digest: mirrorReleaseSHA256(leaf.encodedMetadata)))
    for entry in leaf.contents.entries {
      files.append(MirrorReleaseTreeFile(
        path: Array(prefixed("objects/" + entry.path).utf8), size: entry.size, digest: entry.digest))
    }
  }
  files.sort { $0.path.lexicographicallyPrecedes($1.path) }

  var hash = SHA256()
  updateMirrorReleaseTreeBytes(&hash, Array("TPK1-mirror-release-tree\0".utf8))
  updateMirrorReleaseTreeWord(&hash, UInt64(files.count))
  var total: UInt64 = 0
  for file in files {
    updateMirrorReleaseTreeWord(&hash, UInt64(file.path.count))
    updateMirrorReleaseTreeBytes(&hash, file.path)
    updateMirrorReleaseTreeWord(&hash, file.size)
    updateMirrorReleaseTreeDigest(&hash, file.digest)
    total += file.size
  }
  return (total, hash.finish())
}

private func makeMirrorReleaseReport(
  catalog: TrainReleaseCatalog, leaves: [MirrorReleaseLeaf], encodedCatalog: [UInt8]
) -> TrainMirrorReleaseReport {
  var byPrefix: [String: MirrorReleaseLeaf] = [:]
  for leaf in leaves { byPrefix[leaf.source.releasePrefix] = leaf }
  let trains = catalog.entries.compactMap { byPrefix[$0.releasePrefix]?.report }
  let tree = mirrorReleaseTreeEvidence(encodedCatalog: encodedCatalog, leaves: leaves)
  return TrainMirrorReleaseReport(
    catalog: catalog, trains: trains,
    publicationObjects: leaves.reduce(0) { $0 + $1.publicationObjects },
    publicationBytes: leaves.reduce(UInt64(0)) { $0 + $1.publicationBytes },
    metadataBytes: leaves.reduce(UInt64(0)) { $0 + UInt64($1.encodedMetadata.count) },
    catalogBytes: UInt64(encodedCatalog.count),
    treeBytes: tree.bytes, treeDigest: tree.digest)
}

/// Stage one release inside a hidden mirror-root tree. The object extraction
/// itself verifies the package's archive digests, the extraction then
/// authenticates under installation trust, and metadata derives from those
/// same extracted bytes.
private func stageMirrorReleaseSource(
  _ source: TrainMirrorReleaseSource, staging: URL,
  validate: (URL, TrainMirrorReleaseSource) throws -> TrainPublicationReport
) throws -> MirrorReleaseLeaf {
  let releaseRoot = mirrorReleaseRootURL(staging, prefix: source.releasePrefix)
  let objects = releaseRoot.appendingPathComponent("objects", isDirectory: true)
  let contents = try extractTrainPackage(
    path: source.packagePath, directory: objects.path, durable: false)
  let report = try validate(objects, source)
  try checkArchiveHeader(contents: contents, report: report)
  let metadata = try deriveMirrorReleaseMetadata(contents: contents, extraction: objects)
  let encodedMetadata = encodeTrainReleaseMetadata(metadata)
  try writeMirrorReleaseFile(
    releaseRoot.appendingPathComponent("train.trm"), bytes: encodedMetadata)
  return MirrorReleaseLeaf(
    source: source, contents: contents, report: report,
    encodedMetadata: encodedMetadata,
    publicationObjects: contents.entries.count,
    publicationBytes: contents.entries.reduce(UInt64(0)) { $0 + $1.size })
}

private func stageTrainMirrorRelease(
  sources: [TrainMirrorReleaseSource], output: String,
  validate: @escaping (URL, TrainMirrorReleaseSource) throws -> TrainPublicationReport
) throws -> TrainMirrorReleaseReport {
  try validateMirrorReleasePrefixes(sources)
  let finalRoot = URL(fileURLWithPath: output, isDirectory: true)
  guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
    throw TrainMirrorReleaseError.outputConflict(output)
  }
  let staging = atomicStagingURL(for: finalRoot)
  var moved = false
  defer { if !moved { try? FileManager.default.removeItem(at: staging) } }
  do {
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
  } catch { throw TrainMirrorReleaseError.unwritable(output) }

  let ordered = sortedMirrorReleaseSources(sources)
  // Independent per-source extraction, authentication and metadata derivation
  // run in parallel; each source writes only its own disjoint release prefix
  // of the hidden staging tree and results collect in canonical prefix order.
  let leaves = try parallelSourceMap(count: ordered.count) { index in
    try stageMirrorReleaseSource(ordered[index], staging: staging, validate: validate)
  }
  let inputs = leaves.map {
    TrainReleaseCatalogInput(
      releasePrefix: $0.source.releasePrefix, encodedMetadata: $0.encodedMetadata)
  }
  let catalog = try makeTrainReleaseCatalog(inputs: inputs)
  let encodedCatalog = encodeTrainReleaseCatalog(catalog)
  try writeMirrorReleaseFile(
    staging.appendingPathComponent(trainReleaseCatalogObjectName), bytes: encodedCatalog)

  guard moveAtomicTreeIntoPlace(staging: staging, final: finalRoot) else {
    throw TrainMirrorReleaseError.unwritable(output)
  }
  moved = true
  return makeMirrorReleaseReport(
    catalog: catalog, leaves: leaves, encodedCatalog: encodedCatalog)
}

/// Stage the complete mirror document tree of one or more authenticated
/// train packages. The output must not exist and appears only after every
/// package, metadata object and the catalog is complete.
@discardableResult
public func stageTrainMirrorRelease(
  sources: [TrainMirrorReleaseSource], output: String,
  options: TrainPublicationValidationOptions
) throws -> TrainMirrorReleaseReport {
  try validatedOptions(options)
  return try stageTrainMirrorRelease(sources: sources, output: output) { extraction, source in
    var sourceOptions = options
    if let revocations = source.revocations { sourceOptions.revocations = revocations }
    return try validateTrainExtraction(extraction: extraction, options: sourceOptions)
  }
}

/// Stage with an already composed authority. Internal: tests drive fixture
/// authorities through the same extraction and atomic-output contract.
@discardableResult
func stageTrainMirrorRelease(
  sources: [TrainMirrorReleaseSource], output: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0
) throws -> TrainMirrorReleaseReport {
  try stageTrainMirrorRelease(sources: sources, output: output) { extraction, _ in
    try validateTrainPublication(
      directory: extraction, authority: authority, securityFloor: securityFloor)
  }
}

/// Validate one source's extraction against its fixed release prefix in the
/// mirror. Metadata is compared before the large object tree, while object
/// validation itself is the exact `mirrorlayoutcheck` contract.
private func validateMirrorReleaseSource(
  _ source: TrainMirrorReleaseSource, mirrorRoot: URL,
  validate: (URL, TrainMirrorReleaseSource) throws -> TrainPublicationReport
) throws -> MirrorReleaseLeaf {
  let extraction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: extraction) }
  let contents = try extractTrainPackage(
    path: source.packagePath, directory: extraction.path, durable: false)
  let report = try validate(extraction, source)
  try checkArchiveHeader(contents: contents, report: report)
  let metadata = try deriveMirrorReleaseMetadata(contents: contents, extraction: extraction)
  let encodedMetadata = encodeTrainReleaseMetadata(metadata)

  let releaseRoot = mirrorReleaseRootURL(mirrorRoot, prefix: source.releasePrefix)
  guard
    try exactSmallFile(
      releaseRoot.appendingPathComponent("train.trm"), expected: encodedMetadata)
  else { throw TrainMirrorReleaseError.metadataMismatch(source.releasePrefix) }
  let compared = try compareMirrorLayout(
    extraction: extraction,
    mirror: releaseRoot.appendingPathComponent("objects", isDirectory: true).path)
  return MirrorReleaseLeaf(
    source: source, contents: contents, report: report,
    encodedMetadata: encodedMetadata,
    publicationObjects: compared.objects, publicationBytes: compared.bytes)
}

private func validateTrainMirrorRelease(
  sources: [TrainMirrorReleaseSource], mirror: String,
  validate: @escaping (URL, TrainMirrorReleaseSource) throws -> TrainPublicationReport
) throws -> TrainMirrorReleaseReport {
  try validateMirrorReleasePrefixes(sources)
  let mirrorRoot = URL(fileURLWithPath: mirror, isDirectory: true)
  guard let values = try? mirrorRoot.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
    values.isDirectory == true, values.isSymbolicLink != true
  else { throw TrainMirrorReleaseError.notDirectory(mirror) }

  let ordered = sortedMirrorReleaseSources(sources)
  let leaves = try parallelSourceMap(count: ordered.count) { index in
    try validateMirrorReleaseSource(ordered[index], mirrorRoot: mirrorRoot, validate: validate)
  }
  try checkMirrorReleaseNamespace(root: mirrorRoot, leaves: leaves)

  let inputs = leaves.map {
    TrainReleaseCatalogInput(
      releasePrefix: $0.source.releasePrefix, encodedMetadata: $0.encodedMetadata)
  }
  let catalog = try makeTrainReleaseCatalog(inputs: inputs)
  let encodedCatalog = encodeTrainReleaseCatalog(catalog)
  guard
    try exactSmallFile(
      mirrorRoot.appendingPathComponent(trainReleaseCatalogObjectName),
      expected: encodedCatalog)
  else { throw TrainMirrorReleaseError.catalogMismatch }
  return makeMirrorReleaseReport(
    catalog: catalog, leaves: leaves, encodedCatalog: encodedCatalog)
}

/// Validate that a mirror document tree is exactly the complete release
/// layout of the authenticated packages: fixed catalog, canonical metadata
/// and every publication object byte, with no foreign entries.
@discardableResult
public func validateTrainMirrorRelease(
  sources: [TrainMirrorReleaseSource], mirror: String,
  options: TrainPublicationValidationOptions
) throws -> TrainMirrorReleaseReport {
  try validatedOptions(options)
  return try validateTrainMirrorRelease(sources: sources, mirror: mirror) { extraction, source in
    var sourceOptions = options
    if let revocations = source.revocations { sourceOptions.revocations = revocations }
    return try validateTrainExtraction(extraction: extraction, options: sourceOptions)
  }
}

/// Validate a complete mirror release tree with an already composed
/// authority. Internal: tests drive fixture authorities through it.
@discardableResult
func validateTrainMirrorRelease(
  sources: [TrainMirrorReleaseSource], mirror: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0
) throws -> TrainMirrorReleaseReport {
  try validateTrainMirrorRelease(sources: sources, mirror: mirror) { extraction, _ in
    try validateTrainPublication(
      directory: extraction, authority: authority, securityFloor: securityFloor)
  }
}

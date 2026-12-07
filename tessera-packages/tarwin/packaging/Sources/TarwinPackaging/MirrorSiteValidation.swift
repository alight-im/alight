import Foundation

// Served complete-mirror validation. `validateTrainMirror` proves one object
// payload and `validateTrainMirrorDiscovery` proves one release's discovery
// chain, but a mirror is one publication channel: its catalog is canonical
// across every train and architecture it offers, and release automation needs
// one gate that proves the served catalog, every metadata document and every
// object payload are exactly what the authenticated source packages reproduce.
// This validator composes those proofs without trusting the channel: each
// package authenticates end to end first, the canonical TRC1 is derived from
// the authenticated extractions and compared byte for byte, each TRM1 document
// is compared byte for byte, and only then are the large object payloads
// fetched through the device's own HTTP range transport.

/// The first way a complete served mirror fails its site contract past the
/// package, discovery-document and object-payload errors it composes.
public enum TrainMirrorSiteError: Error, Equatable, CustomStringConvertible {
  /// The document root or release source prefixes cannot form one site.
  case invalidArguments(String)
  /// The served catalog is not byte-for-byte the canonical catalog derived
  /// from every authenticated source package.
  case catalogMismatch(String)
  /// A served metadata document is not byte-for-byte the canonical metadata
  /// derived from that release's authenticated source package.
  case metadataMismatch(String)

  public var description: String {
    switch self {
    case .invalidArguments(let detail): return "invalid mirror site arguments: \(detail)"
    case .catalogMismatch(let path):
      return "served catalog \(path) does not reproduce the authenticated mirror releases"
    case .metadataMismatch(let path):
      return "served metadata \(path) does not reproduce the authenticated train's"
    }
  }
}

/// What validating one release inside a complete served mirror established.
public struct TrainMirrorSiteReleaseReport: Equatable {
  public var releasePrefix: String
  public var train: TrainPublicationReport
  public var metadata: TrainReleaseMetadata
  /// The publication objects byte-compared for this release.
  public var objects: Int
  /// The object bytes fetched and compared for this release.
  public var bytes: UInt64
  /// Canonical digest of this release's exact object tree, carried from the
  /// digest-bound extraction across the byte-for-byte served comparison.
  public var treeDigest: Digest256

  public init(
    releasePrefix: String, train: TrainPublicationReport,
    metadata: TrainReleaseMetadata, objects: Int, bytes: UInt64,
    treeDigest: Digest256
  ) {
    self.releasePrefix = releasePrefix
    self.train = train
    self.metadata = metadata
    self.objects = objects
    self.bytes = bytes
    self.treeDigest = treeDigest
  }
}

/// What validating a complete served mirror established.
public struct TrainMirrorSiteReport: Equatable {
  /// The canonical discovery catalog the served mirror reproduced byte for
  /// byte, in canonical entry order.
  public var catalog: TrainReleaseCatalog
  /// Authenticated train reports in the catalog's canonical entry order.
  public var trains: [TrainPublicationReport]
  /// One report per release prefix, in prefix byte order rather than input
  /// order.
  public var releases: [TrainMirrorSiteReleaseReport]
  public var catalogEntries: Int
  public var catalogBytes: UInt64
  public var metadataBytes: UInt64
  public var objects: Int
  public var objectBytes: UInt64
  /// Combined byte count of every regular file in the served document tree:
  /// publication objects, per-release metadata and the catalog.
  public var treeBytes: UInt64
  /// Canonical digest of the complete served document tree. Object digests
  /// are those extraction verified and the served byte comparisons carried;
  /// catalog and metadata digests are of the exact served bytes, so the
  /// digest binds the mirror validation proved without rereading large
  /// objects solely for audit evidence.
  public var treeDigest: Digest256

  public init(
    catalog: TrainReleaseCatalog, trains: [TrainPublicationReport],
    releases: [TrainMirrorSiteReleaseReport], catalogEntries: Int,
    catalogBytes: UInt64, metadataBytes: UInt64, objects: Int, objectBytes: UInt64,
    treeBytes: UInt64, treeDigest: Digest256
  ) {
    self.catalog = catalog
    self.trains = trains
    self.releases = releases
    self.catalogEntries = catalogEntries
    self.catalogBytes = catalogBytes
    self.metadataBytes = metadataBytes
    self.objects = objects
    self.objectBytes = objectBytes
    self.treeBytes = treeBytes
    self.treeDigest = treeDigest
  }
}

private struct AuthenticatedMirrorSiteSource {
  var releasePrefix: String
  var extraction: URL
  var contents: TrainPackageContents
  var train: TrainPublicationReport
  var metadata: TrainReleaseMetadata
  var encodedMetadata: [UInt8]
}

private func removeAuthenticatedMirrorSiteSources(_ sources: [AuthenticatedMirrorSiteSource]) {
  for source in sources {
    try? FileManager.default.removeItem(at: source.extraction)
  }
}

/// Extract, authenticate and metadata-derive one source. The extraction is
/// kept because object validation must compare against the digest-bound bytes
/// themselves; every error path removes it immediately.
private func authenticateMirrorSiteSource(
  _ source: TrainMirrorReleaseSource,
  validate: (URL, TrainMirrorReleaseSource) throws -> TrainPublicationReport
) throws -> AuthenticatedMirrorSiteSource {
  let extraction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  do {
    let contents = try extractTrainPackage(
      path: source.packagePath, directory: extraction.path, durable: false)
    let train = try validate(extraction, source)
    try checkArchiveHeader(contents: contents, report: train)
    let metadata = try deriveTrainReleaseMetadata(contents: contents) { entry in
      var url = extraction
      for component in entry.path.split(separator: "/") {
        url.appendPathComponent(String(component))
      }
      guard let data = FileManager.default.contents(atPath: url.path) else {
        throw TrainReleaseMetadataError.archiveUnverified(entry.path)
      }
      return [UInt8](data)
    }
    return AuthenticatedMirrorSiteSource(
      releasePrefix: source.releasePrefix, extraction: extraction, contents: contents,
      train: train, metadata: metadata,
      encodedMetadata: encodeTrainReleaseMetadata(metadata))
  } catch {
    try? FileManager.default.removeItem(at: extraction)
    throw error
  }
}

private func validateMirrorSiteArguments(
  root: String, sources: [TrainMirrorReleaseSource]
) throws {
  guard validCatalogPrefix(root) else {
    throw TrainMirrorSiteError.invalidArguments("document root is not a URL path")
  }
  guard !sources.isEmpty, sources.count <= trainReleaseCatalogMaximumEntries else {
    throw TrainMirrorSiteError.invalidArguments("release source count")
  }
  var seen = Set<String>()
  for source in sources {
    guard validCatalogPrefix(source.releasePrefix) else {
      throw TrainMirrorSiteError.invalidArguments("release prefix is not a URL path")
    }
    guard seen.insert(source.releasePrefix).inserted else {
      throw TrainMirrorSiteError.invalidArguments("duplicate release prefix")
    }
  }
  let prefixes = sources.map(\.releasePrefix).sorted()
  for index in 1..<prefixes.count where prefixes[index].hasPrefix(prefixes[index - 1]) {
    throw TrainMirrorSiteError.invalidArguments("release prefixes overlap")
  }
}

private func mirrorSitePrefixOrdered(
  _ lhs: TrainMirrorReleaseSource, _ rhs: TrainMirrorReleaseSource
) -> Bool {
  Array(lhs.releasePrefix.utf8).lexicographicallyPrecedes(Array(rhs.releasePrefix.utf8))
}

private func mirrorSiteAuthenticatedPrefixOrdered(
  _ lhs: AuthenticatedMirrorSiteSource, _ rhs: AuthenticatedMirrorSiteSource
) -> Bool {
  Array(lhs.releasePrefix.utf8).lexicographicallyPrecedes(Array(rhs.releasePrefix.utf8))
}

/// Validate the served mirror of authenticated extractions. The catalog is
/// proven before any large object is fetched; all small metadata documents are
/// proven before object validation starts, so a discovery failure never costs
/// an image transfer.
private func validateAuthenticatedMirrorSite(
  _ authenticatedInput: [AuthenticatedMirrorSiteSource],
  host: String, port: UInt16, root: String
) throws -> TrainMirrorSiteReport {
  let authenticated = authenticatedInput.sorted(by: mirrorSiteAuthenticatedPrefixOrdered)
  let inputs = authenticated.map {
    TrainReleaseCatalogInput(
      releasePrefix: $0.releasePrefix, encodedMetadata: $0.encodedMetadata)
  }
  let catalog = try makeTrainReleaseCatalog(inputs: inputs)
  let canonicalCatalog = encodeTrainReleaseCatalog(catalog)
  let catalogPath = root + trainReleaseCatalogObjectName
  let servedCatalog = try mirrorDocumentFetch(host: host, port: port, path: catalogPath)
  guard servedCatalog == canonicalCatalog else {
    throw TrainMirrorSiteError.catalogMismatch(catalogPath)
  }

  var metadataBytes: UInt64 = 0
  for source in authenticated {
    let inside = String(source.releasePrefix.dropFirst())
    let metadataPath = root + inside + "train.trm"
    let servedMetadata = try mirrorDocumentFetch(host: host, port: port, path: metadataPath)
    guard servedMetadata == source.encodedMetadata else {
      throw TrainMirrorSiteError.metadataMismatch(metadataPath)
    }
    metadataBytes += UInt64(servedMetadata.count)
  }

  // The canonical object sequence is release-prefix order and, inside each
  // release, the single-train object order. Flattening it into one bounded
  // transfer keeps every processor busy across release tails without changing
  // the byte comparisons or the first failure a sequential site pass reports.
  let objectInputs = authenticated.map { source in
    let inside = String(source.releasePrefix.dropFirst())
    return ExtractedMirrorValidationInput(
      extraction: source.extraction, report: source.train,
      prefix: root + inside + "objects/", treeDigest: source.contents.extractedTreeDigest)
  }
  let objectReports = try validateExtractedMirrors(objectInputs, host: host, port: port)
  var reports: [TrainMirrorSiteReleaseReport] = []
  var objects = 0
  var objectBytes: UInt64 = 0
  for (source, objectReport) in zip(authenticated, objectReports) {
    objects += objectReport.objects
    objectBytes += objectReport.bytes
    reports.append(
      TrainMirrorSiteReleaseReport(
        releasePrefix: source.releasePrefix, train: source.train,
        metadata: source.metadata, objects: objectReport.objects,
        bytes: objectReport.bytes, treeDigest: objectReport.treeDigest))
  }
  let leaves = authenticated.map { source in
    MirrorReleaseLeaf(
      source: TrainMirrorReleaseSource(
        releasePrefix: source.releasePrefix, packagePath: ""),
      contents: source.contents, report: source.train,
      encodedMetadata: source.encodedMetadata,
      publicationObjects: source.contents.entries.count,
      publicationBytes: source.contents.entries.reduce(UInt64(0)) { $0 + $1.size })
  }
  let tree = mirrorReleaseTreeEvidence(encodedCatalog: canonicalCatalog, leaves: leaves)
  var byPrefix: [String: AuthenticatedMirrorSiteSource] = [:]
  for source in authenticated { byPrefix[source.releasePrefix] = source }
  let trains = catalog.entries.compactMap { byPrefix[$0.releasePrefix]?.train }
  return TrainMirrorSiteReport(
    catalog: catalog, trains: trains, releases: reports,
    catalogEntries: catalog.entries.count,
    catalogBytes: UInt64(servedCatalog.count), metadataBytes: metadataBytes,
    objects: objects, objectBytes: objectBytes,
    treeBytes: tree.bytes, treeDigest: tree.digest)
}

/// Authenticate every source in deterministic prefix order, keep its private
/// extraction alive through object validation and remove every extraction on
/// every path.
private func validateTrainMirrorSiteWithValidation(
  sources: [TrainMirrorReleaseSource], host: String, port: UInt16, root: String,
  validate: @escaping (URL, TrainMirrorReleaseSource) throws -> TrainPublicationReport
) throws -> TrainMirrorSiteReport {
  try validateMirrorSiteArguments(root: root, sources: sources)
  let ordered = sources.sorted(by: mirrorSitePrefixOrdered)
  // Per-source extraction and authentication are independent parallel work;
  // every successful extraction is released before the lowest-index failure a
  // sequential pass would have reported first is rethrown.
  let results = parallelSourceResults(count: ordered.count) { index in
    try authenticateMirrorSiteSource(ordered[index], validate: validate)
  }
  var authenticated: [AuthenticatedMirrorSiteSource] = []
  var firstError: Error?
  for result in results {
    switch result {
    case .success(let source): authenticated.append(source)
    case .failure(let error): if firstError == nil { firstError = error }
    }
  }
  if let firstError {
    removeAuthenticatedMirrorSiteSources(authenticated)
    throw firstError
  }
  defer { removeAuthenticatedMirrorSiteSources(authenticated) }
  return try validateAuthenticatedMirrorSite(
    authenticated, host: host, port: port, root: root)
}

/// Validate a complete served mirror with one already composed train
/// authority. Internal: tests drive fixture authorities through it.
@discardableResult
func validateTrainMirrorSite(
  sources: [TrainMirrorReleaseSource], host: String, port: UInt16, root: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0
) throws -> TrainMirrorSiteReport {
  try validateTrainMirrorSiteWithValidation(
    sources: sources, host: host, port: port, root: root
  ) { extraction, _ in
    try validateTrainPublication(
      directory: extraction, authority: authority, securityFloor: securityFloor)
  }
}

/// Validate that the mirror at `host`:`port`, whose document tree starts at
/// `root`, publishes exactly the complete release channel formed by `sources`:
/// one canonical `catalog.trc`, one canonical `train.trm` per release prefix
/// and every object payload under `<root>/<release-prefix>/objects/`. Every
/// package authenticates end to end under installation trust before any served
/// byte is accepted. The served catalog must reproduce byte for byte the
/// canonical catalog derived from those authenticated packages, so foreign,
/// missing, reordered or substitution entries fail closed; the object bytes
/// are then fetched and compared through the same device transport as
/// `validateTrainMirror`. Objects of every release form one flattened
/// canonical sequence claimed dynamically by one bounded worker pool, so one
/// large object or release tail cannot strand the other workers. Byte
/// comparisons, report ordering and first failure identity remain those of
/// the sequential pass; after a stored failure no later unstarted object is
/// claimed because it cannot supersede that failure.
///
/// `root` and every release prefix are URL paths starting and ending with `/`.
/// Input source order does not affect validation or the report ordering.
@discardableResult
public func validateTrainMirrorSite(
  sources: [TrainMirrorReleaseSource], host: String, port: UInt16, root: String,
  options: TrainPublicationValidationOptions
) throws -> TrainMirrorSiteReport {
  try validatedOptions(options)
  return try validateTrainMirrorSiteWithValidation(
    sources: sources, host: host, port: port, root: root
  ) { extraction, source in
    var sourceOptions = options
    if let revocations = source.revocations { sourceOptions.revocations = revocations }
    return try validateTrainExtraction(extraction: extraction, options: sourceOptions)
  }
}

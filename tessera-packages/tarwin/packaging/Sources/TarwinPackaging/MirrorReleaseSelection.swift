import Foundation
import TarwinBoot
import TarwinImage
import TarwinUpdate

// Catalog-driven mirror release selection. TRC1 exists so a client can choose
// a train before downloading any image object: the catalog entry names the
// kernel architecture, train, security state and package identity first, and
// binds the small TRM1 document that carries the edition inventory and signed
// update-path evidence. Mirror staging and validation produce and check those
// documents, but producing them is only half of discovery. This file implements the
// consuming half with the same fail-closed rules: the served catalog must be
// canonical, selection is exact for one kernel architecture and security
// floor, and the selected metadata document is accepted only when its size,
// digest and decoded train facts are the entry's. Object installation trust
// still comes later from the signed train objects; discovery never becomes
// trust authority.

/// The first way catalog-driven release selection fails before object fetch.
public enum TrainMirrorSelectionError: Error, Equatable, CustomStringConvertible {
  /// The host or document root cannot appear in a request.
  case invalidArguments(String)
  /// The served catalog is not a canonical TRC1 record.
  case catalogMalformed(String)
  /// The canonical catalog offers no entry for the requested kernel
  /// architecture.
  case architectureUnavailable(String)
  /// The catalog offers the architecture, but no entry satisfies the
  /// caller's security floor.
  case securityFloorUnavailable(String)
  /// The selected release metadata is not valid canonical TRM1.
  case metadataMalformed(String)
  /// The decoded metadata's train facts do not match the catalog entry that
  /// selected it.
  case metadataMismatch(String)
  /// The metadata object's size or SHA-256 is not the catalog entry's
  /// binding.
  case metadataBinding(String)

  public var description: String {
    switch self {
    case .invalidArguments(let detail): return "invalid mirror selection arguments: \(detail)"
    case .catalogMalformed(let detail): return "served catalog is not canonical: \(detail)"
    case .architectureUnavailable(let architecture):
      return "mirror catalog offers no \(architecture) release"
    case .securityFloorUnavailable(let detail):
      return "mirror catalog offers no release satisfying the security floor: \(detail)"
    case .metadataMalformed(let detail):
      return "selected release metadata is not canonical: \(detail)"
    case .metadataMismatch(let detail):
      return "selected release metadata disagrees with its catalog entry: \(detail)"
    case .metadataBinding(let detail):
      return "selected release metadata is not bound by its catalog entry: \(detail)"
    }
  }
}

/// What catalog-driven mirror release selection established. The report is
/// deliberately small: it carries the decoded discovery evidence and object
/// sizes, never object payload bytes.
public struct TrainMirrorSelectionReport: Equatable {
  /// The canonical catalog entries the mirror offered across every release.
  public var catalogEntries: Int
  /// The bytes of the served catalog document.
  public var catalogBytes: UInt64
  /// The entry selected for the caller's architecture and security floor.
  public var entry: TrainReleaseCatalogEntry
  /// The canonical metadata bound byte for byte by that entry.
  public var metadata: TrainReleaseMetadata
  /// The bytes of the served metadata document.
  public var metadataBytes: UInt64

  public init(
    catalogEntries: Int, catalogBytes: UInt64, entry: TrainReleaseCatalogEntry,
    metadata: TrainReleaseMetadata, metadataBytes: UInt64
  ) {
    self.catalogEntries = catalogEntries
    self.catalogBytes = catalogBytes
    self.entry = entry
    self.metadata = metadata
    self.metadataBytes = metadataBytes
  }
}

private func mirrorSelectionArchitectureName(_ architecture: KernelImageArchitecture) -> String {
  switch architecture {
  case .aarch64: return "aarch64"
  case .x64: return "x64"
  case .rv64: return "rv64"
  }
}

private func mirrorSelectionTrainPrecedes(
  _ lhs: TarwinTrainVersion, _ rhs: TarwinTrainVersion
) -> Bool {
  if lhs.year != rhs.year { return lhs.year < rhs.year }
  if lhs.month != rhs.month { return lhs.month < rhs.month }
  return lhs.week < rhs.week
}

/// Select the newest catalog entry for one kernel architecture that satisfies
/// a security-version floor. Selection is deterministic even for a manually
/// constructed catalog: ties are broken by release-prefix byte order, while a
/// canonical decoded catalog already orders entries by architecture, newest
/// train and prefix. The catalog remains discovery evidence; this operation
/// does not authenticate a train.
public func selectTrainRelease(
  catalog: TrainReleaseCatalog, kernelArchitecture: KernelImageArchitecture,
  securityFloor: UInt64 = 0
) throws -> TrainReleaseCatalogEntry {
  var sawArchitecture = false
  var selected: TrainReleaseCatalogEntry?
  for entry in catalog.entries where entry.kernelArchitecture == kernelArchitecture {
    sawArchitecture = true
    guard entry.securityVersion >= securityFloor else { continue }
    if let current = selected {
      if mirrorSelectionTrainPrecedes(current.train, entry.train) {
        selected = entry
      } else if current.train == entry.train,
        Array(entry.releasePrefix.utf8).lexicographicallyPrecedes(
          Array(current.releasePrefix.utf8))
      {
        selected = entry
      }
    } else {
      selected = entry
    }
  }
  if let selected { return selected }
  let architecture = mirrorSelectionArchitectureName(kernelArchitecture)
  guard sawArchitecture else {
    throw TrainMirrorSelectionError.architectureUnavailable(architecture)
  }
  throw TrainMirrorSelectionError.securityFloorUnavailable(
    "\(architecture) floor \(securityFloor)")
}

/// Validate that one served TRM1 document is exactly the document a catalog
/// entry binds and that its decoded selection facts are the entry's. This is
/// the boundary after which a client may use the metadata's edition inventory
/// to plan object fetches; package bytes and signatures still authenticate
/// later under installation trust.
func validateSelectedMirrorMetadata(
  _ encodedMetadata: [UInt8], entry: TrainReleaseCatalogEntry
) throws -> TrainReleaseMetadata {
  guard entry.metadataBytes == UInt64(encodedMetadata.count) else {
    throw TrainMirrorSelectionError.metadataBinding("metadata bytes")
  }
  var hash = SHA256()
  encodedMetadata.withUnsafeBytes { hash.update($0) }
  guard entry.metadataDigest == hash.finish() else {
    throw TrainMirrorSelectionError.metadataBinding("metadata digest")
  }
  let metadata: TrainReleaseMetadata
  do {
    metadata = try decodeTrainReleaseMetadata(encodedMetadata)
  } catch let error as TrainReleaseMetadataError {
    throw TrainMirrorSelectionError.metadataMalformed(error.description)
  }
  if metadata.train != entry.train {
    throw TrainMirrorSelectionError.metadataMismatch("train")
  }
  if metadata.securityVersion != entry.securityVersion {
    throw TrainMirrorSelectionError.metadataMismatch("security version")
  }
  if metadata.kernelArchitecture != entry.kernelArchitecture {
    throw TrainMirrorSelectionError.metadataMismatch("kernel architecture")
  }
  if metadata.systemRoot != entry.systemRoot {
    throw TrainMirrorSelectionError.metadataMismatch("system root")
  }
  if metadata.packageDigest != entry.packageDigest {
    throw TrainMirrorSelectionError.metadataMismatch("package digest")
  }
  if metadata.packageBytes != entry.packageBytes {
    throw TrainMirrorSelectionError.metadataMismatch("package bytes")
  }
  return metadata
}

/// Resolve one mirror's catalog to the newest release for a kernel
/// architecture satisfying `securityFloor`, fetching only the two bounded
/// discovery documents. `root` is the mirror document root URL path, starting
/// and ending with `/`; `/` is the server root. The served `catalog.trc` must
/// decode as canonical TRC1, and the selected `<prefix>train.trm` document
/// must be bound byte for byte by the selected entry before it is decoded.
/// Transport framing failures propagate as `TrainMirrorDiscoveryError`,
/// because the documents use exactly the same plain HTTP/1.1 whole-document
/// contract as discovery validation.
@discardableResult
public func resolveTrainMirrorRelease(
  host: String, port: UInt16, root: String = "/",
  kernelArchitecture: KernelImageArchitecture, securityFloor: UInt64 = 0
) throws -> TrainMirrorSelectionReport {
  guard validCatalogPrefix(root) else {
    throw TrainMirrorSelectionError.invalidArguments("document root is not a URL path")
  }
  let catalogPath = root + trainReleaseCatalogObjectName
  let encodedCatalog = try mirrorDocumentFetch(host: host, port: port, path: catalogPath)
  let catalog: TrainReleaseCatalog
  do {
    catalog = try decodeTrainReleaseCatalog(encodedCatalog)
  } catch let error as TrainReleaseCatalogError {
    throw TrainMirrorSelectionError.catalogMalformed(error.description)
  }
  let entry = try selectTrainRelease(
    catalog: catalog, kernelArchitecture: kernelArchitecture,
    securityFloor: securityFloor)
  let metadataPath = root + String(entry.releasePrefix.dropFirst()) + "train.trm"
  let encodedMetadata = try mirrorDocumentFetch(host: host, port: port, path: metadataPath)
  let metadata = try validateSelectedMirrorMetadata(encodedMetadata, entry: entry)
  return TrainMirrorSelectionReport(
    catalogEntries: catalog.entries.count, catalogBytes: UInt64(encodedCatalog.count),
    entry: entry, metadata: metadata, metadataBytes: UInt64(encodedMetadata.count))
}

/// What reconstructing the catalog-selected train package established. The
/// selection proof and package proof are kept distinct because they answer
/// different questions: discovery selected a release without trusting it,
/// while package reconstruction authenticated the signed train under
/// installation trust.
public struct TrainMirrorSelectedFetchReport: Equatable {
  /// The catalog/metadata discovery selection that chose the release.
  public var selection: TrainMirrorSelectionReport
  /// The authenticated reconstruction of the selected release's canonical
  /// train package archive.
  public var package: TrainMirrorFetchReport

  public init(
    selection: TrainMirrorSelectionReport, package: TrainMirrorFetchReport
  ) {
    self.selection = selection
    self.package = package
  }
}

/// Resolve the newest mirror release for one kernel architecture and security
/// floor, then reconstruct its canonical train package. Internal: tests drive
/// fixture authorities through this form.
@discardableResult
func fetchSelectedTrainMirrorPackage(
  host: String, port: UInt16, root: String = "/",
  kernelArchitecture: KernelImageArchitecture, securityFloor: UInt64 = 0,
  output: String, authority: TrainPackageAuthority
) throws -> TrainMirrorSelectedFetchReport {
  let selection = try resolveTrainMirrorRelease(
    host: host, port: port, root: root,
    kernelArchitecture: kernelArchitecture, securityFloor: securityFloor)
  let package = try fetchTrainMirrorPackage(
    host: host, port: port, root: root,
    releasePrefix: selection.entry.releasePrefix, output: output,
    validatedMetadata: selection.metadata
  ) { staging in
    try validateTrainPublication(
      directory: staging, authority: authority, securityFloor: securityFloor)
  }
  return TrainMirrorSelectedFetchReport(selection: selection, package: package)
}

/// Resolve the newest mirror release for one kernel architecture and security
/// floor, then reconstruct its canonical train package under explicit
/// installation trust. Discovery is consumed exactly as a device consumes it:
/// `catalog.trc` selects the release, the catalog-bound TRM1 names the
/// editions, and the object's own signed manifests authenticate the train.
/// The selection security floor is the installation policy's floor, so
/// discovery and installation cannot silently apply different anti-rollback
/// policy. The catalog and metadata are fetched once; only the large object
/// payloads are fetched after selection. The output must not already exist
/// and no output appears unless the reconstructed archive is exactly the
/// package the selected metadata binds.
@discardableResult
public func fetchSelectedTrainMirrorPackage(
  host: String, port: UInt16, root: String = "/",
  kernelArchitecture: KernelImageArchitecture,
  output: String, options: TrainPublicationValidationOptions
) throws -> TrainMirrorSelectedFetchReport {
  try validatedOptions(options)
  let selection = try resolveTrainMirrorRelease(
    host: host, port: port, root: root,
    kernelArchitecture: kernelArchitecture, securityFloor: options.securityFloor)
  let package = try fetchTrainMirrorPackage(
    host: host, port: port, root: root,
    releasePrefix: selection.entry.releasePrefix, output: output,
    validatedMetadata: selection.metadata
  ) { staging in
    try validateTrainExtraction(extraction: staging, options: options)
  }
  return TrainMirrorSelectedFetchReport(selection: selection, package: package)
}

/// Validate a retained package against the canonical reconstruction of the
/// release catalog selection currently produces. Internal: tests drive
/// fixture authorities through this form. The selected release is resolved
/// first; the returned report keeps that discovery proof beside the package
/// reconstruction proof so validation evidence can bind both rather than only
/// the explicitly resolved prefix.
@discardableResult
func validateSelectedTrainMirrorPackageFetch(
  host: String, port: UInt16, root: String = "/",
  kernelArchitecture: KernelImageArchitecture, securityFloor: UInt64 = 0,
  package: String, authority: TrainPackageAuthority
) throws -> TrainMirrorSelectedFetchReport {
  let selection = try resolveTrainMirrorRelease(
    host: host, port: port, root: root,
    kernelArchitecture: kernelArchitecture, securityFloor: securityFloor)
  let packageReport = try validateTrainMirrorPackageFetch(
    host: host, port: port, root: root,
    releasePrefix: selection.entry.releasePrefix, package: package,
    authority: authority, securityFloor: securityFloor)
  return TrainMirrorSelectedFetchReport(selection: selection, package: packageReport)
}

/// Validate a retained package against the canonical reconstruction of the
/// release catalog selection currently produces under explicit installation
/// trust. The selection security floor is the installation policy's floor;
/// keeping one source prevents discovery and installation from silently using
/// different anti-rollback policy. The retained archive is never mutated.
@discardableResult
public func validateSelectedTrainMirrorPackageFetch(
  host: String, port: UInt16, root: String = "/",
  kernelArchitecture: KernelImageArchitecture, package: String,
  options: TrainPublicationValidationOptions
) throws -> TrainMirrorSelectedFetchReport {
  try validatedOptions(options)
  let selection = try resolveTrainMirrorRelease(
    host: host, port: port, root: root,
    kernelArchitecture: kernelArchitecture, securityFloor: options.securityFloor)
  let packageReport = try validateTrainMirrorPackageFetch(
    host: host, port: port, root: root,
    releasePrefix: selection.entry.releasePrefix, package: package,
    options: options)
  return TrainMirrorSelectedFetchReport(selection: selection, package: packageReport)
}

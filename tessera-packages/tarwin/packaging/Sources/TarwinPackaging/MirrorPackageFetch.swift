import Foundation
import TarwinBoot
import TarwinUpdate

// Train package reconstruction from a served mirror. Every downstream
// artifact contract of this package - carried media, bootable recovery
// images, release layouts and the macOS transports - begins from the
// authenticated train package archive, but the archive itself is not an
// object the mirror serves: a mirror publishes the object payload tree and
// the discovery documents. An operator producing recovery media or a release
// layout away from the release automation host therefore had no way to
// obtain the artifact those contracts authenticate. `fetchTrainMirrorPackage`
// closes that reproduction loop without changing the mirror namespace: TPK1
// packing is canonical, so the archive is exactly reproducible from the
// object tree the mirror already serves, and the served TRM1 metadata binds
// the archive's size and whole-object SHA-256. The fetch assembles the
// publication through the device's own HTTP/1.1 range transport, validates
// it under installation trust exactly as `tarwin-package-check` validates a
// served directory, reproduces the canonical archive and requires it to be
// the exact package the served metadata binds - size and digest - before the
// output appears. Discovery starts at the canonical catalog as a device's
// does: the catalog must publish the release prefix and bind the exact
// metadata document before one image object is transferred. Because
// installation trust comes from the signed manifests
// inside the fetched objects, a mirror serving a valid train it does not
// describe fails the metadata cross-check, while a mirror serving bytes that
// are no authentic train fails authentication itself.
//
// The reconstruction is exactly what the mirror serves: metadata is
// discovery evidence rather than installation trust, so a mirror that
// consistently drops a delta edition from both its metadata and its object
// tree reproduces the smaller publication it describes. Release automation
// holding the original artifact digest detects that substitution by
// comparing it against the report's reproduced digest; the digest equality
// this fetch proves is against the metadata the mirror itself served.

/// The first way reconstructing a train package from a mirror fails past
/// the discovery, transport and publication contracts themselves.
public enum TrainMirrorFetchError: Error, Equatable, CustomStringConvertible {
  /// The host, document root, release prefix or output arguments cannot be
  /// used.
  case invalidArguments(String)
  /// The output path already exists; reconstruction never replaces output.
  case outputConflict(String)
  /// The output's parent cannot carry the reconstructed archive.
  case unwritable(String)
  /// The fetched objects authenticate as a train, but not the train the
  /// served metadata describes.
  case metadataMismatch(String)
  /// The mirror's canonical catalog does not publish this release prefix or
  /// does not bind the exact served metadata document.
  case catalogMismatch(String)
  /// A canonical archive reproduction is not the package contract being
  /// validated: either not the package the served metadata binds by size and
  /// SHA-256, or not the retained archive presented for return-path validation.
  case packageMismatch(String)
  /// The mirror streams more bytes than the discovery-bound object contract
  /// can ever contain. Reconstruction refuses them instead of letting a
  /// hostile mirror fill the staging volume.
  case objectOverlong(String)
  /// A fetch was interrupted or refused; `HttpTrainFailure` says how.
  case transport(String, HttpTrainFailure)

  public var description: String {
    switch self {
    case .invalidArguments(let detail): return "invalid mirror fetch arguments: \(detail)"
    case .outputConflict(let path): return "mirror fetch output exists: \(path)"
    case .unwritable(let path): return "cannot write mirror fetch output: \(path)"
    case .metadataMismatch(let detail):
      return "fetched train disagrees with the served metadata: \(detail)"
    case .catalogMismatch(let detail):
      return "served catalog does not bind the fetched train metadata: \(detail)"
    case .packageMismatch(let detail):
      return "package reproduction does not match the required package: \(detail)"
    case .objectOverlong(let object):
      return "mirror object \(object) exceeds its discovery-bound size"
    case .transport(let object, let failure):
      return "mirror fetch of \(object) failed: \(failure)"
    }
  }
}

/// What reconstructing a train package from a mirror established.
public struct TrainMirrorFetchReport: Equatable {
  /// The authenticated publication the mirror's objects validate as.
  public var train: TrainPublicationReport
  /// The served release metadata the reconstruction was checked against.
  public var metadata: TrainReleaseMetadata
  /// The publication objects fetched, both slots of every edition.
  public var objects: Int
  /// The bytes fetched across every object.
  public var bytes: UInt64
  /// The reproduced archive's TPK1 metadata identity: SHA-256 of every byte
  /// before the digest trailer. This is the digest TRM1 binds.
  public var packageDigest: Digest256
  /// SHA-256 of the complete reproduced archive object, including its digest
  /// trailer. Exact artifact validation and TVV subject evidence use this
  /// conventional whole-object digest rather than the metadata identity.
  public var wholePackageDigest: Digest256
  /// The reproduced archive's size in bytes.
  public var packageBytes: UInt64
  /// The TPK1 format version the reproduced archive carries.
  public var formatVersion: UInt64

  public init(
    train: TrainPublicationReport, metadata: TrainReleaseMetadata,
    objects: Int, bytes: UInt64, packageDigest: Digest256, packageBytes: UInt64,
    formatVersion: UInt64, wholePackageDigest: Digest256 = .zero
  ) {
    self.train = train
    self.metadata = metadata
    self.objects = objects
    self.bytes = bytes
    self.packageDigest = packageDigest
    self.wholePackageDigest = wholePackageDigest
    self.packageBytes = packageBytes
    self.formatVersion = formatVersion
  }
}

/// One ASCII printable byte string is a valid request target and release
/// prefix shape: no controls, no spaces, no delimiters the request line
/// cannot carry.
private func validMirrorFetchPath(_ path: String) -> Bool {
  for byte in path.utf8 where byte < 0x21 || byte > 0x7e { return false }
  return !path.isEmpty
}

/// The objects of one slot the reconstruction fetches, in the contract
/// order `validateTrainMirror` compares them: the boot-set pair the editions
/// share, then the whole-image edition's manifest, signature and image,
/// then each delta edition's in catalog order.
private struct MirrorFetchObject {
  var artifact: TrainArtifact
  var edition: TrainEdition
  var slot: BootSlot
  var name: String
}

private func mirrorFetchObjects(slot: BootSlot, deltaBases: [Digest256]) -> [MirrorFetchObject] {
  let letter = slot == .a ? "A" : "B"
  var objects: [MirrorFetchObject] = [
    MirrorFetchObject(
      artifact: .bootSet, edition: .wholeImage, slot: slot, name: "BOOT-\(letter).TIR"),
    MirrorFetchObject(
      artifact: .bootSetSignature, edition: .wholeImage, slot: slot, name: "BOOT-\(letter).SIG"),
  ]
  func append(edition: TrainEdition, prefix: String) {
    let members: [(TrainArtifact, String)] = [
      (.manifest, "TRAIN-\(letter).MAN"),
      (.signature, "TRAIN-\(letter).SIG"),
      (.delta, "IMAGE-\(letter).TDL"),
    ]
    for (artifact, file) in members {
      let name = prefix.isEmpty ? file : "\(prefix)/\(file)"
      objects.append(
        MirrorFetchObject(artifact: artifact, edition: edition, slot: slot, name: name))
    }
  }
  append(edition: .wholeImage, prefix: "")
  for base in deltaBases {
    append(edition: .delta(from: base), prefix: editionDirectoryName(base))
  }
  return objects
}

/// The `FROM-<base root>` edition directory name of one base root, spelled
/// exactly as the publication layout names it.
private func editionDirectoryName(_ base: Digest256) -> String {
  var text = "FROM-"
  for index in 0..<32 {
    let byte = base.byte(index)
    for nibble in [byte >> 4, byte & 15] {
      text.unicodeScalars.append(Unicode.Scalar(nibble < 10 ? 0x30 + nibble : 0x57 + nibble))
    }
  }
  return text
}

/// The most bytes reconstruction can accept for one object. Manifest and
/// signature sizes are fixed by the device transport. An image object's exact
/// size is discovery evidence in TRM1. A boot-set archive has no separate
/// device-facing bound, but it is one member of the package whose byte count
/// TRM1 binds, so anything at or beyond that count can never reconstruct the
/// same archive.
private func mirrorFetchMaximumBytes(
  _ object: MirrorFetchObject, metadata: TrainReleaseMetadata
) throws -> UInt64 {
  switch object.artifact {
  case .manifest:
    return UInt64(trainManifestBytes)
  case .signature, .bootSetSignature:
    return UInt64(trainSignatureCapacity)
  case .delta:
    let base: Digest256
    switch object.edition {
    case .wholeImage: base = .zero
    case .delta(let root): base = root
    }
    guard let edition = metadata.editions.first(where: { $0.baseRoot == base }) else {
      throw TrainMirrorFetchError.metadataMismatch("image object has no edition record")
    }
    return edition.imageSize
  case .bootSet:
    return metadata.packageBytes
  }
}

/// Fetch one publication object through the device's transport into its
/// staging file, in one streaming pass. The object's end is the mirror's
/// own end-of-object answer; everything the object authenticates as is
/// proven by the publication validation and archive reproduction that
/// follow, never by the channel.
private func fetchMirrorObject<Connection: TrainConnection>(
  _ object: MirrorFetchObject, source: inout HttpTrainSource<Connection>,
  staging: URL, buffer: UnsafeMutableRawBufferPointer, maximumBytes: UInt64
) throws -> UInt64 {
  source.ask(for: object.edition)
  let destination = staging.appendingPathComponent(object.name)
  do {
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
  } catch {
    throw TrainMirrorFetchError.invalidArguments("staging is not writable")
  }
  guard FileManager.default.createFile(atPath: destination.path, contents: nil),
    let handle = try? FileHandle(forWritingTo: destination)
  else { throw TrainMirrorFetchError.invalidArguments("staging is not writable") }
  var written: UInt64 = 0
  do {
    while true {
      // Ask for at most one byte past the discovery-bound size. A conforming
      // object ends at the bound; one additional byte is already proof that
      // the mirror cannot reconstruct the bound package, and no more than
      // that byte is ever read or written for it.
      let room = maximumBytes - written
      let requestBytes: Int
      if room < UInt64(buffer.count) {
        requestBytes = Int(room + 1)
      } else {
        requestBytes = buffer.count
      }
      guard
        let count = source.read(
          object.artifact, at: written,
          into: UnsafeMutableRawBufferPointer(rebasing: buffer[0..<requestBytes]))
      else {
        throw TrainMirrorFetchError.transport(
          object.name, source.lastFailure ?? .connectionLost)
      }
      if count == 0 { break }
      guard UInt64(count) <= room else {
        throw TrainMirrorFetchError.objectOverlong(object.name)
      }
      do {
        try handle.write(contentsOf: Data(bytes: buffer.baseAddress!, count: count))
      } catch {
        throw TrainMirrorFetchError.invalidArguments("staging is not writable")
      }
      written += UInt64(count)
    }
    try handle.close()
  } catch {
    try? handle.close()
    throw error
  }
  return written
}

/// Decode one slot-A manifest of the authenticated staging tree. The
/// publication proof has already established its signature and proven the
/// image object matches the size and digest it carries, so these fields are
/// the edition identity without another pass over the image bytes.
private func fetchedManifest(_ staging: URL, path: String) throws -> TrainManifest {
  let url = staging.appendingPathComponent(path)
  guard let data = FileManager.default.contents(atPath: url.path),
    data.count == trainManifestBytes,
    let manifest = data.withUnsafeBytes({ TrainManifest(decoding: $0) })
  else { throw TrainMirrorFetchError.metadataMismatch(path) }
  return manifest
}

/// The exact canonical edition inventory the authenticated staging tree
/// carries: whole image first, then delta base roots in byte order.
private func fetchedEditionInventory(
  _ staging: URL, rootManifest: TrainManifest, deltaBases: [Digest256]
) throws -> [TrainReleaseEdition] {
  var editions: [TrainReleaseEdition] = [
    TrainReleaseEdition(
      baseRoot: .zero, imageSize: rootManifest.deltaSize,
      imageDigest: rootManifest.deltaDigest)
  ]
  for base in deltaBases {
    let manifest = try fetchedManifest(
      staging, path: editionDirectoryName(base) + "/TRAIN-A.MAN")
    guard manifest.baseRoot == base else {
      throw TrainMirrorFetchError.metadataMismatch("delta base root")
    }
    editions.append(
      TrainReleaseEdition(
        baseRoot: base, imageSize: manifest.deltaSize, imageDigest: manifest.deltaDigest))
  }
  return editions
}

/// Reconstruct the canonical train package archive of one release from the
/// objects and metadata a mirror serves, validating the assembled
/// publication with the caller's validation closure. `root` is the mirror's
/// document-root URL path and `releasePrefix` the catalog-relative prefix
/// inside it. Internal: tests drive fixture authorities through the
/// authority form; production callers use the explicit-trust options form.
func fetchTrainMirrorPackage(
  host: String, port: UInt16, root: String = "/", releasePrefix: String,
  output: String, validatedMetadata: TrainReleaseMetadata? = nil,
  validate: (URL) throws -> TrainPublicationReport
) throws -> TrainMirrorFetchReport {
  guard validMirrorFetchPath(host), validCatalogPrefix(root),
    validCatalogPrefix(releasePrefix)
  else {
    throw TrainMirrorFetchError.invalidArguments(
      "host, document root or release prefix cannot appear in a request")
  }
  guard !FileManager.default.fileExists(atPath: output) else {
    throw TrainMirrorFetchError.outputConflict(output)
  }

  let servedReleasePrefix = root + String(releasePrefix.dropFirst())
  let metadata: TrainReleaseMetadata
  if let validatedMetadata {
    // Catalog-driven selection has already fetched the catalog and metadata
    // and proved the byte binding between them. Reusing that small-document
    // proof avoids a second discovery round trip; object authentication below
    // still decides installation trust independently.
    metadata = validatedMetadata
  } else {
    // The metadata document is discovery evidence: it names the editions the
    // object tree carries and binds the package the reconstruction must
    // reproduce. Installation trust is established from the signed objects
    // themselves after they are fetched, never from this record.
    let metadataBytes = try mirrorDocumentFetch(
      host: host, port: port, path: servedReleasePrefix + "train.trm")
    let fetchedMetadata = try decodeTrainReleaseMetadata(metadataBytes)

    // A device starts discovery at the catalog, not at a metadata URL it was
    // handed out of band. Before any image object is fetched, require the
    // mirror's canonical catalog to publish this exact prefix and to bind the
    // exact metadata document just fetched. This keeps a perfectly reconstructible
    // but undiscoverable or misadvertised train from becoming release input and
    // fails before the large object transfer when discovery is broken.
    let catalogBytes = try mirrorDocumentFetch(
      host: host, port: port, path: root + trainReleaseCatalogObjectName)
    let catalog: TrainReleaseCatalog
    do {
      catalog = try decodeTrainReleaseCatalog(catalogBytes)
    } catch let error as TrainReleaseCatalogError {
      throw TrainMirrorFetchError.catalogMismatch(error.description)
    }
    guard let catalogEntry = catalog.entries.first(where: { $0.releasePrefix == releasePrefix })
    else { throw TrainMirrorFetchError.catalogMismatch("release prefix missing") }
    if catalogEntry.train != fetchedMetadata.train {
      throw TrainMirrorFetchError.catalogMismatch("train")
    }
    if catalogEntry.securityVersion != fetchedMetadata.securityVersion {
      throw TrainMirrorFetchError.catalogMismatch("security version")
    }
    if catalogEntry.kernelArchitecture != fetchedMetadata.kernelArchitecture {
      throw TrainMirrorFetchError.catalogMismatch("kernel architecture")
    }
    if catalogEntry.systemRoot != fetchedMetadata.systemRoot {
      throw TrainMirrorFetchError.catalogMismatch("system root")
    }
    if catalogEntry.packageDigest != fetchedMetadata.packageDigest {
      throw TrainMirrorFetchError.catalogMismatch("package digest")
    }
    if catalogEntry.packageBytes != fetchedMetadata.packageBytes {
      throw TrainMirrorFetchError.catalogMismatch("package bytes")
    }
    if catalogEntry.metadataBytes != UInt64(metadataBytes.count) {
      throw TrainMirrorFetchError.catalogMismatch("metadata bytes")
    }
    var metadataHash = SHA256()
    metadataBytes.withUnsafeBytes { metadataHash.update($0) }
    if catalogEntry.metadataDigest != metadataHash.finish() {
      throw TrainMirrorFetchError.catalogMismatch("metadata digest")
    }
    metadata = fetchedMetadata
  }

  var deltaBases: [Digest256] = []
  var seenBases = Set<String>()
  for edition in metadata.editions where !edition.baseRoot.isZero {
    guard seenBases.insert(editionDirectoryName(edition.baseRoot)).inserted else {
      throw TrainMirrorFetchError.metadataMismatch("duplicate delta edition base root")
    }
    deltaBases.append(edition.baseRoot)
  }
  deltaBases.sort { one, other in
    for index in 0..<32 {
      if one.byte(index) != other.byte(index) { return one.byte(index) < other.byte(index) }
    }
    return false
  }

  let objectPrefix = servedReleasePrefix + "objects/"
  let staging = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: staging) }
  do {
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
  } catch {
    throw TrainMirrorFetchError.invalidArguments("staging is not writable")
  }

  // Edition directories are part of the empty staging tree before workers
  // start, so concurrent object writers only ever create disjoint files.
  for base in deltaBases {
    do {
      try FileManager.default.createDirectory(
        at: staging.appendingPathComponent(editionDirectoryName(base)),
        withIntermediateDirectories: true)
    } catch {
      throw TrainMirrorFetchError.invalidArguments("staging is not writable")
    }
  }

  var fetchObjects: [MirrorFetchObject] = []
  for slot in [BootSlot.a, BootSlot.b] {
    fetchObjects.append(contentsOf: mirrorFetchObjects(slot: slot, deltaBases: deltaBases))
  }
  // Objects are independent byte streams and destination files. Bounded
  // workers claim that canonical sequence dynamically, overlapping transfers
  // while preserving object order for reports and first failures. A stored
  // failure closes the queue to later unstarted objects, while in-flight
  // transfers finish; each worker keeps the device's range-transport
  // connection open across the same-slot objects it claims.
  let objectSizes = try parallelSourceMapWithContext(
    count: fetchObjects.count,
    makeContext: {
      guard let worker = TrainMirrorObjectWorker(host: host, port: port)
      else {
        throw TrainMirrorFetchError.invalidArguments("empty host")
      }
      return worker
    }
  ) { worker, index in
    let object = fetchObjects[index]
    return try worker.withSource(
      for: object.slot, prefix: objectPrefix,
      invalidArguments: TrainMirrorFetchError.invalidArguments(
        "host or prefix cannot appear in a request")
    ) { source in
      try fetchMirrorObject(
        object, source: &source, staging: staging, buffer: worker.buffer,
        maximumBytes: try mirrorFetchMaximumBytes(object, metadata: metadata))
    }
  }
  let objectCount = objectSizes.count
  let byteCount = objectSizes.reduce(UInt64(0), +)

  // Installation trust: the assembled publication authenticates exactly as a
  // served publication directory authenticates, against the caller's
  // enrolled roots, trust policy, driver inventory, revocation state and
  // security floor.
  let report = try validate(staging)

  // The discovery evidence must describe the train the objects authenticate
  // as: a mirror serving a valid train it does not describe is a mismatch,
  // never a reconstruction.
  guard metadata.train == report.train else {
    throw TrainMirrorFetchError.metadataMismatch("train")
  }
  guard metadata.securityVersion == report.securityVersion else {
    throw TrainMirrorFetchError.metadataMismatch("security version")
  }
  guard metadata.systemRoot == report.systemRoot else {
    throw TrainMirrorFetchError.metadataMismatch("system root")
  }
  guard metadata.kernelDigest == report.kernelDigest else {
    throw TrainMirrorFetchError.metadataMismatch("kernel digest")
  }
  if let architecture = report.kernelArchitecture, architecture != metadata.kernelArchitecture {
    throw TrainMirrorFetchError.metadataMismatch("kernel architecture")
  }
  guard deltaBases == report.deltaBases else {
    throw TrainMirrorFetchError.metadataMismatch("delta editions")
  }
  let rootManifest = try fetchedManifest(staging, path: "TRAIN-A.MAN")
  guard metadata.systemCallTable == rootManifest.systemCallTable else {
    throw TrainMirrorFetchError.metadataMismatch("system call table")
  }
  // The edition records are discovery evidence too: size and digest of every
  // image must be exactly what the authenticated objects carry, including
  // the whole-image edition. The package digest check below binds the
  // archive, but it must not excuse metadata that misdescribes how a device
  // selects or verifies an edition.
  let fetchedEditions = try fetchedEditionInventory(
    staging, rootManifest: rootManifest, deltaBases: deltaBases)
  guard metadata.editions == fetchedEditions else {
    throw TrainMirrorFetchError.metadataMismatch("edition inventory")
  }

  // Reproduce the canonical archive. TPK1 packing is deterministic, so the
  // authenticated tree packs to exactly the bytes release automation
  // published; the metadata's bound size and SHA-256 are the proof. Format
  // version 2 is the current canonical output; a train published before
  // shared extents reproduces in format version 1 instead, because both
  // canonical spellings remain implementable.
  var reproduced: TrainPackageContents?
  var formatVersion: UInt64 = 0
  let finalOutput = URL(fileURLWithPath: output)
  for version in [UInt64(2), UInt64(1)] {
    // A candidate archive is not evidence until its digest and size prove it
    // is the package the metadata binds. Pack therefore publishes only to a
    // private sibling; the operator-visible output appears in one rename
    // after that proof, never for the mismatched spelling tried first.
    let candidate = atomicStagingURL(for: finalOutput)
    var keepCandidate = false
    defer { if !keepCandidate { try? FileManager.default.removeItem(at: candidate) } }
    let contents = try packTrainPublication(
      directory: staging.path, output: candidate.path, formatVersion: version)
    guard contents.packageDigest == metadata.packageDigest,
      contents.packageBytes == metadata.packageBytes
    else { continue }
    guard !FileManager.default.fileExists(atPath: output) else {
      throw TrainMirrorFetchError.outputConflict(output)
    }
    guard moveAtomicOutputIntoPlace(staging: candidate, final: finalOutput) else {
      if FileManager.default.fileExists(atPath: output) {
        throw TrainMirrorFetchError.outputConflict(output)
      }
      throw TrainMirrorFetchError.unwritable(output)
    }
    keepCandidate = true
    reproduced = contents
    formatVersion = version
    break
  }
  guard let contents = reproduced else {
    throw TrainMirrorFetchError.packageMismatch(
      "neither canonical archive spelling reproduces the bound size and digest")
  }
  return TrainMirrorFetchReport(
    train: report, metadata: metadata, objects: objectCount, bytes: byteCount,
    packageDigest: contents.packageDigest, packageBytes: contents.packageBytes,
    formatVersion: formatVersion, wholePackageDigest: contents.wholePackageDigest)
}

/// Reconstruct a train package from a mirror with an already composed train
/// authority. Internal: tests drive fixture authorities through it.
@discardableResult
func fetchTrainMirrorPackage(
  host: String, port: UInt16, root: String = "/", releasePrefix: String,
  output: String, authority: TrainPackageAuthority, securityFloor: UInt64 = 0
) throws -> TrainMirrorFetchReport {
  try fetchTrainMirrorPackage(
    host: host, port: port, root: root, releasePrefix: releasePrefix,
    output: output
  ) { staging in
    try validateTrainPublication(
      directory: staging, authority: authority, securityFloor: securityFloor)
  }
}

/// Reconstruct the canonical train package archive of one release from the
/// mirror serving it, under explicit installation trust. `root` is the
/// mirror document root's URL path, starting and ending with `/`; `/` is
/// the server root. The release prefix is the catalog layout prefix the
/// release is published under inside that root, also starting and ending
/// with `/`. The metadata document is fetched from `train.trm` below the
/// release prefix below the document root, and every object is fetched
/// through the device's own HTTP/1.1 range transport from that prefix's
/// `objects/` tree, exactly as a device fetches them. Before that object
/// transfer, the canonical catalog at the document root must publish the
/// exact release prefix and bind the served metadata document byte for byte.
/// The assembled publication authenticates exactly as
/// `validateTrainPublication` authenticates a served directory before one
/// output byte is written, the canonical archive is reproduced from those
/// authenticated bytes, and the reproduction must be exactly the package
/// the served metadata binds by size and SHA-256 - a mirror whose objects
/// and metadata do not describe one train never produces output. Independent
/// object transfers run in parallel bounded to the host's processor count,
/// with the canonical object sequence claimed dynamically, per-worker
/// connection reuse across the same-slot objects a worker claims and no
/// shared destination state; canonical transfer order, byte totals and first
/// failure identity are unchanged. A stored failure closes the shared claim
/// gate to later unstarted objects while transfers already in flight finish.
/// The output must not already exist and is published atomically by the pack
/// contract.
@discardableResult
public func fetchTrainMirrorPackage(
  host: String, port: UInt16, root: String = "/", releasePrefix: String,
  output: String, options: TrainPublicationValidationOptions
) throws -> TrainMirrorFetchReport {
  try validatedOptions(options)
  return try fetchTrainMirrorPackage(
    host: host, port: port, root: root, releasePrefix: releasePrefix,
    output: output
  ) { staging in
    try validateTrainExtraction(extraction: staging, options: options)
  }
}

/// Validate an existing train package archive against the canonical archive
/// one served mirror currently reconstructs, under explicit installation
/// trust.
///
/// This is the return-path half of `fetchTrainMirrorPackage`. The validator
/// performs the same catalog, metadata, bounded object transfer and
/// installation-trust reconstruction into private temporary storage, then
/// compares the reproduced TPK1 archive with `package` byte for byte in
/// bounded chunks. It never writes beside or replaces the presented package.
/// The mirror still supplies no trust: the fetched objects authenticate as a
/// publication exactly as `validateTrainPublication` requires, the reproduced
/// archive must be the size and SHA-256 the catalog-bound served metadata
/// publishes, and the local archive must be exactly those bytes. A valid but
/// different local train, a substituted mirror object, changed discovery
/// metadata or a missing, linked, truncated or mutated local archive fails
/// closed as `packageMismatch` or as the more precise discovery, transport or
/// authentication failure encountered first.
///
/// The returned report is the reconstruction report and carries the package
/// size and digest the comparison proved. Validation intentionally performs
/// the mirror transfer again rather than trusting a filename or a previous
/// fetch: `mirrorfetchcheck` is the operation release automation uses when it
/// must know that a retained artifact and the mirror's current publication
/// still reconstruct one canonical package.
@discardableResult
public func validateTrainMirrorPackageFetch(
  host: String, port: UInt16, root: String = "/", releasePrefix: String,
  package: String, options: TrainPublicationValidationOptions
) throws -> TrainMirrorFetchReport {
  try validatedOptions(options)
  return try validateTrainMirrorPackageFetch(
    host: host, port: port, root: root, releasePrefix: releasePrefix,
    package: package
  ) { staging in
    try validateTrainExtraction(extraction: staging, options: options)
  }
}

/// Validate an existing package against a mirror reconstruction with an
/// already composed train authority. Internal: tests drive fixture
/// authorities through it.
@discardableResult
func validateTrainMirrorPackageFetch(
  host: String, port: UInt16, root: String = "/", releasePrefix: String,
  package: String, authority: TrainPackageAuthority, securityFloor: UInt64 = 0
) throws -> TrainMirrorFetchReport {
  try validateTrainMirrorPackageFetch(
    host: host, port: port, root: root, releasePrefix: releasePrefix,
    package: package
  ) { staging in
    try validateTrainPublication(
      directory: staging, authority: authority, securityFloor: securityFloor)
  }
}

/// Shared implementation of mirror-fetch validation. The reproduction is
/// written only to private temporary storage because the package being
/// validated may be the operator's only retained artifact; even a mirror or
/// local comparison failure must never mutate it.
private func validateTrainMirrorPackageFetch(
  host: String, port: UInt16, root: String, releasePrefix: String,
  package: String, validate: (URL) throws -> TrainPublicationReport
) throws -> TrainMirrorFetchReport {
  let packageURL = URL(fileURLWithPath: package)
  guard let values = try? packageURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
    values.isRegularFile == true, values.isSymbolicLink != true
  else {
    throw TrainMirrorFetchError.packageMismatch("presented archive is not a regular file")
  }
  let reproduction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).path
  defer { try? FileManager.default.removeItem(atPath: reproduction) }
  let report = try fetchTrainMirrorPackage(
    host: host, port: port, root: root, releasePrefix: releasePrefix,
    output: reproduction, validate: validate)
  guard
    let compared = exactPackagingFileBytesAndDigest(
      packageURL, URL(fileURLWithPath: reproduction)),
    compared.bytes == report.packageBytes,
    compared.digest == report.wholePackageDigest
  else {
    throw TrainMirrorFetchError.packageMismatch(
      "presented archive does not reproduce the served package")
  }
  return report
}

import Foundation
import TarwinBoot
import TarwinImage
import TarwinUpdate

// Served-mirror discovery validation. `validateTrainMirror` proves the
// train object payload a mirror serves is the authenticated publication,
// but a device never starts from the objects: it discovers the train
// through the mirror's document tree, reading `catalog.trc` at the mirror
// root and the canonical TRM1 metadata at `<prefix>train.trm` before it
// selects anything. A mirror that serves perfect objects but a stale,
// tampered or missing discovery document publishes a train devices cannot
// select, or worse, select incorrectly. `validateTrainMirrorDiscovery`
// closes that half of the distribution loop: the package authenticates end
// to end, its canonical metadata is derived from the authenticated
// extraction, and both discovery documents are fetched over the same
// plain HTTP/1.1 transport and checked against what the authenticated
// train requires. The served metadata must reproduce the canonical bytes
// exactly, and the catalog must decode as a canonical TRC1 record carrying
// an entry for this release prefix whose train facts match the
// authenticated train and whose size and SHA-256 binding match the exact
// metadata bytes the mirror served.
//
// Discovery documents are small bounded records - a catalog is at most
// 1024 fixed entries - so validation reads each document in one bounded
// fetch; the framing cap exists so a hostile or broken mirror cannot
// stream unbounded bytes into release tooling.

/// The largest discovery document validation accepts: the canonical
/// maximum catalog size plus framing slack. TRC1 caps at 1024 entries of
/// at most 132 fixed bytes plus a 512-byte prefix, so one megabyte is far
/// above every legitimate document while still bounding a hostile stream.
public let trainMirrorDiscoveryMaximumDocumentBytes = 1 << 20

/// The first way served-mirror discovery validation fails its contract.
public enum TrainMirrorDiscoveryError: Error, Equatable, CustomStringConvertible {
  /// The host, document root or release prefix cannot appear in a request.
  case invalidArguments(String)
  /// A fetch was interrupted, refused or ended before the framed document.
  case documentTransport(String, String)
  /// The mirror answered the document with a non-200 status.
  case documentStatus(String, Int)
  /// The mirror answered with a transfer coding, which the plain
  /// document-fetch contract rejects whatever the coding carries.
  case documentCoded(String)
  /// The mirror's framing lied: bytes past the content length, or a stream
  /// that never ends.
  case documentFraming(String)
  /// The document exceeds the bounded discovery-document size.
  case documentOversized(String)
  /// The served `train.trm` is not byte-for-byte the canonical metadata of
  /// the authenticated package.
  case metadataMismatch(String)
  /// The served catalog does not decode as a canonical TRC1 record.
  case catalogMalformed(String)
  /// The catalog carries no entry for this release prefix.
  case catalogEntryMissing(String)
  /// The entry's train facts are not the authenticated train's.
  case catalogEntryMismatch(String)
  /// The entry's metadata size and digest do not bind the exact metadata
  /// bytes the mirror served.
  case catalogMetadataBinding(String)

  public var description: String {
    switch self {
    case .invalidArguments(let detail): return "invalid mirror discovery arguments: \(detail)"
    case .documentTransport(let document, let detail):
      return "mirror fetch of \(document) failed: \(detail)"
    case .documentStatus(let document, let status):
      return "mirror answered \(document) with status \(status)"
    case .documentCoded(let document):
      return "mirror answered \(document) with a transfer coding"
    case .documentFraming(let document):
      return "mirror framing of \(document) does not match its bytes"
    case .documentOversized(let document):
      return "mirror document \(document) exceeds the bounded discovery size"
    case .metadataMismatch(let document):
      return "served metadata \(document) does not reproduce the authenticated train's"
    case .catalogMalformed(let detail): return "served catalog is not canonical: \(detail)"
    case .catalogEntryMissing(let prefix):
      return "served catalog carries no entry for \(prefix)"
    case .catalogEntryMismatch(let detail):
      return "served catalog entry disagrees with the authenticated train: \(detail)"
    case .catalogMetadataBinding(let detail):
      return "served catalog entry does not bind the served metadata: \(detail)"
    }
  }
}

/// What validating a mirror's discovery documents established.
public struct TrainMirrorDiscoveryReport: Equatable {
  /// The authenticated train the discovery documents describe.
  public var train: TrainPublicationReport
  /// The canonical metadata the mirror proved to serve byte for byte.
  public var metadata: TrainReleaseMetadata
  /// The catalog entry selecting this release.
  public var catalogEntry: TrainReleaseCatalogEntry
  /// The entries the served catalog carries across every release.
  public var catalogEntries: Int
  /// The bytes of the served metadata document.
  public var metadataBytes: UInt64
  /// The bytes of the served catalog document.
  public var catalogBytes: UInt64
  /// Canonical digest of the exact discovery-document pair validation
  /// accepted. The transcript frames catalog byte count and bytes followed by
  /// metadata byte count and bytes, so evidence binds the complete served
  /// discovery boundary rather than only the selected catalog entry.
  public var documentDigest: Digest256

  public init(
    train: TrainPublicationReport, metadata: TrainReleaseMetadata,
    catalogEntry: TrainReleaseCatalogEntry, catalogEntries: Int,
    metadataBytes: UInt64, catalogBytes: UInt64, documentDigest: Digest256
  ) {
    self.train = train
    self.metadata = metadata
    self.catalogEntry = catalogEntry
    self.catalogEntries = catalogEntries
    self.metadataBytes = metadataBytes
    self.catalogBytes = catalogBytes
    self.documentDigest = documentDigest
  }
}

/// One ASCII printable byte string is a valid request target: no controls,
/// no spaces, no delimiters the request line cannot carry.
private func validMirrorRequestTarget(_ path: String) -> Bool {
  for byte in path.utf8 where byte < 0x21 || byte > 0x7e { return false }
  return !path.isEmpty
}

/// Parse one HTTP content-length field value. The wire form is decimal
/// digits only; signs and embedded whitespace are not alternate spellings a
/// validator may accept because another reader of the same response need
/// not accept them.
private func mirrorDocumentContentLength(_ value: String) -> Int? {
  guard !value.isEmpty else { return nil }
  var length = 0
  for byte in value.utf8 {
    guard byte >= 0x30, byte <= 0x39 else { return nil }
    let digit = Int(byte - 0x30)
    let (timesTen, multiplyOverflow) = length.multipliedReportingOverflow(by: 10)
    let (sum, addOverflow) = timesTen.addingReportingOverflow(digit)
    guard !multiplyOverflow, !addOverflow else { return nil }
    length = sum
  }
  return length
}

/// One incremental parse of the bytes a mirror answered with. The document
/// is `complete` as soon as its framing is satisfied - a mirror that keeps
/// the connection open for reuse must not stall the fetch past the end of
/// the document it already delivered.
private enum MirrorDocumentFraming {
  case complete([UInt8])
  case incomplete
}

/// Parse the response head and whatever body bytes have arrived. A
/// content-length-framed document is complete exactly when its declared
/// bytes have arrived; more bytes than the length declares is a framing
/// violation rather than slack, because a correct mirror never appends
/// bytes to a closed document response.
private func mirrorDocumentParse(
  path: String, received: [UInt8], endOfStream: Bool
) throws -> MirrorDocumentFraming {
  var headEnd: Int?
  if received.count >= 4 {
    for index in 0...(received.count - 4) {
      if received[index] == 0x0d, received[index + 1] == 0x0a,
        received[index + 2] == 0x0d, received[index + 3] == 0x0a
      {
        headEnd = index + 4
        break
      }
    }
  }
  guard let end = headEnd else {
    if endOfStream {
      throw TrainMirrorDiscoveryError.documentTransport(path, "unterminated response head")
    }
    return .incomplete
  }
  let head = String(decoding: received[0..<end], as: UTF8.self)
  let lines = head.split(separator: "\r\n", omittingEmptySubsequences: false)
  guard let statusLine = lines.first else {
    throw TrainMirrorDiscoveryError.documentTransport(path, "empty response head")
  }
  let statusParts = statusLine.split(separator: " ")
  guard statusParts.count >= 2, let status = Int(statusParts[1]) else {
    throw TrainMirrorDiscoveryError.documentTransport(path, "malformed status line")
  }
  guard status == 200 else {
    throw TrainMirrorDiscoveryError.documentStatus(path, status)
  }
  var contentLength: Int?
  for line in lines.dropFirst() {
    guard let colon = line.firstIndex(of: ":") else { continue }
    let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
    let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    if name == "transfer-encoding" {
      throw TrainMirrorDiscoveryError.documentCoded(path)
    }
    if name == "content-length" {
      // A second length makes the body boundary ambiguous even when the two
      // values agree: intermediaries are not required to collapse or even
      // interpret duplicate length fields in the same order as this reader.
      // Discovery validation is exact, so the only admissible framing is one
      // length field (or connection close when none exists).
      guard contentLength == nil, let length = mirrorDocumentContentLength(value) else {
        throw TrainMirrorDiscoveryError.documentFraming(path)
      }
      contentLength = length
    }
  }
  let arrived = received.count - end
  if let length = contentLength {
    if arrived < length {
      if endOfStream {
        throw TrainMirrorDiscoveryError.documentTransport(path, "document truncated")
      }
      return .incomplete
    }
    guard arrived == length else {
      throw TrainMirrorDiscoveryError.documentFraming(path)
    }
    return .complete(Array(received[end...]))
  }
  // Without a declared length the connection's end frames the document.
  if endOfStream { return .complete(Array(received[end...])) }
  return .incomplete
}

/// Fetch one small discovery document over the plain HTTP/1.1 transport a
/// mirror serves. The request asks for the whole document and closes, so
/// the response is either content-length framed exactly or delimited by
/// the connection's end. A transfer coding, a non-200 status, bytes past
/// the declared length or a stream that grows past the discovery bound all
/// fail closed.
func mirrorDocumentFetch(
  host: String, port: UInt16, path: String
) throws -> [UInt8] {
  guard validMirrorRequestTarget(path), validMirrorRequestTarget(host) else {
    throw TrainMirrorDiscoveryError.invalidArguments("host or path cannot appear in a request")
  }
  var connection = TrainMirrorConnection(host: host, port: port)
  guard connection.open() else {
    throw TrainMirrorDiscoveryError.documentTransport(path, "connection refused")
  }
  defer { connection.close() }
  let requestBytes = Array(
    "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nAccept: */*\r\nConnection: close\r\n\r\n".utf8)
  let sent = requestBytes.withUnsafeBufferPointer { buffer in
    connection.send(UnsafeRawBufferPointer(buffer))
  }
  guard sent == requestBytes.count else {
    throw TrainMirrorDiscoveryError.documentTransport(path, "request interrupted")
  }

  var received: [UInt8] = []
  received.reserveCapacity(1 << 16)
  var scratch = [UInt8](repeating: 0, count: 1 << 16)
  while true {
    switch try mirrorDocumentParse(path: path, received: received, endOfStream: false) {
    case .complete(let body): return body
    case .incomplete: break
    }
    let count = scratch.withUnsafeMutableBytes { buffer in
      connection.receive(into: buffer)
    }
    guard let count else {
      throw TrainMirrorDiscoveryError.documentTransport(path, "response interrupted")
    }
    if count == 0 {
      // The stream ended: whatever framing the mirror declared is final.
      switch try mirrorDocumentParse(path: path, received: received, endOfStream: true) {
      case .complete(let body): return body
      case .incomplete:
        throw TrainMirrorDiscoveryError.documentTransport(path, "empty response")
      }
    }
    received += scratch[0..<count]
    guard received.count <= trainMirrorDiscoveryMaximumDocumentBytes + (1 << 16) else {
      throw TrainMirrorDiscoveryError.documentOversized(path)
    }
  }
}

private func mirrorDiscoveryUpdateWord(_ hash: inout SHA256, _ value: UInt64) {
  var frame = [UInt8](repeating: 0, count: 8)
  for index in 0..<8 { frame[index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
  frame.withUnsafeBytes { hash.update($0) }
}

/// Commit to the complete discovery pair exactly as served. Fixed catalog-
/// then-metadata order makes the transcript independent of fetch order while
/// explicit sizes prevent boundary shifting between the two small documents.
private func mirrorDiscoveryDocumentDigest(catalog: [UInt8], metadata: [UInt8]) -> Digest256 {
  var hash = SHA256()
  Array("TPK1-mirror-discovery\0".utf8).withUnsafeBytes { hash.update($0) }
  mirrorDiscoveryUpdateWord(&hash, 2)
  mirrorDiscoveryUpdateWord(&hash, UInt64(catalog.count))
  catalog.withUnsafeBytes { hash.update($0) }
  mirrorDiscoveryUpdateWord(&hash, UInt64(metadata.count))
  metadata.withUnsafeBytes { hash.update($0) }
  return hash.finish()
}

/// Validate the discovery chain of one authenticated extraction: derive
/// the canonical metadata from the digest-bound objects, then compare the
/// served documents against what the train requires.
private func validateExtractedMirrorDiscovery(
  contents: TrainPackageContents, extraction: URL, report: TrainPublicationReport,
  host: String, port: UInt16, root: String, releasePrefix: String
) throws -> TrainMirrorDiscoveryReport {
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
  let encodedMetadata = encodeTrainReleaseMetadata(metadata)

  let prefixInside = String(releasePrefix.dropFirst())
  let metadataPath = root + prefixInside + "train.trm"
  let catalogPath = root + trainReleaseCatalogObjectName

  let servedMetadata = try mirrorDocumentFetch(host: host, port: port, path: metadataPath)
  guard servedMetadata == encodedMetadata else {
    throw TrainMirrorDiscoveryError.metadataMismatch(metadataPath)
  }
  let servedCatalog = try mirrorDocumentFetch(host: host, port: port, path: catalogPath)
  let catalog: TrainReleaseCatalog
  do {
    catalog = try decodeTrainReleaseCatalog(servedCatalog)
  } catch let error as TrainReleaseCatalogError {
    throw TrainMirrorDiscoveryError.catalogMalformed(error.description)
  }
  guard let entry = catalog.entries.first(where: { $0.releasePrefix == releasePrefix }) else {
    throw TrainMirrorDiscoveryError.catalogEntryMissing(releasePrefix)
  }
  if entry.train != metadata.train {
    throw TrainMirrorDiscoveryError.catalogEntryMismatch("train")
  }
  if entry.securityVersion != metadata.securityVersion {
    throw TrainMirrorDiscoveryError.catalogEntryMismatch("security version")
  }
  if entry.kernelArchitecture != metadata.kernelArchitecture {
    throw TrainMirrorDiscoveryError.catalogEntryMismatch("kernel architecture")
  }
  if entry.systemRoot != metadata.systemRoot {
    throw TrainMirrorDiscoveryError.catalogEntryMismatch("system root")
  }
  if entry.packageDigest != metadata.packageDigest {
    throw TrainMirrorDiscoveryError.catalogEntryMismatch("package digest")
  }
  if entry.packageBytes != metadata.packageBytes {
    throw TrainMirrorDiscoveryError.catalogEntryMismatch("package bytes")
  }
  if entry.metadataBytes != UInt64(servedMetadata.count) {
    throw TrainMirrorDiscoveryError.catalogMetadataBinding("metadata bytes")
  }
  var hash = SHA256()
  servedMetadata.withUnsafeBytes { hash.update($0) }
  if entry.metadataDigest != hash.finish() {
    throw TrainMirrorDiscoveryError.catalogMetadataBinding("metadata digest")
  }
  return TrainMirrorDiscoveryReport(
    train: report, metadata: metadata, catalogEntry: entry,
    catalogEntries: catalog.entries.count,
    metadataBytes: UInt64(servedMetadata.count), catalogBytes: UInt64(servedCatalog.count),
    documentDigest: mirrorDiscoveryDocumentDigest(
      catalog: servedCatalog, metadata: servedMetadata))
}

private func validMirrorDiscoveryArguments(root: String, releasePrefix: String) throws {
  guard validCatalogPrefix(root) else {
    throw TrainMirrorDiscoveryError.invalidArguments("document root is not a URL path")
  }
  guard validCatalogPrefix(releasePrefix) else {
    throw TrainMirrorDiscoveryError.invalidArguments("release prefix is not a URL path")
  }
}

/// Validate a mirror's discovery chain with an already composed authority.
/// Internal: tests drive fixture authorities through it.
@discardableResult
func validateTrainMirrorDiscovery(
  package: String, host: String, port: UInt16, root: String, releasePrefix: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0
) throws -> TrainMirrorDiscoveryReport {
  try validMirrorDiscoveryArguments(root: root, releasePrefix: releasePrefix)
  let extraction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: extraction) }
  let contents = try extractTrainPackage(path: package, directory: extraction.path, durable: false)
  let report = try validateTrainPublication(
    directory: extraction, authority: authority, securityFloor: securityFloor)
  try checkArchiveHeader(contents: contents, report: report)
  return try validateExtractedMirrorDiscovery(
    contents: contents, extraction: extraction, report: report,
    host: host, port: port, root: root, releasePrefix: releasePrefix)
}

/// Validate that the mirror at `host`:`port` publishes the exact discovery
/// chain of one authenticated train package: the canonical `train.trm`
/// metadata byte for byte under `root` + `releasePrefix`, and a canonical
/// `catalog.trc` at the document root carrying an entry for this prefix
/// whose train facts match the authenticated train and whose size and
/// digest bind the exact served metadata bytes. The package authenticates
/// end to end under installation trust first; discovery validation can
/// never describe bytes the artifact did not authenticate.
///
/// `root` is the mirror document root's URL path, starting and ending with
/// `/`; `/` is the server root. `releasePrefix` is the catalog layout
/// prefix of the release, exactly as it appears in the catalog.
@discardableResult
public func validateTrainMirrorDiscovery(
  package: String, host: String, port: UInt16, root: String, releasePrefix: String,
  options: TrainPublicationValidationOptions
) throws -> TrainMirrorDiscoveryReport {
  try validatedOptions(options)
  try validMirrorDiscoveryArguments(root: root, releasePrefix: releasePrefix)
  let extraction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: extraction) }
  let contents = try extractTrainPackage(path: package, directory: extraction.path, durable: false)
  let report = try validateTrainExtraction(extraction: extraction, options: options)
  try checkArchiveHeader(contents: contents, report: report)
  return try validateExtractedMirrorDiscovery(
    contents: contents, extraction: extraction, report: report,
    host: host, port: port, root: root, releasePrefix: releasePrefix)
}

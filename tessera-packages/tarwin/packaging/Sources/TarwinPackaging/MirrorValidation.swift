import Foundation
import TarwinBoot
import TarwinUpdate

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif os(Windows)
  import WinSDK
#endif

// Served-mirror validation. Release automation uploads the validated
// publication behind an HTTP/1.1 mirror, and everything a device downloads
// comes from that mirror, not from the staging directory the archive was
// packed from. `tarwin-package-check` proves the staged bytes authenticate
// and `validateTrainPackage` proves the artifact does; neither proves the
// bytes the mirror actually serves are those bytes. `validateTrainMirror`
// closes the distribution loop: it authenticates the package end to end,
// then fetches every object of every edition from the mirror exactly as a
// device fetches it - the same request shape, the same response rules, the
// same `HttpTrainSource` transport the update service composes - and
// compares every delivered byte against the authenticated extraction. A
// mirror that serves one wrong, missing or additional byte fails the check
// before release automation treats the upload as published.
//
// The transport is plain HTTP/1.1 over TCP because the device contract is:
// object integrity comes from the signed manifests, never from the channel.

/// The first way a mirror fails the served-publication contract.
public enum TrainMirrorValidationError: Error, Equatable, CustomStringConvertible {
  /// The host or prefix cannot appear in a request line.
  case invalidArguments(String)
  /// A fetch was interrupted or refused; `HttpTrainFailure` says how.
  case transport(String, HttpTrainFailure)
  /// The object ends on the mirror before the authenticated object's bytes.
  case objectTruncated(String)
  /// The mirror carries bytes past the authenticated object's end.
  case objectOverlong(String)
  /// The mirror serves other bytes than the authenticated object, at this
  /// offset.
  case objectMismatch(String, UInt64)

  public var description: String {
    switch self {
    case .invalidArguments(let detail): return "invalid mirror arguments: \(detail)"
    case .transport(let object, let failure):
      return "mirror fetch of \(object) failed: \(failure)"
    case .objectTruncated(let object):
      return "mirror object \(object) ends before the authenticated object"
    case .objectOverlong(let object):
      return "mirror object \(object) carries bytes past the authenticated object's end"
    case .objectMismatch(let object, let offset):
      return "mirror object \(object) differs from the authenticated object at byte \(offset)"
    }
  }
}

/// What validating a mirror established.
public struct TrainMirrorReport: Equatable {
  public var train: TrainPublicationReport
  /// The publication objects byte-compared against the mirror.
  public var objects: Int
  /// The bytes fetched and compared, every object of every edition once.
  public var bytes: UInt64
  /// Canonical digest of the exact object tree. Extraction established this
  /// digest while writing the authenticated objects, and the byte-for-byte
  /// served comparison carries it to the mirror payload without a second
  /// large-object pass solely for audit evidence.
  public var treeDigest: Digest256

  public init(
    train: TrainPublicationReport, objects: Int, bytes: UInt64, treeDigest: Digest256
  ) {
    self.train = train
    self.objects = objects
    self.bytes = bytes
    self.treeDigest = treeDigest
  }
}

#if os(Windows)
  private typealias SocketHandle = UInt
  private let invalidSocketHandle: UInt = UInt.max
#else
  private typealias SocketHandle = Int32
  private let invalidSocketHandle: Int32 = -1
#endif

private func mirrorSocket(_ family: Int32, _ type: Int32, _ proto: Int32) -> SocketHandle {
  #if os(Windows)
    return WinSDK.socket(family, type, proto)
  #elseif canImport(Darwin)
    return Darwin.socket(family, type, proto)
  #elseif canImport(Glibc)
    return Glibc.socket(family, type, proto)
  #else
    return Musl.socket(family, type, proto)
  #endif
}

#if os(Windows)
  private func mirrorConnect(
    _ socket: SocketHandle, _ address: UnsafePointer<sockaddr>?, _ length: Int32
  ) -> Int32 {
    WinSDK.connect(socket, address, length)
  }

  private func mirrorSend(
    _ socket: SocketHandle, _ bytes: UnsafeRawPointer, _ count: Int
  ) -> Int {
    Int(
      WinSDK.send(
        socket, bytes.assumingMemoryBound(to: CChar.self), Int32(min(count, Int(Int32.max))), 0))
  }

  private func mirrorReceive(
    _ socket: SocketHandle, into bytes: UnsafeMutableRawPointer, _ count: Int
  ) -> Int {
    Int(
      WinSDK.recv(
        socket, bytes.assumingMemoryBound(to: CChar.self), Int32(min(count, Int(Int32.max))), 0))
  }
#else
  private func mirrorConnect(
    _ socket: SocketHandle, _ address: UnsafePointer<sockaddr>?, _ length: socklen_t
  ) -> Int32 {
    #if canImport(Darwin)
      return Darwin.connect(socket, address, length)
    #elseif canImport(Glibc)
      return Glibc.connect(socket, address, length)
    #else
      return Musl.connect(socket, address, length)
    #endif
  }

  private func mirrorSend(
    _ socket: SocketHandle, _ bytes: UnsafeRawPointer, _ count: Int
  ) -> Int {
    #if canImport(Darwin)
      return Darwin.send(socket, bytes, count, 0)
    #elseif canImport(Glibc)
      return Glibc.send(socket, bytes, count, MSG_NOSIGNAL)
    #else
      return Musl.send(socket, bytes, count, MSG_NOSIGNAL)
    #endif
  }

  private func mirrorReceive(
    _ socket: SocketHandle, into bytes: UnsafeMutableRawPointer, _ count: Int
  ) -> Int {
    #if canImport(Darwin)
      return Darwin.recv(socket, bytes, count, 0)
    #elseif canImport(Glibc)
      return Glibc.recv(socket, bytes, count, 0)
    #else
      return Musl.recv(socket, bytes, count, 0)
    #endif
  }
#endif

private func closeSocket(_ socket: SocketHandle) {
  #if os(Windows)
    closesocket(socket)
  #elseif canImport(Darwin)
    Darwin.close(socket)
  #elseif canImport(Glibc)
    Glibc.close(socket)
  #elseif canImport(Musl)
    Musl.close(socket)
  #endif
}

/// A blocking host-side `TrainConnection` over one TCP socket, for release
/// tooling. The device's connections are LibTessera stream endpoints; the
/// wire contract is identical, so the same `HttpTrainSource` serves both.
///
/// Resolve and connect are blocking operations without their own deadline:
/// the caller chooses when to give up on the tool as a whole. Sends and
/// receives carry a timeout so a mirror that accepts a connection and then
/// stalls cannot hang validation forever; a timed-out operation is a
/// transport failure like any other interruption.
public struct TrainMirrorConnection: TrainConnection {
  public let host: String
  public let port: UInt16
  /// Send and receive timeout in whole seconds.
  public var timeoutSeconds: UInt32

  private var socket: SocketHandle = invalidSocketHandle

  public init(host: String, port: UInt16, timeoutSeconds: UInt32 = 30) {
    self.host = host
    self.port = port
    self.timeoutSeconds = timeoutSeconds
  }

  #if os(Windows)
    private static let wsaStarted: Bool = {
      var data = WSADATA()
      return WSAStartup(0x0202, &data) == 0
    }()
  #endif

  public var isOpen: Bool { socket != invalidSocketHandle }

  public mutating func open() -> Bool {
    close()
    #if os(Windows)
      guard TrainMirrorConnection.wsaStarted else { return false }
    #endif
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    #if os(Windows)
      hints.ai_socktype = SOCK_STREAM.rawValue
    #elseif canImport(Glibc) || canImport(Musl)
      hints.ai_socktype = SOCK_STREAM.rawValue
    #else
      hints.ai_socktype = SOCK_STREAM
    #endif
    var result: UnsafeMutablePointer<addrinfo>?
    let status = host.withCString { name in
      String(port).withCString { service in
        getaddrinfo(name, service, &hints, &result)
      }
    }
    guard status == 0, let first = result else { return false }
    defer { freeaddrinfo(first) }

    var current: UnsafeMutablePointer<addrinfo>? = first
    while let address = current {
      let candidate = mirrorSocket(
        address.pointee.ai_family, address.pointee.ai_socktype, address.pointee.ai_protocol)
      if candidate != invalidSocketHandle {
        #if os(Windows)
          let connected = mirrorConnect(
            candidate, address.pointee.ai_addr, Int32(address.pointee.ai_addrlen)) == 0
        #else
          let connected = mirrorConnect(
            candidate, address.pointee.ai_addr, address.pointee.ai_addrlen) == 0
        #endif
        if connected {
          applyTimeouts(to: candidate)
          socket = candidate
          return true
        }
        closeSocket(candidate)
      }
      current = address.pointee.ai_next
    }
    return false
  }

  private func applyTimeouts(to candidate: SocketHandle) {
    #if os(Windows)
      var milliseconds = timeoutSeconds &* 1000
      setsockopt(
        candidate, SOL_SOCKET, SO_RCVTIMEO,
        &milliseconds, Int32(MemoryLayout<UInt32>.size))
      setsockopt(
        candidate, SOL_SOCKET, SO_SNDTIMEO,
        &milliseconds, Int32(MemoryLayout<UInt32>.size))
    #else
      var timeout = timeval()
      timeout.tv_sec = Int(timeoutSeconds)
      setsockopt(
        candidate, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
      setsockopt(
        candidate, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
      #if canImport(Darwin)
        var noSigpipe: Int32 = 1
        setsockopt(
          candidate, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size))
      #endif
    #endif
  }

  public mutating func send(_ bytes: UnsafeRawBufferPointer) -> Int? {
    guard isOpen else { return nil }
    guard let base = bytes.baseAddress, !bytes.isEmpty else { return bytes.isEmpty ? 0 : nil }
    var written = 0
    while written < bytes.count {
      let sent = mirrorSend(socket, base.advanced(by: written), bytes.count - written)
      guard sent > 0 else { return written == 0 ? nil : written }
      written += sent
    }
    return written
  }

  public mutating func receive(into buffer: UnsafeMutableRawBufferPointer) -> Int? {
    guard isOpen else { return nil }
    guard let base = buffer.baseAddress, !buffer.isEmpty else { return buffer.isEmpty ? 0 : nil }
    let count = mirrorReceive(socket, into: base, buffer.count)
    guard count >= 0 else { return nil }
    return count
  }

  public mutating func close() {
    guard isOpen else { return }
    closeSocket(socket)
    socket = invalidSocketHandle
  }
}

/// One publication object as the mirror serves it: the artifact and slot a
/// device asks for, the edition it belongs to, the path it has in the
/// authenticated extraction, and the name it is reported by.
private struct MirrorObject {
  var artifact: TrainArtifact
  var edition: TrainEdition
  var slot: BootSlot
  var prefix: String
  var file: String
  var name: String
}

private func editionDirectory(_ base: Digest256) -> String {
  var text = "FROM-"
  for index in 0..<32 {
    let byte = base.byte(index)
    for nibble in [byte >> 4, byte & 15] {
      text.unicodeScalars.append(Unicode.Scalar(nibble < 10 ? 0x30 + nibble : 0x57 + nibble))
    }
  }
  return text
}

/// The complete object inventory of one slot of a validated publication:
/// the boot set pair every edition shares at the prefix root (UP-036), then
/// the whole-image edition's manifest, signature and image, then each delta
/// edition's in the publication's own order.
private func mirrorObjects(
  in extraction: URL, report: TrainPublicationReport, slot: BootSlot, objectPrefix: String
) -> [MirrorObject] {
  let letter = slot == .a ? "A" : "B"
  var objects: [MirrorObject] = [
    MirrorObject(
      artifact: .bootSet, edition: .wholeImage, slot: slot, prefix: objectPrefix,
      file: extraction.appendingPathComponent("BOOT-\(letter).TIR").path,
      name: "BOOT-\(letter).TIR"),
    MirrorObject(
      artifact: .bootSetSignature, edition: .wholeImage, slot: slot, prefix: objectPrefix,
      file: extraction.appendingPathComponent("BOOT-\(letter).SIG").path,
      name: "BOOT-\(letter).SIG"),
  ]
  func append(edition: TrainEdition, editionPrefix: String) {
    let members: [(TrainArtifact, String)] = [
      (.manifest, "TRAIN-\(letter).MAN"),
      (.signature, "TRAIN-\(letter).SIG"),
      (.delta, "IMAGE-\(letter).TDL"),
    ]
    for (artifact, file) in members {
      let path = editionPrefix.isEmpty ? file : "\(editionPrefix)/\(file)"
      objects.append(
        MirrorObject(
          artifact: artifact, edition: edition, slot: slot, prefix: objectPrefix,
          file: extraction.appendingPathComponent(path).path, name: path))
    }
  }
  append(edition: .wholeImage, editionPrefix: "")
  for base in report.deltaBases {
    append(edition: .delta(from: base), editionPrefix: editionDirectory(base))
  }
  return objects
}

/// Compare one object byte for byte: the mirror is read through the
/// device's own transport and the extraction supplies the authenticated
/// bytes, in one pass over both. A read past the authenticated end must
/// report the object's end, or the mirror carries additional bytes.
private func compareObject<Connection: TrainConnection>(
  _ object: MirrorObject, artifact: TrainArtifact, source: inout HttpTrainSource<Connection>,
  buffer: UnsafeMutableRawBufferPointer
) throws -> UInt64 {
  source.ask(for: object.edition)
  guard let handle = FileHandle(forReadingAtPath: object.file) else {
    throw TrainPublicationValidationError.unreadable(object.file)
  }
  defer { try? handle.close() }
  let size: UInt64
  do {
    size = try handle.seekToEnd()
    try handle.seek(toOffset: 0)
  } catch {
    throw TrainPublicationValidationError.unreadable(object.file)
  }

  var offset: UInt64 = 0
  while offset < size {
    let length = Int(min(UInt64(buffer.count), size - offset))
    guard
      let count = source.read(
        artifact, at: offset,
        into: UnsafeMutableRawBufferPointer(rebasing: buffer[0..<length]))
    else {
      throw TrainMirrorValidationError.transport(
        object.name, source.lastFailure ?? .connectionLost)
    }
    guard count != 0 else {
      throw TrainMirrorValidationError.objectTruncated(object.name)
    }
    guard let expected = try? handle.read(upToCount: count), expected.count == count else {
      throw TrainPublicationValidationError.unreadable(object.file)
    }
    var at = 0
    let mismatch = expected.withUnsafeBytes { bytes -> Bool in
      guard bytes.count == count else { return true }
      while at < count {
        if bytes[at] != buffer[at] { return true }
        at += 1
      }
      return false
    }
    if mismatch {
      throw TrainMirrorValidationError.objectMismatch(object.name, offset + UInt64(at))
    }
    offset += UInt64(count)
  }

  // The end probe: one byte at the authenticated end must not exist. This
  // also covers the empty object, where the loop above reads nothing.
  guard
    let end = source.read(
      artifact, at: size,
      into: UnsafeMutableRawBufferPointer(rebasing: buffer[0..<1]))
  else {
    throw TrainMirrorValidationError.transport(
      object.name, source.lastFailure ?? .connectionLost)
  }
  guard end == 0 else {
    throw TrainMirrorValidationError.objectOverlong(object.name)
  }
  return size
}

/// The memory an `HttpTrainSource` borrows for the length of a mirror
/// validation: the host and prefix texts and the scratch memory, allocated
/// once because the source holds them as raw pointers.
final class MirrorSourceMemory {
  let host: UnsafeMutableRawBufferPointer
  let prefix: UnsafeMutableRawBufferPointer
  let prefixCount: Int
  let scratch: UnsafeMutableRawBufferPointer

  init?(host: String, prefix: String) {
    let hostBytes = Array(host.utf8)
    let prefixBytes = Array(prefix.utf8)
    guard !hostBytes.isEmpty else { return nil }
    let hostAllocation = UnsafeMutableRawBufferPointer.allocate(
      byteCount: hostBytes.count, alignment: 1)
    hostBytes.withUnsafeBytes { bytes in
      hostAllocation.copyMemory(from: bytes)
    }
    let prefixAllocation = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(prefixBytes.count, 1), alignment: 1)
    if !prefixBytes.isEmpty {
      prefixBytes.withUnsafeBytes { bytes in
        prefixAllocation.copyMemory(from: bytes)
      }
    }
    self.host = hostAllocation
    self.prefixCount = prefixBytes.count
    self.prefix = prefixAllocation
    self.scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 16, alignment: 16)
  }

  deinit {
    host.deallocate()
    prefix.deallocate()
    scratch.deallocate()
  }
}

/// One bounded worker transferring independent publication objects from a
/// mirror. The worker owns its response scratch and copy buffer and keeps one
/// device-transport connection open across the same-slot, same-prefix objects
/// it claims from the dynamic canonical queue; disjoint workers therefore
/// overlap network and storage latency without sharing mutable transport
/// state. Contexts are confined to one worker by
/// `parallelSourceMapWithContext`.
final class TrainMirrorObjectWorker {
  let host: String
  let port: UInt16
  let buffer: UnsafeMutableRawBufferPointer
  private var memory: MirrorSourceMemory?
  private var source: HttpTrainSource<TrainMirrorConnection>?
  private var sourceSlot: BootSlot?
  private var sourcePrefix: String?

  init?(host: String, port: UInt16) {
    guard !host.utf8.isEmpty else { return nil }
    self.host = host
    self.port = port
    self.buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16)
  }

  deinit {
    if var activeSource = source { activeSource.underlying.close() }
    buffer.deallocate()
  }

  /// Run `body` with the worker's source for `slot` below `prefix`, reopening
  /// the transport only when the worker's claimed canonical object sequence
  /// crosses a slot or release prefix. The source value is taken out of the
  /// worker for the call so a throwing body cannot leave two owners of the same
  /// connection state.
  func withSource<T>(
    for slot: BootSlot, prefix: String, invalidArguments: @autoclosure () -> Error,
    _ body: (inout HttpTrainSource<TrainMirrorConnection>) throws -> T
  ) throws -> T {
    if sourceSlot != slot || sourcePrefix != prefix {
      if var old = source { old.underlying.close() }
      source = nil
      memory = nil
      sourceSlot = nil
      sourcePrefix = nil
      guard let createdMemory = MirrorSourceMemory(host: host, prefix: prefix),
        let created = HttpTrainSource(
          connection: TrainMirrorConnection(host: host, port: port),
          host: UnsafeRawBufferPointer(createdMemory.host),
          prefix: UnsafeRawBufferPointer(
            start: createdMemory.prefix.baseAddress, count: createdMemory.prefixCount),
          slot: slot, scratch: createdMemory.scratch)
      else { throw invalidArguments() }
      memory = createdMemory
      source = created
      sourceSlot = slot
      sourcePrefix = prefix
    }
    guard var active = source else { throw invalidArguments() }
    source = nil
    do {
      let value = try body(&active)
      source = active
      return value
    } catch {
      source = active
      throw error
    }
  }
}

/// One authenticated extraction taking part in served-object validation.
/// `prefix` is the release's object prefix on the mirror and `treeDigest` the
/// digest extraction already established for its exact object tree.
struct ExtractedMirrorValidationInput {
  var extraction: URL
  var report: TrainPublicationReport
  var prefix: String
  var treeDigest: Digest256
}

/// Validate the object payloads of authenticated extractions in their canonical
/// input order. The flattened object sequence is the exact sequence a serial
/// per-extraction pass uses, while one bounded worker pool claims it
/// dynamically and overlaps independent objects across extraction boundaries
/// as well as inside one extraction. This keeps complete-site validation
/// bounded to the host's processor count instead of serializing each
/// release's tail behind the next release. A stored failure closes the queue
/// to later unstarted objects while those already in flight finish.
func validateExtractedMirrors(
  _ inputs: [ExtractedMirrorValidationInput], host: String, port: UInt16
) throws -> [TrainMirrorReport] {
  guard !inputs.isEmpty else { return [] }
  var objects: [MirrorObject] = []
  var counts: [Int] = []
  for input in inputs {
    var count = 0
    for slot in [BootSlot.a, BootSlot.b] {
      let slotObjects = mirrorObjects(
        in: input.extraction, report: input.report, slot: slot, objectPrefix: input.prefix)
      count += slotObjects.count
      objects.append(contentsOf: slotObjects)
    }
    counts.append(count)
  }
  let sizes = try parallelSourceMapWithContext(
    count: objects.count,
    makeContext: {
      guard let worker = TrainMirrorObjectWorker(host: host, port: port)
      else {
        throw TrainMirrorValidationError.invalidArguments("empty host")
      }
      return worker
    }
  ) { worker, index in
    let object = objects[index]
    return try worker.withSource(
      for: object.slot, prefix: object.prefix,
      invalidArguments: TrainMirrorValidationError.invalidArguments(
        "host or prefix cannot appear in a request")
    ) { source in
      try compareObject(
        object, artifact: object.artifact, source: &source, buffer: worker.buffer)
    }
  }
  var reports: [TrainMirrorReport] = []
  reports.reserveCapacity(inputs.count)
  var first = 0
  for (input, count) in zip(inputs, counts) {
    let objectSizes = sizes[first..<(first + count)]
    reports.append(
      TrainMirrorReport(
        train: input.report, objects: count, bytes: objectSizes.reduce(UInt64(0), +),
        treeDigest: input.treeDigest))
    first += count
  }
  return reports
}

/// Validate a mirror against the authenticated extraction of one validated
/// package: every object of both slots and every edition, each fetched
/// through the device's transport and compared byte for byte. Independent
/// objects transfer in parallel bounded to the host's processor count; their
/// canonical comparison order, byte totals and first failure are unchanged.
/// The shared dynamic queue stops claiming later objects after a failure.
func validateExtractedMirror(
  extraction: URL, report: TrainPublicationReport,
  host: String, port: UInt16, prefix: String, treeDigest: Digest256 = .zero
) throws -> TrainMirrorReport {
  try validateExtractedMirrors(
    [
      ExtractedMirrorValidationInput(
        extraction: extraction, report: report, prefix: prefix, treeDigest: treeDigest)
    ], host: host, port: port)[0]
}

/// Validate a mirror against one validated train package with an already
/// composed authority. Internal: tests drive fixture authorities through it.
func validateTrainMirror(
  package: String, host: String, port: UInt16, prefix: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0
) throws -> TrainMirrorReport {
  try withValidatedExtractedArchive(
    path: package,
    validate: { extraction in
      try validateTrainPublication(
        directory: extraction, authority: authority, securityFloor: securityFloor)
    }
  ) { extraction, report, contents in
    try validateExtractedMirror(
      extraction: extraction, report: report, host: host, port: port, prefix: prefix,
      treeDigest: contents.extractedTreeDigest)
  }
}

/// Validate that the mirror at `host`:`port` serving the publication under
/// `prefix` delivers exactly the bytes one authenticated train package
/// carries, fetched exactly as a device fetches them. The package
/// authenticates end to end under installation trust first; a mirror check
/// can never validate bytes the artifact did not authenticate. The fetch
/// covers every object of the whole-image edition and every delta edition,
/// each byte compared against the authenticated extraction. Independent object
/// transfers run in parallel bounded to the host's processor count, with the
/// canonical object sequence claimed dynamically and per-worker connection
/// reuse across claimed same-slot, same-prefix objects; canonical comparison
/// order, byte totals and first failure identity are unchanged. A stored
/// object failure closes the shared claim gate to later unstarted objects
/// because they cannot supersede that failure; transfers already in flight
/// finish before the error is reported.
///
/// `prefix` is the mirror path the train's objects are under, starting and
/// ending with `/`, exactly as a device is configured with it.
public func validateTrainMirror(
  package: String, host: String, port: UInt16, prefix: String,
  options: TrainPublicationValidationOptions
) throws -> TrainMirrorReport {
  try validatedOptions(options)
  return try withValidatedTrainPackageArtifact(
    path: package, options: options
  ) { extraction, report, contents in
    try validateExtractedMirror(
      extraction: extraction, report: report, host: host, port: port, prefix: prefix,
      treeDigest: contents.extractedTreeDigest)
  }
}

import Foundation
import TarbootSet
import TarwinBoot
import TarwinUpdate
import TarwinUpdateAuthority
import XCTest

@testable import TarwinPackaging

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

// Served-mirror validation tests. A loopback HTTP/1.1 server plays the
// mirror: it answers range requests from scripted object bytes, exactly or
// with one deliberate violation, and validation is run against it through
// the real socket transport and the device's own `HttpTrainSource` fetch
// logic.

enum MirrorFixtureFailure: Error {
  case invalid
}

final class MirrorFixtureAuthority: TrainPackageAuthority {
  var targetRoot: Digest256
  var kernelDigest: Digest256
  var securityVersion: UInt64

  init(targetRoot: Digest256, kernelDigest: Digest256, securityVersion: UInt64) {
    self.targetRoot = targetRoot
    self.kernelDigest = kernelDigest
    self.securityVersion = securityVersion
  }

  func authenticateBootSet(
    archive: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> BootSetClaims? {
    let text = String(decoding: archive, as: UTF8.self)
    return BootSetClaims(
      securityVersion: securityVersion, systemRoot: targetRoot,
      slot: text.contains("\"slot\":\"B\"") ? .b : .a,
      kernel: kernelDigest, kernelOptions: 0, debugImage: false)
  }

  func manifestAuthentic(
    manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool {
    signature.count != 0 && signature[0] != 0
  }

  func kernelImageSigned(
    kernel: UnsafeRawBufferPointer, archive: UnsafeRawBufferPointer,
    signature: UnsafeRawBufferPointer
  ) -> Bool {
    kernel.count != 0 && kernel[0] != 0
  }
}

func mirrorSha256(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

func mirrorDigestBytes(_ digest: Digest256) -> [UInt8] {
  (0..<32).map { digest.byte($0) }
}

func mirrorDigestHex(_ digest: Digest256) -> String {
  var text = ""
  for index in 0..<32 {
    let byte = digest.byte(index)
    for nibble in [byte >> 4, byte & 15] {
      text.unicodeScalars.append(Unicode.Scalar(nibble < 10 ? 0x30 + nibble : 0x57 + nibble))
    }
  }
  return text
}

func mirrorWrite(_ root: URL, _ path: String, _ bytes: [UInt8]) throws {
  let url = root.appendingPathComponent(path)
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(bytes).write(to: url, options: .atomic)
}

func mirrorMakeDelta(
  baseRoot: Digest256, baseTail: UInt64, targetRoot: Digest256, targetHead: UInt64,
  targetTail: UInt64, sectors: [UInt64: [UInt8]]
) throws -> [UInt8] {
  let extent = SystemDeltaExtent(
    baseRoot: baseRoot, baseTail: baseTail, targetRoot: targetRoot,
    targetHead: targetHead, targetTail: targetTail)
  var header = [UInt8](repeating: 0, count: systemDeltaHeaderBytes)
  let wrote = header.withUnsafeMutableBytes { extent.writeHeader(into: $0) }
  guard wrote else { throw MirrorFixtureFailure.invalid }
  var output = header
  var sector = baseTail
  while sector < targetTail {
    guard let bytes = sectors[sector], bytes.count == systemSectorBytes else {
      throw MirrorFixtureFailure.invalid
    }
    output += bytes
    sector += 1
  }
  return output
}

func mirrorMakeBootSet(slot: String, targetRoot: Digest256) throws -> [UInt8] {
  let configuration = Array(
    "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":7,\"slot\":\"\(slot)\"}".utf8)
  return try packBootSetArchive([
    BootSetMember(path: "kernel", bytes: [1, 2, 3, 4]),
    BootSetMember(path: "boot.json", bytes: configuration),
    BootSetMember(path: "tessera.init", bytes: [2]),
    BootSetMember(path: "devicekit.manager", bytes: [3]),
    BootSetMember(path: "LibTessera", bytes: [4]),
    BootSetMember(path: "system.trfs.root", bytes: mirrorDigestBytes(targetRoot)),
    BootSetMember(path: "drivers/nvme", bytes: [5]),
  ])
}

func mirrorMakeManifest(
  train: TarwinTrainVersion, slot: BootSlot, bootSet: [UInt8], bootSignature: [UInt8],
  kernelDigest: Digest256, systemCallTable: Digest256, baseRoot: Digest256,
  targetRoot: Digest256, deltaSize: UInt64, deltaDigest: Digest256
) throws -> [UInt8] {
  let window = TrainWindow(first: train)
  let manifest = TrainManifest(
    window: window, slot: slot, kernelChanged: true, firmwareChanged: false,
    tarbootChanged: false, securityVersion: 7, bootSetSize: UInt64(bootSet.count),
    bootSetDigest: mirrorSha256(bootSet), bootSetSignatureSize: UInt64(bootSignature.count),
    bootSetSignatureDigest: mirrorSha256(bootSignature), kernelDigest: kernelDigest,
    systemCallTable: systemCallTable, baseRoot: baseRoot, targetRoot: targetRoot,
    deltaSize: deltaSize, deltaDigest: deltaDigest)
  guard let manifest else { throw MirrorFixtureFailure.invalid }
  var record = [UInt8](repeating: 0, count: trainManifestBytes)
  let wrote = record.withUnsafeMutableBytes { manifest.encode(into: $0) }
  guard wrote else { throw MirrorFixtureFailure.invalid }
  return record
}

struct MirrorPackageFixture {
  var publication: URL
  var archive: String
  var authority: MirrorFixtureAuthority
  /// Every object of the publication keyed by its mirror name, as a mirror
  /// serves it under the prefix.
  var objects: [String: [UInt8]]
  var objectBytes: UInt64
}

func prepareMirrorPackage(
  wholeImageSectors: UInt64 = 2, deltaEditions: Int = 1
) throws -> MirrorPackageFixture {
  guard wholeImageSectors >= 2, deltaEditions >= 1, deltaEditions <= 52
  else { throw MirrorFixtureFailure.invalid }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

  let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
  let zeroSector = [UInt8](repeating: 0, count: systemSectorBytes)
  var head = [UInt8](repeating: 0, count: systemSectorBytes)
  for index in 0..<systemSectorBytes { head[index] = UInt8(truncatingIfNeeded: index * 31 + 7) }
  let targetRoot = mirrorSha256(head)
  let baseTail: UInt64 = 2
  let targetTail = baseTail + wholeImageSectors
  let targetHead = targetTail - 1
  var wholeSectors: [UInt64: [UInt8]] = [:]
  var sector = baseTail
  while sector < targetHead {
    wholeSectors[sector] = zeroSector
    sector += 1
  }
  wholeSectors[targetHead] = head
  let wholeDelta = try mirrorMakeDelta(
    baseRoot: .zero, baseTail: baseTail, targetRoot: targetRoot,
    targetHead: targetHead, targetTail: targetTail, sectors: wholeSectors)
  let bootA = try mirrorMakeBootSet(slot: "A", targetRoot: targetRoot)
  let bootB = try mirrorMakeBootSet(slot: "B", targetRoot: targetRoot)
  let bootSignature = [UInt8]([11, 12, 13, 14])
  let manifestSignature = [UInt8]([21, 22, 23, 24])
  let kernelDigest = try XCTUnwrap(bootA.withUnsafeBytes { kernelImageDigest(ofBootSet: $0) })
  let systemCallTable = mirrorSha256([9])

  var objects: [String: [UInt8]] = [:]
  func publish(_ path: String, _ bytes: [UInt8]) throws {
    try mirrorWrite(root, path, bytes)
    objects[path] = bytes
  }

  try publish("BOOT-A.TIR", bootA)
  try publish("BOOT-B.TIR", bootB)
  try publish("BOOT-A.SIG", bootSignature)
  try publish("BOOT-B.SIG", bootSignature)
  try publish("IMAGE-A.TDL", wholeDelta)
  try publish("IMAGE-B.TDL", wholeDelta)
  for slot in [BootSlot.a, BootSlot.b] {
    let letter = slot == .a ? "A" : "B"
    let bootSet = slot == .a ? bootA : bootB
    let manifest = try mirrorMakeManifest(
      train: train, slot: slot, bootSet: bootSet, bootSignature: bootSignature,
      kernelDigest: kernelDigest, systemCallTable: systemCallTable, baseRoot: .zero,
      targetRoot: targetRoot, deltaSize: UInt64(wholeDelta.count),
      deltaDigest: mirrorSha256(wholeDelta))
    try publish("TRAIN-\(letter).MAN", manifest)
    try publish("TRAIN-\(letter).SIG", manifestSignature)
  }

  for deltaIndex in 0..<deltaEditions {
    let baseRoot = mirrorSha256([UInt8]("earlier base \(deltaIndex)".utf8))
    let delta = try mirrorMakeDelta(
      baseRoot: baseRoot, baseTail: targetHead, targetRoot: targetRoot,
      targetHead: targetHead, targetTail: targetTail, sectors: [targetHead: head])
    let edition = "FROM-" + mirrorDigestHex(baseRoot)
    try publish(edition + "/IMAGE-A.TDL", delta)
    try publish(edition + "/IMAGE-B.TDL", delta)
    for slot in [BootSlot.a, BootSlot.b] {
      let letter = slot == .a ? "A" : "B"
      let bootSet = slot == .a ? bootA : bootB
      let manifest = try mirrorMakeManifest(
        train: train, slot: slot, bootSet: bootSet, bootSignature: bootSignature,
        kernelDigest: kernelDigest, systemCallTable: systemCallTable, baseRoot: baseRoot,
        targetRoot: targetRoot, deltaSize: UInt64(delta.count), deltaDigest: mirrorSha256(delta))
      try publish(edition + "/TRAIN-\(letter).MAN", manifest)
      try publish(edition + "/TRAIN-\(letter).SIG", manifestSignature)
    }
  }

  let archive = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).path
  try packTrainPublication(directory: root.path, output: archive)
  var bytes: UInt64 = 0
  for (_, object) in objects { bytes += UInt64(object.count) }
  return MirrorPackageFixture(
    publication: root, archive: archive,
    authority: MirrorFixtureAuthority(
      targetRoot: targetRoot, kernelDigest: kernelDigest, securityVersion: 7),
    objects: objects, objectBytes: bytes)
}

func removeMirrorFixture(_ fixture: MirrorPackageFixture) {
  try? FileManager.default.removeItem(at: fixture.publication)
  try? FileManager.default.removeItem(atPath: fixture.archive)
}

func copyMirrorFixtureTree(_ fixture: MirrorPackageFixture) throws -> URL {
  let mirror = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.copyItem(at: fixture.publication, to: mirror)
  return mirror
}

func mirrorTreeFiles(_ root: URL) throws -> [String: [UInt8]] {
  var result: [String: [UInt8]] = [:]
  guard let enumerator = FileManager.default.enumerator(atPath: root.path)
  else { throw MirrorFixtureFailure.invalid }
  while let relative = enumerator.nextObject() as? String {
    let url = root.appendingPathComponent(relative)
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
      values.isRegularFile == true,
      let bytes = FileManager.default.contents(atPath: url.path)
    else { continue }
    result[relative.replacingOccurrences(of: "\\", with: "/")] = [UInt8](bytes)
  }
  return result
}

// MARK: - Loopback mirror server

enum MirrorBehavior {
  /// The object's exact bytes.
  case exact
  /// One byte in the middle differs.
  case tamper
  /// Additional bytes past the object's end.
  case extend
  /// The object ends early.
  case truncate
  /// A chunked transfer coding, which the transport contract rejects.
  case chunked
  /// No such object.
  case missing
  /// A whole-document response with two conflicting content-length fields.
  case conflictingDocumentLengths
  /// A whole-document response whose length field uses a non-decimal sign.
  case signedDocumentLength
  /// The object's exact bytes after a short server-side delay, used to make
  /// independent object transfers observably overlap when they are parallel.
  case delayed
}

/// A small HTTP/1.1 mirror on a loopback port, answering range requests
/// from scripted objects. It implements correct range semantics for the
/// exact behavior so a pass proves validation against a conforming mirror,
/// not against a lenient one.
final class MirrorServer: @unchecked Sendable {
  let prefix: String
  private var objects: [String: (bytes: [UInt8], behavior: MirrorBehavior)] = [:]
  private var listener: Int32 = -1
  private var running = false
  private var lock = NSLock()
  private var connections: [Int32] = []
  private var acceptedConnections = 0
  private var activeRequests = 0
  private var peakActiveRequests = 0
  private var activeTargets: [String: Int] = [:]
  private var requestedTargets: [String: Int] = [:]
  private var overlappingTargetPairs = Set<String>()
  private(set) var port: UInt16 = 0

  init(prefix: String) {
    self.prefix = prefix
  }

  /// The greatest number of requests the server was answering at once. The
  /// fixture uses this as evidence that independent object transfers overlap;
  /// it is never part of the served contract itself.
  func maximumActiveRequests() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return peakActiveRequests
  }

  private func requestStarted(_ target: String) {
    lock.lock()
    for active in activeTargets.keys {
      let pair = active < target
        ? active + "\0" + target
        : target + "\0" + active
      overlappingTargetPairs.insert(pair)
    }
    activeTargets[target, default: 0] += 1
    requestedTargets[target, default: 0] += 1
    activeRequests += 1
    peakActiveRequests = max(peakActiveRequests, activeRequests)
    lock.unlock()
  }

  private func requestFinished(_ target: String) {
    lock.lock()
    if let count = activeTargets[target], count > 1 {
      activeTargets[target] = count - 1
    } else {
      activeTargets.removeValue(forKey: target)
    }
    activeRequests -= 1
    lock.unlock()
  }

  /// How many transport connections the mirror has accepted. Keep-alive
  /// object transfer must be bounded by worker and slot/prefix-transition
  /// count, not by however many objects those workers transfer.
  func acceptedConnectionCount() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return acceptedConnections
  }

  /// How many requests whose targets contained `fragment` the server has
  /// accepted. Discovery-before-payload tests use this as evidence that a
  /// selection refusal costs no image transfer at all.
  func requestCount(containing fragment: String) -> Int {
    lock.lock()
    defer { lock.unlock() }
    return requestedTargets.reduce(0) { count, target in
      target.key.contains(fragment) ? count + target.value : count
    }
  }

  /// Whether two overlapping requests named targets containing these two
  /// fragments. Complete-site tests use the pair as evidence that object
  /// transfer crosses release boundaries rather than serializing releases.
  func sawOverlap(containing first: String, and second: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return overlappingTargetPairs.contains { pair in
      let targets = pair.components(separatedBy: "\0")
      guard targets.count == 2 else { return false }
      return (targets[0].contains(first) && targets[1].contains(second))
        || (targets[0].contains(second) && targets[1].contains(first))
    }
  }

  func publish(_ name: String, bytes: [UInt8], behavior: MirrorBehavior = .exact) {
    objects[prefix + name] = (bytes, behavior)
  }

  func start() throws {
    #if canImport(Glibc) || canImport(Musl)
      listener = socket(AF_INET, SOCK_STREAM.rawValue, 0)
    #else
      listener = socket(AF_INET, SOCK_STREAM, 0)
    #endif
    guard listener >= 0 else { throw MirrorFixtureFailure.invalid }
    var yes: Int32 = 1
    setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    #if canImport(Darwin)
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    #endif
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr = in_addr(s_addr: INADDR_ANY)
    let bound = withUnsafePointer(to: &address) { one in
      one.withMemoryRebound(to: sockaddr.self, capacity: 1) { cast in
        bind(listener, cast, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0, listen(listener, 8) == 0 else { throw MirrorFixtureFailure.invalid }
    var actual = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let named = withUnsafeMutablePointer(to: &actual) { one in
      one.withMemoryRebound(to: sockaddr.self, capacity: 1) { cast in
        getsockname(listener, cast, &length)
      }
    }
    guard named == 0 else { throw MirrorFixtureFailure.invalid }
    port = UInt16(bigEndian: actual.sin_port)
    running = true
    Thread.detachNewThread { [weak self] in self?.acceptLoop() }
  }

  func stop() {
    lock.lock()
    running = false
    let open = connections
    connections = []
    lock.unlock()
    if listener >= 0 {
      shutdown(listener, SHUT_RDWR)
      close(listener)
      listener = -1
    }
    for connection in open {
      shutdown(connection, SHUT_RDWR)
      close(connection)
    }
  }

  private func acceptLoop() {
    while true {
      lock.lock()
      let active = running
      lock.unlock()
      guard active else { return }
      let connection = accept(listener, nil, nil)
      guard connection >= 0 else {
        lock.lock()
        let stillRunning = running
        lock.unlock()
        if !stillRunning { return }
        continue
      }
      lock.lock()
      connections.append(connection)
      acceptedConnections += 1
      lock.unlock()
      Thread.detachNewThread { [weak self] in self?.serve(connection) }
    }
  }

  private func forget(_ connection: Int32) {
    lock.lock()
    connections.removeAll { $0 == connection }
    lock.unlock()
  }

  private func serve(_ connection: Int32) {
    defer {
      forget(connection)
      close(connection)
    }
    var pending: [UInt8] = []
    while true {
      // Read one request head.
      var headEnd: Int? = nil
      while headEnd == nil {
        var chunk = [UInt8](repeating: 0, count: 4096)
        let count = chunk.withUnsafeMutableBytes { buffer in
          recv(connection, buffer.baseAddress, buffer.count, 0)
        }
        guard count > 0 else { return }
        pending += chunk[0..<count]
        for index in 0..<max(pending.count - 3, 0) {
          if pending[index] == 0x0d, pending[index + 1] == 0x0a,
            pending[index + 2] == 0x0d, pending[index + 3] == 0x0a
          {
            headEnd = index + 4
            break
          }
        }
      }
      guard let end = headEnd else { return }
      let head = String(decoding: pending[0..<end], as: UTF8.self)
      pending = []
      var target = ""
      for line in head.split(separator: "\r\n") where line.hasPrefix("GET ") {
        let parts = line.split(separator: " ")
        if parts.count >= 2 { target = String(parts[1]) }
      }
      requestStarted(target)
      guard let response = answer(head) else {
        requestFinished(target)
        return
      }
      requestFinished(target)
      var remaining = response
      while !remaining.isEmpty {
        let sent = remaining.withUnsafeBytes { buffer in
          send(connection, buffer.baseAddress, buffer.count, 0)
        }
        guard sent > 0 else { return }
        remaining = Array(remaining[sent...])
      }
    }
  }

  private func answer(_ head: String) -> [UInt8]? {
    var target = ""
    var rangeStart: UInt64 = 0
    var rangeEnd: UInt64 = 0
    var haveRange = false
    for line in head.split(separator: "\r\n") {
      if line.hasPrefix("GET ") {
        let parts = line.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        target = String(parts[1])
      } else if line.hasPrefix("Range: bytes=") {
        let spec = line.dropFirst("Range: bytes=".count).split(separator: "-")
        guard spec.count == 2, let first = UInt64(spec[0]), let last = UInt64(spec[1])
        else { return nil }
        rangeStart = first
        rangeEnd = last
        haveRange = true
      }
    }
    guard !target.isEmpty else { return nil }
    guard let entry = objects[target], entry.behavior != .missing else {
      return Array("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8)
    }
    if entry.behavior == .delayed {
      Thread.sleep(forTimeInterval: 0.05)
    }
    var bytes = entry.bytes
    if entry.behavior == .conflictingDocumentLengths, !haveRange {
      var text = "HTTP/1.1 200 OK\r\n"
      text += "Content-Length: \(bytes.count)\r\n"
      text += "Content-Length: \(bytes.count + 1)\r\n\r\n"
      return Array(text.utf8) + bytes
    }
    if entry.behavior == .signedDocumentLength, !haveRange {
      var text = "HTTP/1.1 200 OK\r\n"
      text += "Content-Length: +\(bytes.count)\r\n\r\n"
      return Array(text.utf8) + bytes
    }
    switch entry.behavior {
    case .exact, .missing, .conflictingDocumentLengths, .signedDocumentLength, .delayed: break
    case .tamper:
      if bytes.count > 1 { bytes[bytes.count / 2] ^= 0x5a }
    case .extend:
      bytes += [UInt8](repeating: 0xe1, count: 16)
    case .truncate:
      bytes = Array(bytes[0..<max(bytes.count / 2, 1)])
    case .chunked:
      // One chunk holding the requested range under a transfer coding;
      // the transport contract rejects coded responses whatever they carry.
      let chunk = bytes
      var text = "HTTP/1.1 206 Partial Content\r\n"
      text += "Content-Range: bytes \(rangeStart)-\(rangeEnd)/\(bytes.count)\r\n"
      text += "Transfer-Encoding: chunked\r\n\r\n"
      var response = Array(text.utf8)
      let size = min(Int(rangeEnd - rangeStart + 1), chunk.count)
      response += Array(String(size, radix: 16).utf8)
      response += [0x0d, 0x0a]
      response += chunk[0..<size]
      response += [0x0d, 0x0a, 0x30, 0x0d, 0x0a, 0x0d, 0x0a]
      return response
    }
    if !haveRange {
      // A whole-document GET: discovery documents are served this way.
      let text = "HTTP/1.1 200 OK\r\nContent-Length: \(bytes.count)\r\n\r\n"
      return Array(text.utf8) + bytes
    }
    if rangeStart >= UInt64(bytes.count) {
      return Array("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Length: 0\r\n\r\n".utf8)
    }
    let last = min(rangeEnd, UInt64(bytes.count) - 1)
    let body = bytes[Int(rangeStart)...Int(last)]
    var text = "HTTP/1.1 206 Partial Content\r\n"
    text += "Content-Range: bytes \(rangeStart)-\(last)/\(bytes.count)\r\n"
    text += "Content-Length: \(body.count)\r\n\r\n"
    return Array(text.utf8) + body
  }
}

// MARK: - Tests

final class MirrorValidationTests: XCTestCase {
  private let prefix = "/t/"

  private func serve(
    _ fixture: MirrorPackageFixture, mutate: (MirrorServer) -> Void = { _ in }
  ) throws -> MirrorServer {
    let server = MirrorServer(prefix: prefix)
    for (name, bytes) in fixture.objects {
      server.publish(name, bytes: bytes)
    }
    mutate(server)
    try server.start()
    return server
  }

  private func validate(
    _ fixture: MirrorPackageFixture, server: MirrorServer
  ) throws -> TrainMirrorReport {
    try validateTrainMirror(
      package: fixture.archive, host: "127.0.0.1", port: server.port, prefix: prefix,
      authority: fixture.authority)
  }

  private func writeMirrorObject(_ root: URL, _ path: String) throws {
    var url = root
    for component in path.split(separator: "/") { url.appendPathComponent(String(component)) }
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([41, 42]).write(to: url)
  }

  func testMirrorInventoryUsesCanonicalSlashSeparators() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let object = "FROM-" + String(repeating: "0", count: 64) + "/IMAGE-A.TDL"
    try writeMirrorObject(root, object)

    let inventory = try mirrorTreeInventory(root)

    XCTAssertTrue(inventory.files.contains(object))
  }

  #if !os(Windows)
    func testLiteralBackslashIsNotANamespaceSeparator() throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
      defer { try? FileManager.default.removeItem(at: root) }
      let name = "foreign\\object"
      try Data([43]).write(to: root.appendingPathComponent(name))

      let inventory = try mirrorTreeInventory(root)

      XCTAssertEqual(inventory.files, [name])
    }
  #endif

  func testExactMirrorValidatesEveryObjectAndByte() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let server = try serve(fixture)
    defer { server.stop() }

    let report = try validate(fixture, server: server)
    // Per slot: two boot-set objects plus manifest, signature and image for
    // the whole-image edition and the one delta edition.
    XCTAssertEqual(report.objects, 16)
    XCTAssertEqual(report.bytes, fixture.objectBytes)
    XCTAssertNotEqual(report.treeDigest, .zero)
  }

  func testIndependentMirrorObjectsValidateInParallel() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.activeProcessorCount > 1,
      "parallel object transfer needs more than one host processor")
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let server = try serve(fixture) { server in
      for object in ["IMAGE-A.TDL", "IMAGE-B.TDL"] {
        if let bytes = fixture.objects[object] {
          server.publish(object, bytes: bytes, behavior: .delayed)
        }
      }
    }
    defer { server.stop() }

    let report = try validate(fixture, server: server)

    XCTAssertEqual(report.objects, 16)
    XCTAssertEqual(report.bytes, fixture.objectBytes)
    XCTAssertGreaterThan(server.maximumActiveRequests(), 1)
  }

  func testConcurrentMirrorFailuresReportTheCanonicalFirstObject() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.activeProcessorCount > 1,
      "parallel failure ordering needs more than one host processor")
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let server = try serve(fixture) { server in
      for object in ["BOOT-A.TIR", "IMAGE-A.TDL"] {
        if let bytes = fixture.objects[object] {
          server.publish(object, bytes: bytes, behavior: .tamper)
        }
      }
    }
    defer { server.stop() }

    XCTAssertThrowsError(try validate(fixture, server: server)) { error in
      guard case TrainMirrorValidationError.objectMismatch(let object, _) = error else {
        XCTFail("expected objectMismatch, got \(error)")
        return
      }
      XCTAssertEqual(object, "BOOT-A.TIR")
    }
  }

  func testMaximumEditionMirrorValidationScale() throws {
    let fixture = try prepareMirrorPackage(deltaEditions: 52)
    defer { removeMirrorFixture(fixture) }
    let server = try serve(fixture)
    defer { server.stop() }

    let started = ContinuousClock.now
    let report = try validate(fixture, server: server)
    let elapsed = ContinuousClock.now - started

    XCTAssertEqual(report.objects, 322)
    XCTAssertEqual(report.bytes, fixture.objectBytes)
    let processorBound = 2 * ProcessInfo.processInfo.activeProcessorCount
    XCTAssertLessThanOrEqual(
      server.acceptedConnectionCount(), min(report.objects, processorBound))
    if report.objects > processorBound {
      XCTAssertLessThan(server.acceptedConnectionCount(), report.objects)
    }
    print("maximum-edition mirror validation: \(report.objects) objects, \(report.bytes) bytes in \(elapsed)")
  }

  func testTamperedObjectFailsAtTheDifferingByte() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let server = try serve(fixture) { server in
      if let bytes = fixture.objects["IMAGE-A.TDL"] {
        server.publish("IMAGE-A.TDL", bytes: bytes, behavior: .tamper)
      }
    }
    defer { server.stop() }

    XCTAssertThrowsError(try validate(fixture, server: server)) { error in
      guard case TrainMirrorValidationError.objectMismatch(let object, _) = error else {
        XCTFail("expected objectMismatch, got \(error)")
        return
      }
      XCTAssertEqual(object, "IMAGE-A.TDL")
    }
  }

  func testTruncatedObjectFails() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let server = try serve(fixture) { server in
      if let bytes = fixture.objects["BOOT-A.TIR"] {
        server.publish("BOOT-A.TIR", bytes: bytes, behavior: .truncate)
      }
    }
    defer { server.stop() }

    XCTAssertThrowsError(try validate(fixture, server: server)) { error in
      guard case TrainMirrorValidationError.objectTruncated(let object) = error else {
        XCTFail("expected objectTruncated, got \(error)")
        return
      }
      XCTAssertEqual(object, "BOOT-A.TIR")
    }
  }

  func testExtendedObjectFails() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let server = try serve(fixture) { server in
      if let bytes = fixture.objects["TRAIN-B.MAN"] {
        server.publish("TRAIN-B.MAN", bytes: bytes, behavior: .extend)
      }
    }
    defer { server.stop() }

    XCTAssertThrowsError(try validate(fixture, server: server)) { error in
      guard case TrainMirrorValidationError.objectOverlong(let object) = error else {
        XCTFail("expected objectOverlong, got \(error)")
        return
      }
      XCTAssertEqual(object, "TRAIN-B.MAN")
    }
  }

  func testMissingObjectFails() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let server = try serve(fixture) { server in
      if let bytes = fixture.objects["TRAIN-A.MAN"] {
        server.publish("TRAIN-A.MAN", bytes: bytes, behavior: .missing)
      }
    }
    defer { server.stop() }

    XCTAssertThrowsError(try validate(fixture, server: server)) { error in
      guard case TrainMirrorValidationError.objectTruncated = error else {
        XCTFail("expected objectTruncated, got \(error)")
        return
      }
    }
  }

  func testCodedResponseFails() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let server = try serve(fixture) { server in
      if let bytes = fixture.objects["BOOT-A.TIR"] {
        server.publish("BOOT-A.TIR", bytes: bytes, behavior: .chunked)
      }
    }
    defer { server.stop() }

    XCTAssertThrowsError(try validate(fixture, server: server)) { error in
      guard case TrainMirrorValidationError.transport = error else {
        XCTFail("expected transport failure, got \(error)")
        return
      }
    }
  }

  func testDeltaEditionObjectsAreFetchedUnderTheirEditionDirectory() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    // Drop every delta edition object from the mirror: validation must ask
    // for them at all, under the edition directory.
    let server = try serve(fixture) { server in
      for (name, bytes) in fixture.objects where name.hasPrefix("FROM-") {
        server.publish(name, bytes: bytes, behavior: .missing)
      }
    }
    defer { server.stop() }

    XCTAssertThrowsError(try validate(fixture, server: server)) { error in
      guard case TrainMirrorValidationError.objectTruncated(let object) = error else {
        XCTFail("expected objectTruncated, got \(error)")
        return
      }
      XCTAssertTrue(object.hasPrefix("FROM-"))
    }
  }

  func testMirrorStageProducesExactAuthenticatedTreeAndLayoutValidates() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true).path
    defer { try? FileManager.default.removeItem(atPath: output) }

    let staged = try stageTrainMirrorLayout(
      package: fixture.archive, output: output, authority: fixture.authority)
    XCTAssertEqual(staged.objects, 16)
    XCTAssertEqual(staged.bytes, fixture.objectBytes)
    XCTAssertNotEqual(staged.treeDigest, .zero)
    XCTAssertEqual(try mirrorTreeFiles(URL(fileURLWithPath: output)), fixture.objects)
    let archiveURL = URL(fileURLWithPath: fixture.archive)
    let artifact = try XCTUnwrap(exactPackagingFileBytesAndDigest(archiveURL, archiveURL))
    XCTAssertEqual(
      staged.train.package,
      TrainValidationSubjectEvidence(bytes: artifact.bytes, digest: artifact.digest))

    let checked = try validateTrainMirrorLayout(
      package: fixture.archive, mirror: output, authority: fixture.authority)
    XCTAssertEqual(checked, staged)
  }

  func testMirrorLayoutRejectsChangedObjectByte() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let mirror = try copyMirrorFixtureTree(fixture)
    defer { try? FileManager.default.removeItem(at: mirror) }
    let object = mirror.appendingPathComponent("IMAGE-A.TDL")
    guard var bytes = FileManager.default.contents(atPath: object.path).map({ [UInt8]($0) }),
      bytes.count > 20
    else { throw MirrorFixtureFailure.invalid }
    bytes[17] ^= 0x5a
    try Data(bytes).write(to: object)

    XCTAssertThrowsError(
      try validateTrainMirrorLayout(
        package: fixture.archive, mirror: mirror.path, authority: fixture.authority)
    ) { error in
      guard case TrainMirrorLayoutError.objectMismatch(let path, let offset) = error else {
        XCTFail("expected objectMismatch, got \(error)")
        return
      }
      XCTAssertEqual(path, "IMAGE-A.TDL")
      XCTAssertEqual(offset, 17)
    }
  }

  func testMirrorLayoutRejectsTruncatedObject() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let mirror = try copyMirrorFixtureTree(fixture)
    defer { try? FileManager.default.removeItem(at: mirror) }
    let object = mirror.appendingPathComponent("BOOT-A.TIR")
    guard var bytes = FileManager.default.contents(atPath: object.path).map({ [UInt8]($0) }),
      bytes.count > 4
    else { throw MirrorFixtureFailure.invalid }
    bytes.removeLast(4)
    try Data(bytes).write(to: object)

    XCTAssertThrowsError(
      try validateTrainMirrorLayout(
        package: fixture.archive, mirror: mirror.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(error as? TrainMirrorLayoutError, .objectTruncated("BOOT-A.TIR"))
    }
  }

  func testMirrorLayoutRejectsOverlongObject() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let mirror = try copyMirrorFixtureTree(fixture)
    defer { try? FileManager.default.removeItem(at: mirror) }
    let object = mirror.appendingPathComponent("BOOT-A.TIR")
    guard var bytes = FileManager.default.contents(atPath: object.path).map({ [UInt8]($0) })
    else { throw MirrorFixtureFailure.invalid }
    bytes.append(0xe1)
    try Data(bytes).write(to: object)

    XCTAssertThrowsError(
      try validateTrainMirrorLayout(
        package: fixture.archive, mirror: mirror.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(error as? TrainMirrorLayoutError, .objectOverlong("BOOT-A.TIR"))
    }
  }

  func testMirrorLayoutRejectsForeignObject() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let mirror = try copyMirrorFixtureTree(fixture)
    defer { try? FileManager.default.removeItem(at: mirror) }
    try Data([0]).write(to: mirror.appendingPathComponent(".DS_Store"))

    XCTAssertThrowsError(
      try validateTrainMirrorLayout(
        package: fixture.archive, mirror: mirror.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(error as? TrainMirrorLayoutError, .unexpectedObject(".DS_Store"))
    }
  }

  func testMirrorLayoutTreatsDanglingSymbolicLinkAsNonRegularObject() throws {
    #if !os(Windows) && !os(WASI)
      let fixture = try prepareMirrorPackage()
      defer { removeMirrorFixture(fixture) }
      let mirror = try copyMirrorFixtureTree(fixture)
      defer { try? FileManager.default.removeItem(at: mirror) }
      let object = mirror.appendingPathComponent("BOOT-A.TIR")
      try FileManager.default.removeItem(at: object)
      try FileManager.default.createSymbolicLink(
        at: object, withDestinationURL: mirror.appendingPathComponent("absent-target"))

      XCTAssertThrowsError(
        try validateTrainMirrorLayout(
          package: fixture.archive, mirror: mirror.path, authority: fixture.authority)
      ) { error in
        XCTAssertEqual(error as? TrainMirrorLayoutError, .nonRegularObject("BOOT-A.TIR"))
      }
    #endif
  }

  func testMirrorLayoutRejectsMissingDeltaObject() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let mirror = try copyMirrorFixtureTree(fixture)
    defer { try? FileManager.default.removeItem(at: mirror) }
    let missing = fixture.objects.keys.first { $0.hasPrefix("FROM-") && $0.hasSuffix("/IMAGE-A.TDL") }
    let path = try XCTUnwrap(missing)
    try FileManager.default.removeItem(at: mirror.appendingPathComponent(path))

    XCTAssertThrowsError(
      try validateTrainMirrorLayout(
        package: fixture.archive, mirror: mirror.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(error as? TrainMirrorLayoutError, .missingObject(path))
    }
  }

  func testMirrorStageRefusesExistingOutputWithoutReplacingIt() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: output) }
    try Data([77]).write(to: output.appendingPathComponent("sentinel"))

    XCTAssertThrowsError(
      try stageTrainMirrorLayout(
        package: fixture.archive, output: output.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(error as? TrainMirrorLayoutError, .outputConflict(output.path))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: output.appendingPathComponent("sentinel").path))
  }

  func testLargeMirrorLayoutStagingAndValidationThroughput() throws {
    let fixture = try prepareMirrorPackage(wholeImageSectors: 513)
    defer { removeMirrorFixture(fixture) }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true).path
    defer { try? FileManager.default.removeItem(atPath: output) }

    let stageStarted = Date()
    let staged = try stageTrainMirrorLayout(
      package: fixture.archive, output: output, authority: fixture.authority)
    let stagedSeconds = Date().timeIntervalSince(stageStarted)
    let checkStarted = Date()
    let checked = try validateTrainMirrorLayout(
      package: fixture.archive, mirror: output, authority: fixture.authority)
    let checkedSeconds = Date().timeIntervalSince(checkStarted)
    let megabytes = Double(staged.bytes) / (1024 * 1024)
    print(
      "mirror layout benchmark: staged \(megabytes) MB in \(stagedSeconds)s, "
        + "validated in \(checkedSeconds)s")
    XCTAssertEqual(checked.bytes, fixture.objectBytes)
  }

  func testUnreachableMirrorFails() throws {
    let fixture = try prepareMirrorPackage()
    defer { removeMirrorFixture(fixture) }
    // Bind a port and let it go: nothing accepts there now.
    let server = MirrorServer(prefix: prefix)
    try server.start()
    let port = server.port
    server.stop()

    XCTAssertThrowsError(
      try validateTrainMirror(
        package: fixture.archive, host: "127.0.0.1", port: port, prefix: prefix,
        authority: fixture.authority)
    ) { error in
      guard case TrainMirrorValidationError.transport = error else {
        XCTFail("expected transport failure, got \(error)")
        return
      }
    }
  }
}

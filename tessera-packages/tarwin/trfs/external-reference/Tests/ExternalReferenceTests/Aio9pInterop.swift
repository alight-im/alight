import Foundation
import Synchronization
import XCTest

import TarwinFsWire
import TarwinNetFS
import TarwinReadOnlyFS

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Wire-interoperability evidence against the pinned third-party aio9p
/// package (see external-reference/README.md): its in-memory example server
/// and its asyncio client machinery are separate provenance from every Swift
/// and in-repo implementation, so byte-level agreement is independent
/// evidence rather than implementation diversity inside the repository.
///
/// The harness scripts are plumbing only. `tools/aio9p_server.py` binds
/// aio9p's server example to a unix domain socket; `tools/aio9p_client.py`
/// drives the production `NinePServer` through aio9p's client machinery.
/// Neither contains protocol logic beyond the fixed payload layouts aio9p
/// 0.3.3's own client helpers implement incorrectly, which the harness
/// documents at each use.

/// An in-memory writable volume beneath the production 9P server, equivalent
/// scaffolding to the network package's own server tests. The test interacts
/// with it through the wire and cross-checks it afterwards; nothing in the
/// server answer path is pre-arranged.
final class Aio9pBackingVolume: WritableVolume {
  final class Object {
    let id: UInt64
    let type: FsNodeType
    var name: [UInt8]
    var data: [UInt8] = []
    var children: [[UInt8]: Object] = [:]
    var order: [[UInt8]] = []

    init(id: UInt64, type: FsNodeType, name: [UInt8]) {
      self.id = id
      self.type = type
      self.name = name
    }
  }

  var broken = false
  var wrote = false
  private var objects: [UInt64: Object] = [:]
  private var nextID: UInt64 = 2
  private let rootObject = Object(id: 1, type: .directory, name: [])

  init() { objects[1] = rootObject }

  func fail() {}
  func trim() {}

  private func object(_ id: UInt64) throws -> Object {
    guard let object = objects[id] else { throw FsFailure(.notFound) }
    return object
  }

  func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64 {
    let parentObject = try object(parent)
    guard parentObject.type == .directory else { throw FsFailure(.notDirectory) }
    guard let child = parentObject.children[name] else { throw FsFailure(.notFound) }
    return child.id
  }

  func attributes(_ id: UInt64) throws -> FsEntry {
    let object = try self.object(id)
    guard let entry = FsEntry(
      id: object.id, size: object.type == .directory ? 0 : UInt64(object.data.count),
      type: object.type, name: object.name)
    else { throw FsFailure(.io) }
    return entry
  }

  func entry(parent: UInt64, index: UInt64) throws -> FsEntry? {
    let parentObject = try object(parent)
    guard parentObject.type == .directory else { throw FsFailure(.notDirectory) }
    guard index < UInt64(parentObject.order.count) else { return nil }
    let name = parentObject.order[Int(index)]
    guard let child = parentObject.children[name] else { throw FsFailure(.io) }
    return try attributes(child.id)
  }

  func read(_ id: UInt64, offset: UInt64, count: Int) throws -> [UInt8] {
    let object = try self.object(id)
    guard object.type == .file else { throw FsFailure(.invalid) }
    guard offset <= UInt64(object.data.count) else { return [] }
    return Array(object.data.dropFirst(Int(offset)).prefix(count))
  }

  func write(_ id: UInt64, offset: UInt64, bytes: [UInt8]) throws -> Int {
    let object = try self.object(id)
    guard object.type == .file else { throw FsFailure(.invalid) }
    let position = offset == UInt64.max ? object.data.count : Int(offset)
    if position > object.data.count {
      object.data += [UInt8](repeating: 0, count: position - object.data.count)
    }
    let end = position + bytes.count
    if end > object.data.count {
      object.data += [UInt8](repeating: 0, count: end - object.data.count)
    }
    object.data.replaceSubrange(position..<end, with: bytes)
    wrote = true
    return bytes.count
  }

  func resize(_ id: UInt64, to size: UInt64) throws {
    let object = try self.object(id)
    guard object.type == .file else { throw FsFailure(.invalid) }
    if size < UInt64(object.data.count) { object.data.removeLast(object.data.count - Int(size)) }
    if size > UInt64(object.data.count) {
      object.data += [UInt8](repeating: 0, count: Int(size) - object.data.count)
    }
    wrote = true
  }

  func create(parent: UInt64, name: [UInt8], directory: Bool) throws -> UInt64 {
    let parentObject = try object(parent)
    guard parentObject.type == .directory else { throw FsFailure(.notDirectory) }
    guard parentObject.children[name] == nil else { throw FsFailure(.exists) }
    let child = Object(id: nextID, type: directory ? .directory : .file, name: name)
    nextID += 1
    objects[child.id] = child
    parentObject.children[name] = child
    parentObject.order.append(name)
    wrote = true
    return child.id
  }

  func remove(parent: UInt64, name: [UInt8]) throws {
    let parentObject = try object(parent)
    guard let child = parentObject.children[name] else { throw FsFailure(.notFound) }
    guard child.type != .directory || child.children.isEmpty else { throw FsFailure(.notEmpty) }
    parentObject.children.removeValue(forKey: name)
    parentObject.order.removeAll { $0 == name }
    wrote = true
  }

  func rename(
    parent: UInt64, name: [UInt8], to destination: UInt64, newName: [UInt8], mode: FsRenameMode
  ) throws {
    guard mode != .exchange else { throw FsFailure(.unsupported) }
    let source = try object(parent)
    let target = try object(destination)
    guard source.type == .directory, target.type == .directory else {
      throw FsFailure(.notDirectory)
    }
    guard let child = source.children[name] else { throw FsFailure(.notFound) }
    if let old = target.children[newName] {
      guard mode == .replace else { throw FsFailure(.exists) }
      guard old.type != .directory || old.children.isEmpty else { throw FsFailure(.notEmpty) }
      target.children.removeValue(forKey: newName)
      target.order.removeAll { $0 == newName }
    }
    source.children.removeValue(forKey: name)
    source.order.removeAll { $0 == name }
    child.name = newName
    target.children[newName] = child
    target.order.append(newName)
    wrote = true
  }

  func sync() throws {}

  func statistics() throws -> FsVolumeStatistics {
    guard let statistics = FsVolumeStatistics(
      blockBytes: 4096, totalBlocks: 1024, freeBlocks: 1024, availableBlocks: 1024,
      totalNodes: 4096, freeNodes: 4096, flags: 0, maxNameBytes: 255)
    else { throw FsFailure(.io) }
    return statistics
  }
}

/// Exact-byte transport over one end of a socket pair. A socket write can
/// suppress SIGPIPE on the socket, so a failing harness process reports its
/// own nonzero exit instead of taking down the test runner while the server
/// answers its last frame.
private final class Aio9pSocketTransport: NinePByteTransport {
  let descriptor: Int32
  private let openState = Mutex(true)

  init?(descriptor: Int32) {
    guard descriptor >= 0 else { return nil }
    self.descriptor = descriptor
    #if canImport(Darwin)
    var yes: Int32 = 1
    _ = setsockopt(
      descriptor, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    #endif
  }

  func invalidate() {
    let closeNow = openState.withLock { open in
      guard open else { return false }
      open = false
      return true
    }
    guard closeNow else { return }
    // Shutdown wakes the blocked receiver before the descriptor is closed;
    // closing alone is not specified to interrupt a blocking recv.
    _ = shutdown(descriptor, SHUT_RDWR)
    _ = close(descriptor)
  }

  private var open: Bool { openState.withLock { $0 } }

  func writeAll(_ bytes: [UInt8]) -> Bool {
    guard open else { return false }
    if bytes.isEmpty { return true }
    var done = 0
    while done < bytes.count {
      let written = bytes.withUnsafeBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return -1 }
        #if canImport(Darwin)
        let flags: Int32 = 0
        #else
        let flags = MSG_NOSIGNAL
        #endif
        return send(descriptor, base.advanced(by: done), bytes.count - done, flags)
      }
      if written > 0 {
        done += written
      } else if written < 0, errno == EINTR {
        continue
      } else {
        return false
      }
    }
    return true
  }

  func readAll(_ count: Int) -> [UInt8]? {
    guard open, count >= 0 else { return nil }
    if count == 0 { return [] }
    var result = [UInt8](repeating: 0, count: count)
    var done = 0
    while done < count {
      let amount = result.withUnsafeMutableBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return -1 }
        return recv(descriptor, base.advanced(by: done), count - done, 0)
      }
      if amount > 0 {
        done += amount
      } else if amount < 0, errno == EINTR {
        continue
      } else {
        return nil
      }
    }
    return result
  }
}

private struct Aio9pServerThreadBox<T>: @unchecked Sendable {
  let value: T
}

private final class Aio9pServerThreadResult: @unchecked Sendable {
  private let state = Mutex<String?>(nil)

  func record(_ error: Error) {
    state.withLock { value in
      if value == nil { value = String(describing: error) }
    }
  }

  var error: String? { state.withLock { $0 } }
}

/// Runs `tools/aio9p_client.py` as a real subprocess speaking binary 9P
/// frames on a socket pair while the production `NinePServer` serves the
/// other end in a worker thread. The third-party client shares no protocol
/// code with either Swift side; protocol bytes are the only interface.
private final class Aio9pClientProcess {
  let process = Process()
  let transport: Aio9pSocketTransport
  let thread: Thread
  let result = Aio9pServerThreadResult()

  init?(volume: Aio9pBackingVolume, python: String, script: String) {
    var pair: [Int32] = [-1, -1]
    #if canImport(Darwin)
    let socketType = SOCK_STREAM
    #else
    let socketType = Int32(SOCK_STREAM.rawValue)
    #endif
    guard socketpair(AF_UNIX, socketType, 0, &pair) == 0 else { return nil }
    let child = FileHandle(fileDescriptor: pair[1], closeOnDealloc: false)
    process.executableURL = URL(fileURLWithPath: python)
    process.arguments = [script]
    process.standardInput = child
    process.standardOutput = child

    do {
      try process.run()
    } catch {
      _ = close(pair[0])
      _ = close(pair[1])
      return nil
    }
    _ = close(pair[1])
    guard let transport = Aio9pSocketTransport(descriptor: pair[0]) else {
      process.terminate()
      _ = close(pair[0])
      return nil
    }
    self.transport = transport
    let server = Aio9pServerThreadBox(value: NinePServer(volume: volume, transport: transport))
    let result = self.result
    thread = Thread {
      do {
        try server.value.serve()
      } catch {
        result.record(error)
      }
    }
    thread.start()
  }

  deinit { transport.invalidate() }

  func finish(file: StaticString = #filePath, line: UInt = #line) throws {
    let deadline = Date().addingTimeInterval(20)
    while process.isRunning, Date() < deadline {
      usleep(10_000)
    }
    if process.isRunning {
      process.terminate()
      XCTFail("third-party 9P client did not finish", file: file, line: line)
    }
    process.waitUntilExit()
    transport.invalidate()
    let threadDeadline = Date().addingTimeInterval(2)
    while thread.isExecuting, Date() < threadDeadline {
      usleep(10_000)
    }
    XCTAssertFalse(thread.isExecuting, "9P server thread did not finish", file: file, line: line)
    XCTAssertEqual(process.terminationStatus, 0, file: file, line: line)
    if let error = result.error {
      // End-of-stream is the correct terminal state after a successful
      // client process exits: exact-byte framing cannot represent a clean
      // unmount, so the server's documented terminal error is expected here.
      XCTAssertEqual(error, "transportLost", file: file, line: line)
    }
  }
}

final class Aio9pInteropTests: XCTestCase {
  private let clientScript =
    packageRoot.appendingPathComponent("tools/aio9p_client.py").path
  private let serverScript =
    packageRoot.appendingPathComponent("tools/aio9p_server.py").path

  /// A Python with the pinned third-party aio9p installed, or a skip: the
  /// reference is external evidence, never a silently absent pass.
  private func python() throws -> String {
    let candidate = try pythonForWireReference()
    let probe = Process()
    probe.executableURL = URL(fileURLWithPath: candidate)
    probe.arguments = ["-c", "import aio9p"]
    probe.standardOutput = FileHandle.nullDevice
    probe.standardError = FileHandle.nullDevice
    try probe.run()
    probe.waitUntilExit()
    guard probe.terminationStatus == 0 else {
      throw XCTSkip("aio9p is not installed for \(candidate) (see run.sh)")
    }
    return candidate
  }

  /// The third-party client drives the production server through real
  /// frames: version negotiation, attach, fid cloning, create, positional
  /// writes through aio9p's unmodified write helper, exact reads, stat
  /// records and qid-version mutation evidence through the unmodified stat
  /// helper, directory enumeration parsed by aio9p's own stat record parser
  /// including positioned continuation at an exact entry boundary and the
  /// refusal of a mid-entry position, a multi-component walk, refusal of a
  /// nonempty directory removal beside removal of the emptied directory,
  /// open-time and wstat truncation, read-only open-mode
  /// enforcement and a failed walk whose exact-shape Rerror aio9p's own
  /// error parser accepts. Afterwards Swift cross-checks that the backing
  /// volume holds exactly the written bytes.
  func testThirdPartyClientDrivesProductionServer() throws {
    let backing = Aio9pBackingVolume()
    let harness = try XCTUnwrap(Aio9pClientProcess(
      volume: backing, python: python(), script: clientScript))
    try harness.finish()

    let alpha = try backing.lookup(parent: 1, name: Array("alpha".utf8))
    let sparseAlpha = Array("third-party-client".utf8)
      + [UInt8](repeating: 0, count: 6)
      + Array("far".utf8)
    XCTAssertEqual(try backing.read(alpha, offset: 0, count: 64), sparseAlpha)
    XCTAssertEqual(try backing.read(alpha, offset: 18, count: 6), [UInt8](repeating: 0, count: 6))
    let truncated = try backing.lookup(parent: 1, name: Array("trunc".utf8))
    XCTAssertEqual(try backing.read(truncated, offset: 0, count: 64), Array("z".utf8))
    XCTAssertThrowsError(try backing.lookup(parent: 1, name: Array("sub".utf8)))
    XCTAssertThrowsError(try backing.lookup(parent: 1, name: Array("beta".utf8)))
    XCTAssertThrowsError(try backing.lookup(parent: 1, name: Array("gamma".utf8)))
  }

  /// In the other direction the production client and volume mount the
  /// third-party server. Version negotiation falls back to base 9P2000
  /// exactly once. The harness seeds only the upstream server's in-memory
  /// tree; lookup, stat-record enumeration, positional read and write and
  /// remove then cross the third-party wire implementation unchanged. The
  /// upstream server's wstat implementation edits only its stat record, so a
  /// truncation is not resize interoperability: bytes it claims were cut
  /// reappear when the length is raised again, which this test proves as the
  /// boundary rather than treating as a successful filesystem resize. Finally
  /// the documented base-dialect deviation of this server
  /// implementation is exercised exactly: it answers a failed walk with the
  /// 9P2000.u errno word appended to a base Rerror, which the strict client
  /// refuses as malformed framing and the mount fences rather than guessing
  /// at the outcome of an in-flight transaction.
  func testProductionClientAgainstThirdPartyServer() throws {
    let interpreter = try python()
    let socketPath = "/tmp/aio9p-interop-\(getpid())-\(UUID().uuidString.prefix(8)).sock"
    defer { try? FileManager.default.removeItem(atPath: socketPath) }

    let server = Process()
    server.executableURL = URL(fileURLWithPath: interpreter)
    server.arguments = [serverScript, socketPath]
    server.standardOutput = FileHandle.nullDevice
    server.standardError = FileHandle.nullDevice
    try server.run()
    defer {
      server.terminate()
      server.waitUntilExit()
    }

    // The harness binds the socket as it starts; connect once it exists.
    let started = Date()
    var descriptor: Int32 = -1
    while Date().timeIntervalSince(started) < 10 {
      if FileManager.default.fileExists(atPath: socketPath) {
        descriptor = connectUnixSocket(path: socketPath)
        if descriptor >= 0 { break }
      }
      usleep(20_000)
    }
    guard descriptor >= 0 else {
      throw XCTSkip("third-party server did not bind \(socketPath)")
    }
    #if canImport(Darwin)
    var yes: Int32 = 1
    _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    #endif
    guard let exact = NinePFileDescriptorTransport(
      readDescriptor: descriptor, writeDescriptor: descriptor, closeOnInvalidate: true)
    else {
      _ = close(descriptor)
      XCTFail("could not adopt the connected socket")
      return
    }
    let client = NinePClient(transport: exact)
    let mounted = try NinePVolume(client: client, user: Array("tarwin".utf8))

    // Negotiation evidence: the server answered `unknown` to 9P2000.L and
    // selected base 9P2000 when offered it, exactly the documented fallback.
    XCTAssertEqual(client.dialect, .base)

    // Positive wire evidence: the seeded tree is walked, enumerated, read,
    // written and removed through upstream's own server behavior. The resize
    // sequence below is boundary evidence only, not positive resize evidence.
    XCTAssertEqual(try mounted.attributes(mounted.root).type, .directory)
    var names: [[UInt8]] = []
    var index: UInt64 = 0
    while let entry = try mounted.entry(parent: mounted.root, index: index) {
      names.append(entry.name)
      index += 1
    }
    XCTAssertEqual(
      names,
      [Array("dir".utf8), Array("empty".utf8), Array("seed.txt".utf8)])

    let seed = try mounted.lookup(parent: mounted.root, name: Array("seed.txt".utf8))
    XCTAssertEqual(try mounted.attributes(seed).type, .file)
    XCTAssertEqual(try mounted.attributes(seed).size, 23)
    XCTAssertEqual(try mounted.read(seed, offset: 0, count: 64), Array("third-party-server-seed".utf8))
    XCTAssertEqual(try mounted.read(seed, offset: 6, count: 5), Array("party".utf8))

    let directory = try mounted.lookup(parent: mounted.root, name: Array("dir".utf8))
    XCTAssertEqual(try mounted.attributes(directory).type, .directory)
    let nested = try mounted.lookup(parent: directory, name: Array("nested.txt".utf8))
    XCTAssertEqual(try mounted.read(nested, offset: 0, count: 32), Array("nested-payload".utf8))
    XCTAssertEqual(try mounted.entry(parent: directory, index: 0)?.name, Array("nested.txt".utf8))
    XCTAssertNil(try mounted.entry(parent: directory, index: 1))

    XCTAssertEqual(try mounted.write(seed, offset: 6, bytes: Array("WIRE!".utf8)), 5)
    XCTAssertEqual(try mounted.read(seed, offset: 0, count: 64), Array("third-WIRE!-server-seed".utf8))
    // This upstream server answers zero to a positional write beyond EOF.
    // That is never a successful sparse write: the volume reports I/O
    // failure, publishes no partial count and stays usable for later wire
    // operations because the frame itself was well formed.
    XCTAssertThrowsError(try mounted.write(seed, offset: 64, bytes: Array("gap".utf8))) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .io)
    }
    XCTAssertFalse(mounted.broken)
    XCTAssertEqual(try mounted.read(seed, offset: 0, count: 64), Array("third-WIRE!-server-seed".utf8))
    XCTAssertEqual(try mounted.write(seed, offset: 23, bytes: Array("+END".utf8)), 4)
    XCTAssertEqual(try mounted.attributes(seed).size, 27)
    XCTAssertEqual(try mounted.read(seed, offset: 0, count: 64), Array("third-WIRE!-server-seed+END".utf8))
    // This upstream server's wstat writes the replacement length into its
    // stat record but never changes the backing byte string. The first
    // answer after a shrink looks consistent only because the volume caps its
    // read at the server-advertised EOF; growing the length again exposes
    // bytes a truthful truncation had made unreachable. That exact behavior
    // is the non-interoperability boundary, so resize is not part of the
    // positive surface claimed for this server.
    try mounted.resize(seed, to: 11)
    XCTAssertEqual(try mounted.attributes(seed).size, 11)
    try mounted.resize(seed, to: 20)
    XCTAssertEqual(try mounted.attributes(seed).size, 20)
    XCTAssertEqual(
      try mounted.read(seed, offset: 0, count: 64),
      Array("third-WIRE!-server-s".utf8),
      "the upstream server revives bytes instead of zeroing regrowth after truncation")
    try mounted.remove(parent: mounted.root, name: Array("seed.txt".utf8))
    names.removeAll()
    index = 0
    while let entry = try mounted.entry(parent: mounted.root, index: index) {
      names.append(entry.name)
      index += 1
    }
    XCTAssertEqual(names, [Array("dir".utf8), Array("empty".utf8)])

    // Removing an empty directory uses the same remove transaction on a
    // directory qid. The upstream server does not model a nonempty-directory
    // refusal, so this positive evidence is deliberately limited to the
    // empty case rather than implying that semantic.
    try mounted.remove(parent: mounted.root, name: Array("empty".utf8))
    names.removeAll()
    index = 0
    while let entry = try mounted.entry(parent: mounted.root, index: index) {
      names.append(entry.name)
      index += 1
    }
    XCTAssertEqual(names, [Array("dir".utf8)])

    // The deviation probe: a walk to an absent name makes this third-party
    // server answer a base Rerror carrying the trailing 9P2000.u errno word.
    // The strict client refuses trailing bytes in a validated reply shape;
    // the volume fences the mount rather than treating damage as absence.
    XCTAssertThrowsError(try mounted.lookup(parent: mounted.root, name: Array("absent".utf8))) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .io)
    }
    XCTAssertTrue(mounted.broken)
  }
}

/// Connect a blocking unix domain stream socket. Returns -1 on failure.
private func connectUnixSocket(path: String) -> Int32 {
  #if canImport(Darwin)
  let socketType = SOCK_STREAM
  #else
  let socketType = Int32(SOCK_STREAM.rawValue)
  #endif
  let descriptor = socket(AF_UNIX, socketType, 0)
  guard descriptor >= 0 else { return -1 }
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let bytes = Array(path.utf8)
  guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
    _ = close(descriptor)
    return -1
  }
  withUnsafeMutableBytes(of: &address.sun_path) { sunPath in
    for (index, byte) in bytes.enumerated() {
      sunPath[index] = byte
    }
  }
  let length = socklen_t(MemoryLayout<sockaddr_un>.size)
  let connected = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
      connect(descriptor, socketAddress, length)
    }
  }
  guard connected == 0 else {
    _ = close(descriptor)
    return -1
  }
  return descriptor
}

import TarwinFsWire
import TarwinNetFS
import TarwinReadOnlyFS
import XCTest

/// A complete in-memory writable volume used only as the backing filesystem
/// beneath the production 9P server. The tests interact with it exclusively
/// through 9P wire operations, never by pre-arranging server answers.
final class MemoryWritableVolume: WritableVolume {
  final class Object {
    let id: UInt64
    let type: FsNodeType
    var name: [UInt8]
    var data: [UInt8] = []
    var xattrs: [[UInt8]: [UInt8]] = [:]
    var children: [[UInt8]: Object] = [:]
    var order: [[UInt8]] = []

    init(id: UInt64, type: FsNodeType, name: [UInt8], target: [UInt8] = []) {
      self.id = id
      self.type = type
      self.name = name
      self.data = target
    }
  }

  var broken = false
  var wrote = false
  var syncs = 0
  var enumerationRequests = 0
  private var objects: [UInt64: Object] = [:]
  private var nextID: UInt64 = 2
  private let root = Object(id: 1, type: .directory, name: [])

  init() { objects[1] = root }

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
    enumerationRequests += 1
    let parentObject = try object(parent)
    guard parentObject.type == .directory else { throw FsFailure(.notDirectory) }
    guard index < UInt64(parentObject.order.count) else { return nil }
    let name = parentObject.order[Int(index)]
    guard let child = parentObject.children[name] else { throw FsFailure(.io) }
    // Enumeration answers exact directory entries: a hard-linked object
    // appears under this link's name, not whichever name it was first
    // created with, so the single object record cannot supply it.
    guard let entry = FsEntry(
      id: child.id, size: child.type == .directory ? 0 : UInt64(child.data.count),
      type: child.type, name: name)
    else { throw FsFailure(.io) }
    return entry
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
    guard position <= object.data.count else {
      object.data += [UInt8](repeating: 0, count: position - object.data.count)
      object.data += bytes
      wrote = true
      return bytes.count
    }
    let end = position + bytes.count
    if end > object.data.count { object.data += [UInt8](repeating: 0, count: end - object.data.count) }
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
    guard source.type == .directory, target.type == .directory else { throw FsFailure(.notDirectory) }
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

  func sync() throws { syncs += 1 }

  func statistics() throws -> FsVolumeStatistics {
    guard let statistics = FsVolumeStatistics(
      blockBytes: 4096, totalBlocks: 1024, freeBlocks: 1024, availableBlocks: 1024,
      totalNodes: 4096, freeNodes: 4096, flags: 0, maxNameBytes: 255)
    else { throw FsFailure(.io) }
    return statistics
  }

  func link(_ id: UInt64, into directory: UInt64, name: [UInt8]) throws {
    let child = try object(id)
    let parent = try object(directory)
    guard child.type != .directory, parent.type == .directory else { throw FsFailure(.invalid) }
    guard parent.children[name] == nil else { throw FsFailure(.exists) }
    parent.children[name] = child
    parent.order.append(name)
    wrote = true
  }

  func symbolicLink(parent: UInt64, name: [UInt8], target: [UInt8]) throws -> UInt64 {
    let parentObject = try object(parent)
    guard parentObject.children[name] == nil else { throw FsFailure(.exists) }
    let child = Object(id: nextID, type: .symlink, name: name, target: target)
    nextID += 1
    objects[child.id] = child
    parentObject.children[name] = child
    parentObject.order.append(name)
    wrote = true
    return child.id
  }

  func readLink(_ id: UInt64) throws -> [UInt8] {
    let object = try self.object(id)
    guard object.type == .symlink else { throw FsFailure(.invalid) }
    return object.data
  }

  func getXattr(_ id: UInt64, name: [UInt8]) throws -> [UInt8] {
    guard let value = try object(id).xattrs[name] else { throw FsFailure(.notFound) }
    return value
  }

  func setXattr(_ id: UInt64, name: [UInt8], value: [UInt8]) throws {
    let target = try object(id)
    target.xattrs[name] = value
    wrote = true
  }

  func listXattr(_ id: UInt64) throws -> [[UInt8]] {
    Array(try object(id).xattrs.keys)
  }

  func removeXattr(_ id: UInt64, name: [UInt8]) throws {
    let target = try object(id)
    guard target.xattrs.removeValue(forKey: name) != nil else { throw FsFailure(.notFound) }
    wrote = true
  }
}

private final class ServerTestClientTransport: NinePByteTransport {
  var serverToClient: [UInt8] = []
  var clientToServer: [UInt8] = []
  var server: NinePServer<MemoryWritableVolume>?
  var failure: Error?

  func writeAll(_ bytes: [UInt8]) -> Bool {
    clientToServer += bytes
    guard let server else { return false }
    do {
      try server.serveOnce()
      return true
    } catch {
      failure = error
      return false
    }
  }

  func readAll(_ count: Int) -> [UInt8]? {
    guard serverToClient.count >= count else { return nil }
    let answer = Array(serverToClient.prefix(count))
    serverToClient.removeFirst(count)
    return answer
  }
}

private final class ServerTestServerTransport: NinePByteTransport {
  weak var client: ServerTestClientTransport?

  func writeAll(_ bytes: [UInt8]) -> Bool {
    client?.serverToClient += bytes
    return true
  }

  func readAll(_ count: Int) -> [UInt8]? {
    guard let client, client.clientToServer.count >= count else { return nil }
    let answer = Array(client.clientToServer.prefix(count))
    client.clientToServer.removeFirst(count)
    return answer
  }
}

final class NinePServerTests: XCTestCase {
  private func mounted() throws -> (NinePVolume, MemoryWritableVolume, ServerTestClientTransport) {
    let backing = MemoryWritableVolume()
    let clientEnd = ServerTestClientTransport()
    let serverEnd = ServerTestServerTransport()
    clientEnd.server = NinePServer(volume: backing, transport: serverEnd)
    serverEnd.client = clientEnd
    let client = NinePClient(transport: clientEnd)
    let volume = try NinePVolume(
      client: client, user: Array("tarwin".utf8), maximumMessageBytes: 8192)
    return (volume, backing, clientEnd)
  }

  private func rawMounted() -> (MemoryWritableVolume, ServerTestClientTransport) {
    let backing = MemoryWritableVolume()
    let clientEnd = ServerTestClientTransport()
    let serverEnd = ServerTestServerTransport()
    clientEnd.server = NinePServer(volume: backing, transport: serverEnd)
    serverEnd.client = clientEnd
    return (backing, clientEnd)
  }

  @discardableResult
  private func rpc(
    _ endpoint: ServerTestClientTransport, _ type: NinePMessageType, tag: UInt16, payload: [UInt8]
  ) throws -> (NinePMessageType, [UInt8]) {
    guard endpoint.writeAll(try NinePWire.frame(type, tag: tag, payload: payload)),
      let head = endpoint.readAll(4)
    else { throw FsFailure(.io) }
    let length = Int(NinePWire.readU32(head, 0))
    guard length >= 7, let rest = endpoint.readAll(length - 4) else { throw FsFailure(.io) }
    let (replyType, _, replyPayload) = try NinePWire.frameTypeTagPayload(head + rest)
    return (replyType, replyPayload)
  }

  private func rawLinuxAttach(_ endpoint: ServerTestClientTransport, fid: UInt32) throws -> NinePQid {
    _ = try rpc(
      endpoint, .tVersion, tag: 1,
      payload: NinePWire.u32(8192) + (try NinePWire.string(Array(NineP.linuxVersion.utf8))))
    var payload = NinePWire.u32(fid) + NinePWire.u32(NineP.noFid)
    payload += try NinePWire.string(Array("u".utf8))
    payload += try NinePWire.string([])
    payload += NinePWire.u32(0)
    let (type, answer) = try rpc(endpoint, .tAttach, tag: 2, payload: payload)
    XCTAssertEqual(type, .rAttach)
    return try NinePWire.readQid(answer, 0)
  }

  private func qidPaths(_ payload: [UInt8]) -> [UInt64] {
    guard payload.count >= 2 else { return [] }
    let count = Int(NinePWire.readU16(payload, 0))
    guard payload.count == 2 + count * 13 else { return [] }
    return (0..<count).map { NinePWire.readU64(payload, 2 + $0 * 13 + 5) }
  }

  /// The production client and server meet only in frames. This exercises
  /// Linux dialect negotiation, creation, positioned I/O, enumeration,
  /// replacement rename, hard-link identity, xattrs, symlink bytes and fsync
  /// in one connected filesystem workflow.
  func testLinuxClientAndServerInteroperateThroughWireOperations() throws {
    let (volume, backing, endpoint) = try mounted()
    XCTAssertNil(endpoint.failure)

    let directory = try volume.create(parent: 1, name: Array("dir".utf8), directory: true)
    let file = try volume.create(parent: directory, name: Array("file".utf8), directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: Array("hello".utf8)), 5)
    XCTAssertEqual(try volume.read(file, offset: 1, count: 3), Array("ell".utf8))
    XCTAssertEqual(try volume.lookup(parent: directory, name: Array("file".utf8)), file)
    XCTAssertEqual(try volume.entry(parent: directory, index: 0)?.id, file)

    try volume.link(file, into: 1, name: Array("alias".utf8))
    XCTAssertEqual(try volume.lookup(parent: 1, name: Array("alias".utf8)), file)
    let madeSymlink = try volume.symbolicLink(parent: 1, name: Array("link".utf8), target: Array("dir/file".utf8))
    XCTAssertNotEqual(madeSymlink, 0)
    let symlink = try volume.lookup(parent: 1, name: Array("link".utf8))
    XCTAssertEqual(try volume.readLink(symlink), Array("dir/file".utf8))

    try volume.setXattr(file, name: Array("user.value".utf8), value: [1, 2, 3])
    XCTAssertEqual(try volume.getXattr(file, name: Array("user.value".utf8)), [1, 2, 3])
    XCTAssertTrue(try volume.listXattr(file).contains(Array("user.value".utf8)))

    try volume.rename(
      parent: directory, name: Array("file".utf8), to: 1, newName: Array("moved".utf8),
      mode: .replace)
    XCTAssertEqual(try volume.lookup(parent: 1, name: Array("moved".utf8)), file)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 5), Array("hello".utf8))
    try volume.sync()
    XCTAssertGreaterThan(backing.syncs, 0)
  }

  /// Base 9P lacks native links and xattrs, but its create/write/stat data
  /// path must still be exact, including the protocol's repeated-size stat
  /// payload and directory-record stream.
  func testBaseDialectWorkflowUsesExactBaseWireOperations() throws {
    let backing = MemoryWritableVolume()
    let clientEnd = ServerTestClientTransport()
    let serverEnd = ServerTestServerTransport()
    clientEnd.server = NinePServer(volume: backing, transport: serverEnd)
    serverEnd.client = clientEnd
    let client = NinePClient(transport: clientEnd)
    try client.version(maximumBytes: 8192)
    _ = try client.attach(fid: 1, user: Array("u".utf8), tree: [])
    _ = try client.create(fid: 1, name: Array("base".utf8), permissions: NineP.dmDir | 0o755, mode: NineP.oRead)
    try client.clunk(1)
    _ = try client.attach(fid: 2, user: Array("u".utf8), tree: [])
    _ = try client.walk(fid: 2, newfid: 1, components: [Array("base".utf8)])
    _ = try client.create(fid: 1, name: Array("data".utf8), permissions: 0o644, mode: NineP.oReadWrite)
    XCTAssertEqual(try client.write(fid: 1, offset: 0, bytes: [9, 8, 7]), 3)
    XCTAssertEqual(try client.read(fid: 1, offset: 0, count: 3), [9, 8, 7])
    XCTAssertEqual(try client.stat(1).length, 3)

    // Linux operation numbers are not aliases of base operations. After a
    // base version negotiation even a structurally valid Tstatfs remains
    // operation-not-supported rather than accidentally entering dotl code.
    let (reply, _) = try rpc(clientEnd, .tStatfs, tag: 90, payload: NinePWire.u32(1))
    XCTAssertEqual(reply, .rError)

    // Flush is common dialect-independent wire surface. With synchronous
    // service there is no old request to cancel, so exact QEMU behavior is
    // Rflush for a well-formed oldtag and an error for malformed length.
    XCTAssertNoThrow(try client.flush(tag: 77))
    let (badFlush, _) = try rpc(clientEnd, .tFlush, tag: 91, payload: [0])
    XCTAssertEqual(badFlush, .rError)
    XCTAssertNil(clientEnd.failure)
  }

  /// A partial multi-component walk is a successful 9P answer carrying only
  /// the qids reached; it must neither create the destination fid nor erase
  /// the source fid. The raw frame checks protocol behavior the high-level
  /// client intentionally hides from ordinary callers.
  func testPartialWalkDoesNotInstallDestinationFid() throws {
    let (_, backing, endpoint) = try mounted()
    _ = try backing.create(parent: 1, name: Array("exists".utf8), directory: true)
    let root: UInt32 = 30
    let clone: UInt32 = 31
    var payload = NinePWire.u32(root) + NinePWire.u32(clone) + NinePWire.u16(2)
    payload += try NinePWire.string(Array("exists".utf8))
    payload += try NinePWire.string(Array("missing".utf8))
    XCTAssertTrue(endpoint.writeAll(try NinePWire.frame(.tAttach, tag: 1,
      payload: NinePWire.u32(root) + NinePWire.u32(NineP.noFid)
        + (try NinePWire.string(Array("u".utf8))) + (try NinePWire.string([])) + NinePWire.u32(0))))
    _ = endpoint.readAll(4)
    endpoint.serverToClient.removeAll()
    XCTAssertTrue(endpoint.writeAll(try NinePWire.frame(.tWalk, tag: 2, payload: payload)))
    guard let head = endpoint.readAll(4) else { return XCTFail("missing reply") }
    let length = Int(NinePWire.readU32(head, 0))
    guard let rest = endpoint.readAll(length - 4) else { return XCTFail("short reply") }
    let (type, _, answer) = try NinePWire.frameTypeTagPayload(head + rest)
    XCTAssertEqual(type, .rWalk)
    XCTAssertEqual(NinePWire.readU16(answer, 0), 1)

    // Cloning the still-valid source succeeds, proving the failed partial
    // walk neither consumed it nor left the destination allocated.
    XCTAssertTrue(endpoint.writeAll(try NinePWire.frame(
      .tWalk, tag: 3,
      payload: NinePWire.u32(root) + NinePWire.u32(32) + NinePWire.u16(0))))
    _ = endpoint.readAll(4)
    endpoint.serverToClient.removeAll()
    XCTAssertTrue(endpoint.writeAll(try NinePWire.frame(
      .tWalk, tag: 4,
      payload: NinePWire.u32(clone) + NinePWire.u32(33) + NinePWire.u16(0))))
    guard let errorHead = endpoint.readAll(4), let errorRest = endpoint.readAll(Int(NinePWire.readU32(errorHead, 0)) - 4)
    else { return XCTFail("missing bad-fid error") }
    XCTAssertEqual(try NinePWire.frameTypeTagPayload(errorHead + errorRest).0, .rLError)
  }

  /// Reads of one large directory are served from a generation-stable byte
  /// image rather than rescanning the namespace for every positioned read.
  /// The observable contract is exact ordered data at split positions while
  /// mutations correctly invalidate the image.
  func testLargeDirectorySplitReadsRemainExactAcrossMutation() throws {
    let (volume, backing, _) = try mounted()
    let directory = try volume.create(parent: 1, name: Array("many".utf8), directory: true)
    for index in 0..<160 {
      _ = try volume.create(parent: directory, name: Array("f\(index)".utf8), directory: false)
    }
    func scanNames() throws -> [[UInt8]] {
      var names: [[UInt8]] = []
      var index = UInt64(0)
      while let entry = try volume.entry(parent: directory, index: index) {
        names.append(entry.name)
        index += 1
      }
      return names
    }
    backing.enumerationRequests = 0
    let names = try scanNames()
    let firstCost = backing.enumerationRequests
    XCTAssertEqual(names.count, 160)
    XCTAssertTrue(names.contains(Array("f159".utf8)))
    backing.enumerationRequests = 0
    _ = try scanNames()
    let repeatedCost = backing.enumerationRequests
    XCTAssertLessThanOrEqual(repeatedCost, max(1, firstCost / 10))

    _ = try volume.create(parent: directory, name: Array("later".utf8), directory: false)
    let afterMutation = try scanNames()
    XCTAssertTrue(afterMutation.contains(Array("later".utf8)))
  }

  /// Dot and dot-dot are protocol walk components, not backing-store names.
  /// They follow the fid's exact ancestry and the export root's parent is
  /// itself, so a client can normalize paths without ever escaping the root.
  func testWalkDotAndDotDotFollowFidAncestryInsideExportRoot() throws {
    let (backing, endpoint) = rawMounted()
    let outer = try backing.create(parent: 1, name: Array("outer".utf8), directory: true)
    _ = try backing.create(parent: outer, name: Array("inner".utf8), directory: true)
    let rootQid = try rawLinuxAttach(endpoint, fid: 10)

    var payload = NinePWire.u32(10) + NinePWire.u32(11) + NinePWire.u16(5)
    for name in ["outer", "inner", "..", "..", "."] {
      payload += try NinePWire.string(Array(name.utf8))
    }
    let (type, answer) = try rpc(endpoint, .tWalk, tag: 3, payload: payload)
    XCTAssertEqual(type, .rWalk)
    let paths = qidPaths(answer)
    XCTAssertEqual(paths.count, 5)
    XCTAssertEqual(paths[2], paths[0])
    XCTAssertEqual(paths[3], rootQid.path)
    XCTAssertEqual(paths[4], rootQid.path)
  }

  /// Renaming a directory rewrites the matching component inside every
  /// descendant fid's lineage. A fid acquired before the move can still
  /// remove exactly the object it names at its post-move entry, rather than
  /// becoming stale merely because an ancestor moved.
  func testDescendantFidLineageSurvivesDirectoryRenameForExactRemoval() throws {
    let (backing, endpoint) = rawMounted()
    let outer = try backing.create(parent: 1, name: Array("outer".utf8), directory: true)
    _ = try backing.create(parent: outer, name: Array("child".utf8), directory: false)
    _ = try rawLinuxAttach(endpoint, fid: 10)

    var walkPayload = NinePWire.u32(10) + NinePWire.u32(20) + NinePWire.u16(2)
    walkPayload += try NinePWire.string(Array("outer".utf8))
    walkPayload += try NinePWire.string(Array("child".utf8))
    let (walkType, _) = try rpc(endpoint, .tWalk, tag: 3, payload: walkPayload)
    XCTAssertEqual(walkType, .rWalk)

    var renamePayload = NinePWire.u32(10) + (try NinePWire.string(Array("outer".utf8)))
    renamePayload += NinePWire.u32(10) + (try NinePWire.string(Array("moved".utf8)))
    let (renameType, _) = try rpc(endpoint, .tRenameat, tag: 4, payload: renamePayload)
    XCTAssertEqual(renameType, .rRenameat)

    let (removeType, _) = try rpc(endpoint, .tRemove, tag: 5, payload: NinePWire.u32(20))
    XCTAssertEqual(removeType, .rRemove)

    var movedWalk = NinePWire.u32(10) + NinePWire.u32(21) + NinePWire.u16(1)
    movedWalk += try NinePWire.string(Array("moved".utf8))
    let (movedType, _) = try rpc(endpoint, .tWalk, tag: 6, payload: movedWalk)
    XCTAssertEqual(movedType, .rWalk)
    var childWalk = NinePWire.u32(21) + NinePWire.u32(22) + NinePWire.u16(1)
    childWalk += try NinePWire.string(Array("child".utf8))
    let (childType, _) = try rpc(endpoint, .tWalk, tag: 7, payload: childWalk)
    XCTAssertEqual(childType, .rLError)
  }

  /// Linux Tmknod carries exact mode type bits. A regular file is created
  /// without consuming its parent fid; missing type bits are malformed and
  /// host-only special node kinds answer unsupported rather than silently
  /// becoming regular files in the A.5 backing volume.
  func testLinuxMknodCreatesOnlyRepresentableRegularFiles() throws {
    let (backing, endpoint) = rawMounted()
    _ = try rawLinuxAttach(endpoint, fid: 10)

    func errno(_ answer: (NinePMessageType, [UInt8])) -> UInt32? {
      answer.0 == .rLError ? NinePWire.readU32(answer.1, 0) : nil
    }
    func mknod(_ name: String, mode: UInt32, tag: UInt16) throws -> (NinePMessageType, [UInt8]) {
      var payload = NinePWire.u32(10) + (try NinePWire.string(Array(name.utf8)))
      payload += NinePWire.u32(mode) + NinePWire.u32(0) + NinePWire.u32(0) + NinePWire.u32(0)
      return try rpc(endpoint, .tMknod, tag: tag, payload: payload)
    }

    let (type, answer) = try mknod("made", mode: NinePL.typeRegular | 0o640, tag: 3)
    XCTAssertEqual(type, .rMknod)
    let node = try backing.lookup(parent: 1, name: Array("made".utf8))
    XCTAssertEqual(try backing.attributes(node).type, .file)
    XCTAssertEqual(try NinePWire.readQid(answer, 0).path, node)

    XCTAssertEqual(errno(try mknod("made", mode: NinePL.typeRegular, tag: 4)), NinePL.eexist)
    XCTAssertEqual(errno(try mknod("badtype", mode: 0o640, tag: 5)), NinePL.einval)
    XCTAssertEqual(errno(try mknod("pipe", mode: NinePL.typeFIFO, tag: 6)), NinePL.enotsup)
    XCTAssertThrowsError(try backing.lookup(parent: 1, name: Array("badtype".utf8)))
    XCTAssertThrowsError(try backing.lookup(parent: 1, name: Array("pipe".utf8)))
    XCTAssertNil(endpoint.failure)
  }

  /// Linux open flags are wire authority rather than Boolean hints. In
  /// particular lcreate is open-or-create unless O_EXCL is present, O_TRUNC
  /// acts on that preexisting object, and O_DIRECTORY carries ENOTDIR/EISDIR
  /// exactly as the host open syscall QEMU forwards these flags to.
  func testLinuxOpenAndCreateFlagsAreExact() throws {
    let (backing, endpoint) = rawMounted()
    let existing = try backing.create(parent: 1, name: Array("existing".utf8), directory: false)
    _ = try backing.write(existing, offset: 0, bytes: [1, 2, 3])
    _ = try backing.create(parent: 1, name: Array("directory".utf8), directory: true)
    _ = try rawLinuxAttach(endpoint, fid: 10)

    var walk = NinePWire.u32(10) + NinePWire.u32(11) + NinePWire.u16(1)
    walk += try NinePWire.string(Array("existing".utf8))
    XCTAssertEqual(try rpc(endpoint, .tWalk, tag: 3, payload: walk).0, .rWalk)

    func clone(_ source: UInt32, _ newfid: UInt32, tag: UInt16) throws {
      let empty = NinePWire.u32(source) + NinePWire.u32(newfid) + NinePWire.u16(0)
      XCTAssertEqual(try rpc(endpoint, .tWalk, tag: tag, payload: empty).0, .rWalk)
    }
    func errno(_ answer: (NinePMessageType, [UInt8])) -> UInt32? {
      answer.0 == .rLError ? NinePWire.readU32(answer.1, 0) : nil
    }
    func lopen(_ fid: UInt32, flags: UInt32, tag: UInt16) throws -> (NinePMessageType, [UInt8]) {
      try rpc(endpoint, .tLOpen, tag: tag, payload: NinePWire.u32(fid) + NinePWire.u32(flags))
    }
    func lcreate(_ fid: UInt32, name: String, flags: UInt32, tag: UInt16)
      throws -> (NinePMessageType, [UInt8])
    {
      var payload = NinePWire.u32(fid) + (try NinePWire.string(Array(name.utf8)))
      payload += NinePWire.u32(flags) + NinePWire.u32(0) + NinePWire.u32(0)
      return try rpc(endpoint, .tLCreate, tag: tag, payload: payload)
    }

    // O_DIRECTORY rejects a regular file without consuming or opening the
    // fid; the same fid can then be opened normally. A directory satisfies it.
    try clone(11, 20, tag: 4)
    XCTAssertEqual(errno(try lopen(20, flags: NinePL.openDirectory, tag: 5)), NinePL.enotdir)
    XCTAssertEqual(try lopen(20, flags: 0, tag: 6).0, .rLOpen)
    try clone(10, 21, tag: 7)
    XCTAssertEqual(try lopen(21, flags: NinePL.openDirectory, tag: 8).0, .rLOpen)
    try clone(11, 22, tag: 9)
    XCTAssertEqual(errno(try lopen(22, flags: 3, tag: 10)), NinePL.einval)

    // Without O_EXCL, lcreate opens the preexisting regular file rather than
    // failing EEXIST. O_TRUNC applies only because the object preexisted.
    try clone(10, 23, tag: 11)
    XCTAssertEqual(try lcreate(23, name: "existing", flags: 0, tag: 12).0, .rLCreate)
    let read = NinePWire.u32(23) + NinePWire.u64(0) + NinePWire.u32(3)
    let (readType, readAnswer) = try rpc(endpoint, .tRead, tag: 13, payload: read)
    XCTAssertEqual(readType, .rRead)
    XCTAssertEqual(Array(readAnswer[4...]), [1, 2, 3])
    XCTAssertEqual(try rpc(endpoint, .tClunk, tag: 14, payload: NinePWire.u32(23)).0, .rClunk)

    try clone(10, 24, tag: 15)
    XCTAssertEqual(
      try lcreate(24, name: "existing", flags: 2 | NinePL.openTruncate, tag: 16).0, .rLCreate)
    XCTAssertEqual(try backing.read(existing, offset: 0, count: 8), [])

    // O_EXCL is the exclusive-create bit. Its failure must leave the parent
    // fid unopened and reusable, exactly as a failed host open does.
    try clone(10, 25, tag: 17)
    XCTAssertEqual(
      errno(try lcreate(25, name: "existing", flags: NinePL.openExclusive, tag: 18)), NinePL.eexist)
    XCTAssertEqual(try lcreate(25, name: "existing", flags: 0, tag: 19).0, .rLCreate)

    // O_CREAT host semantics answer EISDIR for an existing directory even
    // when O_DIRECTORY is absent, and access mode three is invalid.
    try clone(10, 26, tag: 20)
    XCTAssertEqual(errno(try lcreate(26, name: "directory", flags: 0, tag: 21)), NinePL.eisdir)
    try clone(10, 27, tag: 22)
    XCTAssertEqual(errno(try lcreate(27, name: "ghost", flags: 3, tag: 23)), NinePL.einval)

    // The host syscall creates a missing regular file before O_DIRECTORY
    // makes its open fail ENOTDIR. The error leaves the parent fid reusable;
    // retrying without that bit now opens the object created by the failed
    // operation rather than requiring another create.
    try clone(10, 28, tag: 24)
    XCTAssertEqual(
      errno(try lcreate(28, name: "ghost", flags: 2 | NinePL.openDirectory, tag: 25)),
      NinePL.enotdir)
    XCTAssertNoThrow(try backing.lookup(parent: 1, name: Array("ghost".utf8)))
    XCTAssertEqual(try lcreate(28, name: "ghost", flags: 2, tag: 26).0, .rLCreate)
    XCTAssertNil(endpoint.failure)
  }

  /// Linux byte-range lock frames preserve QEMU's one-client server rule:
  /// opened fids receive LOCK success and GETLOCK answers UNLCK with the
  /// exact range/client bytes, while bare unopened object fids are EBADF and
  /// unknown lock flags are invalid.
  func testLinuxByteRangeLockWireSemantics() throws {
    let (backing, endpoint) = rawMounted()
    _ = try backing.create(parent: 1, name: Array("locked".utf8), directory: false)
    _ = try rawLinuxAttach(endpoint, fid: 10)
    var walk = NinePWire.u32(10) + NinePWire.u32(11) + NinePWire.u16(1)
    walk += try NinePWire.string(Array("locked".utf8))
    XCTAssertEqual(try rpc(endpoint, .tWalk, tag: 3, payload: walk).0, .rWalk)

    func errno(_ answer: (NinePMessageType, [UInt8])) -> UInt32? {
      answer.0 == .rLError ? NinePWire.readU32(answer.1, 0) : nil
    }
    func lockPayload(_ fid: UInt32, flags: UInt32) throws -> [UInt8] {
      var payload = NinePWire.u32(fid) + [NinePL.lockTypeWrite] + NinePWire.u32(flags)
      payload += NinePWire.u64(7) + NinePWire.u64(19) + NinePWire.u32(1234)
      payload += try NinePWire.string(Array("client-a".utf8))
      return payload
    }

    XCTAssertEqual(errno(try rpc(endpoint, .tLock, tag: 4, payload: lockPayload(11, flags: 0))), NinePL.ebadf)
    let open = NinePWire.u32(11) + NinePWire.u32(2)
    XCTAssertEqual(try rpc(endpoint, .tLOpen, tag: 5, payload: open).0, .rLOpen)

    let (lockType, lockAnswer) = try rpc(endpoint, .tLock, tag: 6, payload: lockPayload(11, flags: 0))
    XCTAssertEqual(lockType, .rLock)
    XCTAssertEqual(lockAnswer, [NinePL.lockSuccess])
    XCTAssertEqual(errno(try rpc(endpoint, .tLock, tag: 7, payload: lockPayload(11, flags: 2))), NinePL.einval)

    var getlock = NinePWire.u32(11) + [NinePL.lockTypeWrite]
    getlock += NinePWire.u64(7) + NinePWire.u64(19) + NinePWire.u32(1234)
    getlock += try NinePWire.string(Array("client-a".utf8))
    let (getType, getAnswer) = try rpc(endpoint, .tGetlock, tag: 8, payload: getlock)
    XCTAssertEqual(getType, .rGetlock)
    XCTAssertEqual(getAnswer[0], NinePL.lockTypeUnlocked)
    XCTAssertEqual(NinePWire.readU64(getAnswer, 1), 7)
    XCTAssertEqual(NinePWire.readU64(getAnswer, 9), 19)
    XCTAssertEqual(NinePWire.readU32(getAnswer, 17), 1234)
    XCTAssertEqual(Array(getAnswer[23...]), Array("client-a".utf8))

    // The string field itself may be empty: without Tlock's flags word the
    // minimum GETLOCK frame is 27 bytes, not 28. Exact frame validation must
    // not invent a nonempty-client requirement.
    var emptyGetlock = NinePWire.u32(11) + [NinePL.lockTypeWrite]
    emptyGetlock += NinePWire.u64(1) + NinePWire.u64(2) + NinePWire.u32(3)
    emptyGetlock += try NinePWire.string([])
    let (emptyType, emptyAnswer) = try rpc(endpoint, .tGetlock, tag: 9, payload: emptyGetlock)
    XCTAssertEqual(emptyType, .rGetlock)
    XCTAssertEqual(emptyAnswer.count, 23)
    XCTAssertNil(endpoint.failure)
  }

  /// An empty xattrwalk names Linux's listxattr pseudo-value. Its wire
  /// bytes are NUL-terminated names exactly as the Linux client copies them
  /// to its caller, never 9P length-prefixed strings. The same raw exchange
  /// proves the zero-length create form is removal.
  func testXattrListWireValueIsLinuxNulSeparatedFormat() throws {
    let (backing, endpoint) = rawMounted()
    let file = try backing.create(parent: 1, name: Array("file".utf8), directory: false)
    try backing.setXattr(file, name: Array("user.beta".utf8), value: [2])
    try backing.setXattr(file, name: Array("user.alpha".utf8), value: [1])
    _ = try rawLinuxAttach(endpoint, fid: 10)

    var walk = NinePWire.u32(10) + NinePWire.u32(11) + NinePWire.u16(1)
    walk += try NinePWire.string(Array("file".utf8))
    XCTAssertEqual(try rpc(endpoint, .tWalk, tag: 3, payload: walk).0, .rWalk)

    var xwalk = NinePWire.u32(11) + NinePWire.u32(12)
    xwalk += try NinePWire.string([])
    let (xwalkType, xwalkAnswer) = try rpc(endpoint, .tXattrWalk, tag: 4, payload: xwalk)
    XCTAssertEqual(xwalkType, .rXattrWalk)
    let expected = Array("user.alpha".utf8) + [0] + Array("user.beta".utf8) + [0]
    XCTAssertEqual(NinePWire.readU64(xwalkAnswer, 0), UInt64(expected.count))

    let read = NinePWire.u32(12) + NinePWire.u64(0) + NinePWire.u32(UInt32(expected.count))
    let (readType, readAnswer) = try rpc(endpoint, .tRead, tag: 5, payload: read)
    XCTAssertEqual(readType, .rRead)
    XCTAssertEqual(NinePWire.readU32(readAnswer, 0), UInt32(expected.count))
    XCTAssertEqual(Array(readAnswer[4...]), expected)

    // Xattrwalk materializes a snapshot. Replacing the attribute after the
    // size is advertised must not change bytes read through the older fid.
    var namedWalk = NinePWire.u32(11) + NinePWire.u32(13)
    namedWalk += try NinePWire.string(Array("user.beta".utf8))
    XCTAssertEqual(try rpc(endpoint, .tXattrWalk, tag: 6, payload: namedWalk).0, .rXattrWalk)
    let clone = NinePWire.u32(11) + NinePWire.u32(14) + NinePWire.u16(0)
    XCTAssertEqual(try rpc(endpoint, .tWalk, tag: 7, payload: clone).0, .rWalk)
    var replace = NinePWire.u32(14) + (try NinePWire.string(Array("user.beta".utf8)))
    replace += NinePWire.u64(1) + NinePWire.u32(0)
    XCTAssertEqual(try rpc(endpoint, .tXattrCreate, tag: 8, payload: replace).0, .rXattrCreate)
    let replacementWrite = NinePWire.u32(14) + NinePWire.u64(0) + NinePWire.u32(1) + [9]
    XCTAssertEqual(try rpc(endpoint, .tWrite, tag: 9, payload: replacementWrite).0, .rWrite)
    XCTAssertEqual(try rpc(endpoint, .tClunk, tag: 10, payload: NinePWire.u32(14)).0, .rClunk)
    let snapshotRead = NinePWire.u32(13) + NinePWire.u64(0) + NinePWire.u32(1)
    let (snapshotType, snapshotAnswer) = try rpc(endpoint, .tRead, tag: 11, payload: snapshotRead)
    XCTAssertEqual(snapshotType, .rRead)
    XCTAssertEqual(Array(snapshotAnswer[4...]), [2])

    // A zero-length xattrcreate is the dialect's removal operation, not an
    // empty value. The object fid used here is sacrificial because the
    // transaction repurposes it in place.
    var create = NinePWire.u32(11)
    create += try NinePWire.string(Array("user.alpha".utf8))
    create += NinePWire.u64(0) + NinePWire.u32(0)
    XCTAssertEqual(try rpc(endpoint, .tXattrCreate, tag: 12, payload: create).0, .rXattrCreate)
    XCTAssertEqual(
      try rpc(endpoint, .tClunk, tag: 13, payload: NinePWire.u32(11)).0, .rClunk)
    XCTAssertThrowsError(try backing.getXattr(file, name: Array("user.alpha".utf8)))
    XCTAssertEqual(try backing.getXattr(file, name: Array("user.beta".utf8)), [9])
    XCTAssertNil(endpoint.failure)
  }

  /// XATTR_CREATE and XATTR_REPLACE are exact existence authority carried
  /// to the committing clunk, not bits rejected at xattrcreate. Missing
  /// attributes use Linux ENODATA on the wire rather than ENOENT.
  func testXattrCreateFlagsAndNoDataErrnoAreExact() throws {
    let (backing, endpoint) = rawMounted()
    let file = try backing.create(parent: 1, name: Array("file".utf8), directory: false)
    _ = try rawLinuxAttach(endpoint, fid: 10)
    var walk = NinePWire.u32(10) + NinePWire.u32(11) + NinePWire.u16(1)
    walk += try NinePWire.string(Array("file".utf8))
    XCTAssertEqual(try rpc(endpoint, .tWalk, tag: 3, payload: walk).0, .rWalk)

    func clone(_ newfid: UInt32, tag: UInt16) throws {
      let emptyWalk = NinePWire.u32(11) + NinePWire.u32(newfid) + NinePWire.u16(0)
      XCTAssertEqual(try rpc(endpoint, .tWalk, tag: tag, payload: emptyWalk).0, .rWalk)
    }
    func create(_ fid: UInt32, name: String, size: UInt64, flags: UInt32, tag: UInt16)
      throws -> (NinePMessageType, [UInt8])
    {
      var payload = NinePWire.u32(fid) + (try NinePWire.string(Array(name.utf8)))
      payload += NinePWire.u64(size) + NinePWire.u32(flags)
      return try rpc(endpoint, .tXattrCreate, tag: tag, payload: payload)
    }
    func write(_ fid: UInt32, offset: UInt64, bytes: [UInt8], tag: UInt16) throws {
      var payload = NinePWire.u32(fid) + NinePWire.u64(offset) + NinePWire.u32(UInt32(bytes.count))
      payload += bytes
      XCTAssertEqual(try rpc(endpoint, .tWrite, tag: tag, payload: payload).0, .rWrite)
    }
    func writeOne(_ fid: UInt32, tag: UInt16) throws {
      try write(fid, offset: 0, bytes: [7], tag: tag)
    }
    func clunk(_ fid: UInt32, tag: UInt16) throws -> (NinePMessageType, [UInt8]) {
      try rpc(endpoint, .tClunk, tag: tag, payload: NinePWire.u32(fid))
    }
    func errno(_ answer: (NinePMessageType, [UInt8])) -> UInt32? {
      answer.0 == .rLError ? NinePWire.readU32(answer.1, 0) : nil
    }

    // Replace-only is admitted at create time and fails with ENODATA only
    // when the exact byte count is committed at clunk.
    try clone(12, tag: 4)
    XCTAssertEqual(try create(12, name: "user.x", size: 1, flags: NinePL.xattrReplaceOnly, tag: 5).0, .rXattrCreate)
    try writeOne(12, tag: 6)
    XCTAssertEqual(errno(try clunk(12, tag: 7)), NinePL.enodata)

    // An unconditional create installs the value; create-only then fails
    // EEXIST, while replace-only succeeds.
    try clone(13, tag: 8)
    XCTAssertEqual(try create(13, name: "user.x", size: 1, flags: 0, tag: 9).0, .rXattrCreate)
    try writeOne(13, tag: 10)
    XCTAssertEqual(try clunk(13, tag: 11).0, .rClunk)
    XCTAssertEqual(try backing.getXattr(file, name: Array("user.x".utf8)), [7])

    try clone(14, tag: 12)
    XCTAssertEqual(try create(14, name: "user.x", size: 1, flags: NinePL.xattrCreateOnly, tag: 13).0, .rXattrCreate)
    try writeOne(14, tag: 14)
    XCTAssertEqual(errno(try clunk(14, tag: 15)), NinePL.eexist)

    try clone(15, tag: 16)
    XCTAssertEqual(try create(15, name: "user.x", size: 1, flags: NinePL.xattrReplaceOnly, tag: 17).0, .rXattrCreate)
    try writeOne(15, tag: 18)
    XCTAssertEqual(try clunk(15, tag: 19).0, .rClunk)

    // Both bits together and unknown bits are malformed at xattrcreate.
    try clone(16, tag: 20)
    XCTAssertEqual(
      errno(try create(
        16, name: "user.x", size: 1,
        flags: NinePL.xattrCreateOnly | NinePL.xattrReplaceOnly, tag: 21)), NinePL.einval)
    try clone(17, tag: 22)
    XCTAssertEqual(errno(try create(17, name: "user.x", size: 1, flags: 4, tag: 23)), NinePL.einval)

    // Positioned fragments may complete the staged value out of order;
    // coverage, not arrival order, is the commit condition.
    try clone(22, tag: 35)
    XCTAssertEqual(try create(22, name: "user.positioned", size: 3, flags: 0, tag: 36).0, .rXattrCreate)
    try write(22, offset: 2, bytes: [99], tag: 37)
    try write(22, offset: 0, bytes: [97, 98], tag: 38)
    XCTAssertEqual(try clunk(22, tag: 39).0, .rClunk)
    XCTAssertEqual(try backing.getXattr(file, name: Array("user.positioned".utf8)), [97, 98, 99])

    // A write crossing the staged end is truncated and answers its accepted
    // count; an offset wholly beyond the end is ENOSPC.
    try clone(23, tag: 40)
    XCTAssertEqual(try create(23, name: "user.truncated", size: 2, flags: 0, tag: 41).0, .rXattrCreate)
    let crossing = NinePWire.u32(23) + NinePWire.u64(0) + NinePWire.u32(3) + [1, 2, 3]
    let (crossType, crossAnswer) = try rpc(endpoint, .tWrite, tag: 42, payload: crossing)
    XCTAssertEqual(crossType, .rWrite)
    XCTAssertEqual(NinePWire.readU32(crossAnswer, 0), 2)
    let beyond = NinePWire.u32(23) + NinePWire.u64(3) + NinePWire.u32(1) + [4]
    XCTAssertEqual(errno(try rpc(endpoint, .tWrite, tag: 43, payload: beyond)), NinePL.enospc)
    XCTAssertEqual(try clunk(23, tag: 44).0, .rClunk)
    XCTAssertEqual(try backing.getXattr(file, name: Array("user.truncated".utf8)), [1, 2])

    // The Linux/QEMU value ceiling is E2BIG, embedded NUL is not a valid
    // xattr name, and a partial staged stream errors at its committing
    // clunk rather than becoming a silent no-op.
    try clone(18, tag: 24)
    XCTAssertEqual(
      errno(try create(18, name: "user.x", size: NinePL.xattrSizeMax + 1, flags: 0, tag: 25)),
      NinePL.e2big)
    try clone(19, tag: 26)
    XCTAssertEqual(
      errno(try create(19, name: "user.bad\u{0}name", size: 1, flags: 0, tag: 27)), NinePL.einval)
    try clone(20, tag: 28)
    XCTAssertEqual(try create(20, name: "user.partial", size: 2, flags: 0, tag: 29).0, .rXattrCreate)
    try writeOne(20, tag: 30)
    XCTAssertEqual(errno(try clunk(20, tag: 31)), NinePL.einval)
    XCTAssertThrowsError(try backing.getXattr(file, name: Array("user.partial".utf8)))

    // Zero length is removal; removing a missing attribute is ENODATA.
    try clone(21, tag: 32)
    XCTAssertEqual(try create(21, name: "user.missing", size: 0, flags: 0, tag: 33).0, .rXattrCreate)
    XCTAssertEqual(errno(try clunk(21, tag: 34)), NinePL.enodata)
    XCTAssertNil(endpoint.failure)
  }

  /// Tunlinkat's flags word is Linux unlinkat authority on the wire. The
  /// production server accepts zero for files and exactly AT_REMOVEDIR for
  /// directories; it rejects the former boolean-one approximation, kind
  /// mismatches and unknown bits without removing the entry.
  func testUnlinkatRequiresExactLinuxRemoveDirFlags() throws {
    let (backing, endpoint) = rawMounted()
    _ = try backing.create(parent: 1, name: Array("file".utf8), directory: false)
    _ = try backing.create(parent: 1, name: Array("badfile".utf8), directory: false)
    _ = try backing.create(parent: 1, name: Array("directory".utf8), directory: true)
    _ = try backing.create(parent: 1, name: Array("baddir".utf8), directory: true)
    _ = try rawLinuxAttach(endpoint, fid: 10)

    func unlink(_ name: String, flags: UInt32, tag: UInt16) throws -> NinePMessageType {
      var payload = NinePWire.u32(10) + (try NinePWire.string(Array(name.utf8)))
      payload += NinePWire.u32(flags)
      return try rpc(endpoint, .tUnlinkat, tag: tag, payload: payload).0
    }
    func present(_ name: String, tag: UInt16) throws -> Bool {
      var payload = NinePWire.u32(10) + NinePWire.u32(UInt32(100) + UInt32(tag)) + NinePWire.u16(1)
      payload += try NinePWire.string(Array(name.utf8))
      return try rpc(endpoint, .tWalk, tag: tag, payload: payload).0 == .rWalk
    }

    XCTAssertEqual(try unlink("file", flags: 0, tag: 3), .rUnlinkat)
    XCTAssertFalse(try present("file", tag: 4))
    XCTAssertEqual(try unlink("directory", flags: NinePL.unlinkAtDirectory, tag: 5), .rUnlinkat)
    XCTAssertFalse(try present("directory", tag: 6))

    XCTAssertEqual(try unlink("badfile", flags: 1, tag: 7), .rLError)
    XCTAssertTrue(try present("badfile", tag: 8))
    XCTAssertEqual(try unlink("badfile", flags: NinePL.unlinkAtDirectory, tag: 9), .rLError)
    XCTAssertTrue(try present("badfile", tag: 10))
    XCTAssertEqual(try unlink("baddir", flags: 0, tag: 11), .rLError)
    XCTAssertTrue(try present("baddir", tag: 12))
    XCTAssertEqual(try unlink("baddir", flags: NinePL.unlinkAtDirectory | 1, tag: 13), .rLError)
    XCTAssertTrue(try present("baddir", tag: 14))
    XCTAssertNil(endpoint.failure)
  }

  /// A fid is object authority, not authority over whatever replacement
  /// later occupies the same name. Base `Tremove` still clunks the fid when
  /// the exact entry is stale, but it must not remove the replacement.
  func testStaleFidRemoveCannotConsumeReplacementAtSameName() throws {
    let (backing, endpoint) = rawMounted()
    _ = try backing.create(parent: 1, name: Array("victim".utf8), directory: false)
    _ = try rawLinuxAttach(endpoint, fid: 10)

    var firstWalk = NinePWire.u32(10) + NinePWire.u32(11) + NinePWire.u16(1)
    firstWalk += try NinePWire.string(Array("victim".utf8))
    let (firstType, _) = try rpc(endpoint, .tWalk, tag: 3, payload: firstWalk)
    XCTAssertEqual(firstType, .rWalk)

    var unlink = NinePWire.u32(10) + (try NinePWire.string(Array("victim".utf8)))
    unlink += NinePWire.u32(0)
    let (unlinkType, _) = try rpc(endpoint, .tUnlinkat, tag: 4, payload: unlink)
    XCTAssertEqual(unlinkType, .rUnlinkat)

    let clone = NinePWire.u32(10) + NinePWire.u32(12) + NinePWire.u16(0)
    let (cloneType, _) = try rpc(endpoint, .tWalk, tag: 5, payload: clone)
    XCTAssertEqual(cloneType, .rWalk)
    var create = NinePWire.u32(12) + (try NinePWire.string(Array("victim".utf8)))
    create += NinePWire.u32(2) + NinePWire.u32(0) + NinePWire.u32(0)
    let (createType, createAnswer) = try rpc(endpoint, .tLCreate, tag: 6, payload: create)
    XCTAssertEqual(createType, .rLCreate)
    let replacementPath = try NinePWire.readQid(createAnswer, 0).path

    let (removeType, _) = try rpc(endpoint, .tRemove, tag: 7, payload: NinePWire.u32(11))
    XCTAssertEqual(removeType, .rLError)

    var replacementWalk = NinePWire.u32(10) + NinePWire.u32(14) + NinePWire.u16(1)
    replacementWalk += try NinePWire.string(Array("victim".utf8))
    let (replacementType, replacementAnswer) = try rpc(endpoint, .tWalk, tag: 8, payload: replacementWalk)
    XCTAssertEqual(replacementType, .rWalk)
    XCTAssertEqual(qidPaths(replacementAnswer), [replacementPath])
    XCTAssertNil(endpoint.failure)
  }
}

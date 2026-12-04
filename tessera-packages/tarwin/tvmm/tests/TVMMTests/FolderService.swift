import Testing

@testable import TVMM

// The folder service (§24.3 virtio-fs, VM-058) as a guest's FUSE client
// sees it, over a volume held in memory.

/// A FUSE client: requests in, replies decoded.
struct FolderClient {
  let service: TvmmFolderService
  let order = FuseByteOrder.little

  func call(_ opcode: UInt32, node: UInt64 = 1, _ payload: [UInt8] = [], room: UInt64 = 1 << 17)
    -> FuseHostAnswer
  {
    service.request(
      FuseRequest(
        opcode: opcode, unique: 1, nodeid: node, uid: 0, gid: 0, pid: 1, payload: payload,
        byteOrder: order, highPriority: opcode == 2 || opcode == 36 || opcode == 42),
      writableCapacity: room)
  }

  static func words(_ values: [UInt32]) -> [UInt8] {
    var out: [UInt8] = []
    for value in values { FuseByteOrder.little.append32(value, to: &out) }
    return out
  }
  static func longs(_ values: [UInt64]) -> [UInt8] {
    var out: [UInt8] = []
    for value in values { FuseByteOrder.little.append64(value, to: &out) }
    return out
  }
  static func name(_ text: String) -> [UInt8] { Array(text.utf8) + [0] }

  /// The node and the file type and permission bits a reply names.
  func entry(_ answer: FuseHostAnswer) -> (node: UInt64, mode: UInt32, size: UInt64)? {
    guard case .reply(let bytes) = answer, bytes.count >= 128 else { return nil }
    return (order.load64(bytes, 0), order.load32(bytes, 40 + 60), order.load64(bytes, 40 + 8))
  }
  func lookup(_ name: String, in node: UInt64 = 1) -> (node: UInt64, mode: UInt32, size: UInt64)? {
    entry(call(1, node: node, Self.name(name)))
  }
  func forget(_ node: UInt64, _ count: UInt64 = 1) {
    _ = call(2, node: node, Self.longs([count]))
  }
  func makeDirectory(_ name: String, in node: UInt64 = 1) -> UInt64? {
    entry(call(9, node: node, Self.words([0o755, 0]) + Self.name(name)))?.node
  }
  /// Create and open for reading and writing: the node and the handle.
  func create(_ name: String, in node: UInt64 = 1, flags: UInt32 = 2) -> (node: UInt64, handle: UInt64)? {
    let answer = call(35, node: node, Self.words([flags, 0o644, 0, 0]) + Self.name(name))
    guard let made = entry(answer), case .reply(let bytes) = answer, bytes.count == 144 else {
      return nil
    }
    return (made.node, order.load64(bytes, 128))
  }
  func open(_ node: UInt64, flags: UInt32 = 0, directory: Bool = false) -> UInt64? {
    guard case .reply(let bytes) = call(directory ? 27 : 14, node: node, Self.words([flags, 0])),
      bytes.count == 16
    else { return nil }
    return order.load64(bytes, 0)
  }
  func release(_ node: UInt64, _ handle: UInt64, directory: Bool = false) -> FuseHostAnswer {
    call(directory ? 29 : 18, node: node, Self.longs([handle, 0, 0]))
  }
  func write(_ node: UInt64, _ handle: UInt64, at offset: UInt64, _ bytes: [UInt8]) -> FuseHostAnswer {
    call(
      16, node: node,
      Self.longs([handle, offset]) + Self.words([UInt32(bytes.count), 0]) + Self.longs([0])
        + Self.words([0, 0]) + bytes)
  }
  func read(_ node: UInt64, _ handle: UInt64, at offset: UInt64, _ count: UInt32, directory: Bool = false)
    -> FuseHostAnswer
  {
    call(
      directory ? 28 : 15, node: node,
      Self.longs([handle, offset]) + Self.words([count, 0]) + Self.longs([0]) + Self.words([0, 0]),
      room: UInt64(count))
  }
  /// Every name a directory holds, read in replies of at most `room` bytes.
  func names(_ node: UInt64, room: UInt32 = 4096) -> [String]? {
    guard let handle = open(node, directory: true) else { return nil }
    defer { _ = release(node, handle, directory: true) }
    var names: [String] = []
    var offset: UInt64 = 0
    while true {
      guard case .reply(let bytes) = read(node, handle, at: offset, room, directory: true) else {
        return nil
      }
      if bytes.isEmpty { return names.sorted() }
      var at = 0
      while at + 24 <= bytes.count {
        let length = Int(order.load32(bytes, at + 16))
        offset = order.load64(bytes, at + 8)
        names.append(String(decoding: bytes[at + 24..<at + 24 + length], as: UTF8.self))
        at += (24 + length + 7) & ~7
      }
    }
  }
}

/// A volume in memory: directories of names, files of bytes.
private final class MemoryVolume: TvmmFolderVolume {
  struct File {
    var mode: UInt32
    var bytes: [UInt8] = []
    var children: [[UInt8]: UInt64] = [:]
    var target: [UInt8] = []
  }
  var files: [UInt64: File] = [1: File(mode: 0o040755)]
  var nextFile: UInt64 = 2
  /// Holds given out and not yet released, by the object that is one.
  var held: [UInt64: UInt64] = [:]
  var nextObject: UInt64 = 100
  var openHandles: [UInt64: UInt64] = [:]
  let root: UInt64 = 1

  private func file(_ object: UInt64) -> UInt64? { object == 1 ? 1 : held[object] }
  private func attributes(of file: UInt64) -> TvmmFolderAttributes {
    var a = TvmmFolderAttributes()
    a.inode = file
    a.mode = files[file]!.mode
    a.size = UInt64(files[file]!.bytes.count)
    return a
  }
  private func entry(_ file: UInt64) -> TvmmFolderEntry {
    let object = nextObject
    nextObject += 1
    held[object] = file
    return TvmmFolderEntry(
      object: object, identity: TvmmFolderIdentity(device: 1, inode: file),
      attributes: attributes(of: file))
  }
  private func add(_ parent: UInt64, _ name: [UInt8], _ made: File)
    -> Result<TvmmFolderEntry, TvmmFolderError>
  {
    guard let directory = file(parent), files[directory]!.mode & 0o170000 == 0o040000 else {
      return .failure(.notDirectory)
    }
    guard files[directory]!.children[name] == nil else { return .failure(.exists) }
    let number = nextFile
    nextFile += 1
    files[number] = made
    files[directory]!.children[name] = number
    return .success(entry(number))
  }

  func attributes(_ object: UInt64) -> Result<TvmmFolderAttributes, TvmmFolderError> {
    guard let file = file(object) else { return .failure(.badHandle) }
    return .success(attributes(of: file))
  }
  func lookup(_ parent: UInt64, _ name: [UInt8]) -> Result<TvmmFolderEntry, TvmmFolderError> {
    guard let directory = file(parent), let found = files[directory]?.children[name] else {
      return .failure(.noEntry)
    }
    return .success(entry(found))
  }
  func release(_ object: UInt64) { held[object] = nil }
  func change(_ object: UInt64, handle: UInt64?, _ change: TvmmFolderChange)
    -> Result<TvmmFolderAttributes, TvmmFolderError>
  {
    guard let file = file(object) else { return .failure(.badHandle) }
    if let size = change.size {
      var bytes = files[file]!.bytes
      bytes = Array(bytes.prefix(Int(size))) + [UInt8](repeating: 0, count: max(0, Int(size) - bytes.count))
      files[file]!.bytes = bytes
    }
    if let mode = change.mode { files[file]!.mode = files[file]!.mode & 0o170000 | mode }
    return .success(attributes(of: file))
  }
  func readLink(_ object: UInt64) -> Result<[UInt8], TvmmFolderError> {
    guard let file = file(object), files[file]!.mode & 0o170000 == 0o120000 else {
      return .failure(.invalid)
    }
    return .success(files[file]!.target)
  }
  func makeDirectory(_ parent: UInt64, _ name: [UInt8], mode: UInt32)
    -> Result<TvmmFolderEntry, TvmmFolderError>
  { add(parent, name, File(mode: 0o040000 | mode)) }
  func makeLink(_ parent: UInt64, _ name: [UInt8], target: [UInt8])
    -> Result<TvmmFolderEntry, TvmmFolderError>
  { add(parent, name, File(mode: 0o120777, target: target)) }
  func makeNode(_ parent: UInt64, _ name: [UInt8], kind: TvmmFolderNodeKind, mode: UInt32)
    -> Result<TvmmFolderEntry, TvmmFolderError>
  { add(parent, name, File(mode: (kind == .regular ? 0o100000 : 0o010000) | mode)) }
  func create(
    _ parent: UInt64, _ name: [UInt8], mode: UInt32, access: TvmmFolderAccess, exclusive: Bool
  ) -> Result<(entry: TvmmFolderEntry, handle: UInt64), TvmmFolderError> {
    switch add(parent, name, File(mode: 0o100000 | mode)) {
    case .failure(let error): return .failure(error)
    case .success(let entry):
      let handle = nextObject
      nextObject += 1
      openHandles[handle] = entry.identity.inode
      return .success((entry, handle))
    }
  }
  func remove(_ parent: UInt64, _ name: [UInt8], directory: Bool) -> TvmmFolderError? {
    guard let holder = file(parent), files[holder]?.children[name] != nil else { return .noEntry }
    files[holder]!.children[name] = nil
    return nil
  }
  func rename(_ parent: UInt64, _ name: [UInt8], to newParent: UInt64, _ newName: [UInt8], flags: UInt32)
    -> TvmmFolderError?
  {
    guard let from = file(parent), let to = file(newParent),
      let moved = files[from]?.children[name]
    else { return .noEntry }
    files[from]!.children[name] = nil
    files[to]!.children[newName] = moved
    return nil
  }
  func link(_ object: UInt64, into parent: UInt64, _ name: [UInt8])
    -> Result<TvmmFolderEntry, TvmmFolderError>
  {
    guard let linked = file(object), let directory = file(parent) else { return .failure(.noEntry) }
    files[directory]!.children[name] = linked
    return .success(entry(linked))
  }
  func open(_ object: UInt64, access: TvmmFolderAccess) -> Result<UInt64, TvmmFolderError> {
    guard let file = file(object) else { return .failure(.badHandle) }
    if access.truncate { files[file]!.bytes = [] }
    let handle = nextObject
    nextObject += 1
    openHandles[handle] = file
    return .success(handle)
  }
  func openDirectory(_ object: UInt64) -> Result<UInt64, TvmmFolderError> {
    open(object, access: TvmmFolderAccess(read: true, write: false, truncate: false))
  }
  func close(_ handle: UInt64) { openHandles[handle] = nil }
  func read(_ handle: UInt64, offset: UInt64, count: Int) -> Result<[UInt8], TvmmFolderError> {
    guard let file = openHandles[handle] else { return .failure(.badHandle) }
    return .success(Array(files[file]!.bytes.dropFirst(Int(offset)).prefix(count)))
  }
  func write(_ handle: UInt64, offset: UInt64, _ bytes: ArraySlice<UInt8>)
    -> Result<Int, TvmmFolderError>
  {
    guard let file = openHandles[handle] else { return .failure(.badHandle) }
    var held = files[file]!.bytes
    if held.count < Int(offset) + bytes.count {
      held += [UInt8](repeating: 0, count: Int(offset) + bytes.count - held.count)
    }
    held.replaceSubrange(Int(offset)..<Int(offset) + bytes.count, with: bytes)
    files[file]!.bytes = held
    return .success(bytes.count)
  }
  func synchronize(_ handle: UInt64, dataOnly: Bool) -> TvmmFolderError? { nil }
  func allocate(_ handle: UInt64, mode: UInt32, offset: UInt64, length: UInt64) -> TvmmFolderError? {
    .notImplemented
  }
  func seek(_ handle: UInt64, offset: UInt64, origin: UInt32) -> Result<UInt64, TvmmFolderError> {
    .failure(.notImplemented)
  }
  func readDirectory(_ handle: UInt64, offset: UInt64, bytes: Int)
    -> Result<[TvmmFolderDirectoryEntry], TvmmFolderError>
  {
    guard let file = openHandles[handle] else { return .failure(.badHandle) }
    let names = files[file]!.children.keys.sorted { $0.lexicographicallyPrecedes($1) }
    var entries: [TvmmFolderDirectoryEntry] = []
    var used = 0
    for (index, name) in names.enumerated().dropFirst(Int(offset)) {
      used += (24 + name.count + 7) & ~7
      if used > bytes { break }
      entries.append(
        TvmmFolderDirectoryEntry(
          name: name, inode: files[file]!.children[name]!, type: 8, next: UInt64(index + 1)))
    }
    return .success(entries)
  }
  func statistics(_ object: UInt64) -> Result<TvmmFolderStatistics, TvmmFolderError> {
    .success(TvmmFolderStatistics())
  }
}

private func memoryFolder(_ grant: TvmmFolderGrant = TvmmFolderGrant())
  -> (FolderClient, MemoryVolume)
{
  let volume = MemoryVolume()
  return (FolderClient(service: TvmmFolderService(volume: volume, grant: grant)), volume)
}

/// A file found twice is one node, held as many times as it was found, and
/// let go by the volume only when the guest has forgotten every finding.
@Test func folderNodeIsHeldUntilEveryLookupIsForgotten() throws {
  let (client, volume) = memoryFolder()
  let made = try #require(client.create("a"))
  #expect(client.release(made.node, made.handle) == .reply([]))
  let again = try #require(client.lookup("a"))
  #expect(again.node == made.node)
  // A second name of the same file is the same node too.
  #expect(client.entry(client.call(13, FolderClient.longs([made.node]) + FolderClient.name("b")))?.node == made.node)
  #expect(volume.held.count == 1 && client.service.nodeCount == 1)

  client.forget(made.node, 2)
  #expect(client.service.nodeCount == 1)
  #expect(client.call(3, node: made.node, [UInt8](repeating: 0, count: 16)) != .error(2))
  client.forget(made.node, 1)
  #expect(client.service.nodeCount == 0 && volume.held.isEmpty)
  // The node number now names nothing, and is not given to another file.
  #expect(client.call(3, node: made.node, [UInt8](repeating: 0, count: 16)) == .error(2))
  #expect(try #require(client.lookup("a")).node != made.node)

  // Forgetting in a batch, with a count the message does not hold, lets go
  // of what the message names and nothing else.
  let other = try #require(client.lookup("b"))
  _ = client.call(42, FolderClient.words([1000, 0]) + FolderClient.longs([other.node, 2]))
  #expect(client.service.nodeCount == 0 && volume.held.isEmpty)
}

/// A name is one component beneath a node the guest holds: nothing else
/// reaches the volume.
@Test func folderNamesAreSingleComponents() throws {
  let (client, volume) = memoryFolder()
  let directory = try #require(client.makeDirectory("d"))
  for bad in ["..", ".", "", "a/b", "/", "../x", "d/.."] {
    #expect(client.call(1, node: directory, FolderClient.name(bad)) == .error(22), "\(bad)")
    #expect(client.call(9, node: directory, FolderClient.words([0o755, 0]) + FolderClient.name(bad)) == .error(22))
    #expect(client.call(10, node: directory, FolderClient.name(bad)) == .error(22))
    #expect(
      client.call(12, node: directory, FolderClient.longs([1]) + FolderClient.name("x") + FolderClient.name(bad))
        == .error(22))
  }
  // A name with no end, two names where one belongs, and a name longer
  // than a name can be.
  #expect(client.call(1, node: directory, Array("x".utf8)) == .error(22))
  #expect(client.call(1, node: directory, FolderClient.name("x") + FolderClient.name("y")) == .error(22))
  #expect(client.call(1, node: directory, FolderClient.name(String(repeating: "n", count: 256))) == .error(36))
  // A node the guest was never given names nothing.
  #expect(client.call(1, node: 99, FolderClient.name("x")) == .error(2))
  #expect(volume.files.count == 2)
}

/// A grant to read changes nothing, by any request.
@Test func readOnlyFolderRefusesEveryChange() throws {
  let (writer, volume) = memoryFolder()
  let made = try #require(writer.create("kept"))
  #expect(writer.write(made.node, made.handle, at: 0, [1, 2, 3]) != .error(30))
  var grant = TvmmFolderGrant()
  grant.writable = false
  let client = FolderClient(service: TvmmFolderService(volume: volume, grant: grant))
  let before = volume.files.mapValues(\.bytes)
  let found = try #require(client.lookup("kept"))
  let name = FolderClient.name("n")
  let changes: [(UInt32, [UInt8])] = [
    (4, FolderClient.words([8, 0]) + [UInt8](repeating: 0, count: 80)),
    (6, name + name), (8, FolderClient.words([0o100644, 0, 0, 0]) + name),
    (9, FolderClient.words([0o755, 0]) + name), (10, FolderClient.name("kept")),
    (11, FolderClient.name("kept")), (12, FolderClient.longs([1]) + FolderClient.name("kept") + name),
    (45, FolderClient.longs([1, 0]) + FolderClient.name("kept") + name),
    (13, FolderClient.longs([found.node]) + name),
    (35, FolderClient.words([2, 0o644, 0, 0]) + name),
  ]
  for (opcode, payload) in changes {
    #expect(client.call(opcode, node: opcode == 4 ? found.node : 1, payload) == .error(30), "\(opcode)")
  }
  // Opening to write or to truncate is a change; opening to read is not.
  for flags: UInt32 in [1, 2, 0o1000] {
    #expect(client.call(14, node: found.node, FolderClient.words([flags, 0])) == .error(30))
  }
  let handle = try #require(client.open(found.node))
  #expect(client.read(found.node, handle, at: 0, 16) == .reply([1, 2, 3]))
  #expect(client.write(found.node, handle, at: 0, [9]) == .error(9))
  #expect(volume.files.mapValues(\.bytes) == before)
}

/// What the guest can hold is bounded, and a refusal at the bound leaves
/// nothing held; ending the session lets go of everything.
@Test func folderTablesAreBoundedAndEmptiedWithTheSession() throws {
  var grant = TvmmFolderGrant()
  grant.nodeLimit = 4
  grant.handleLimit = 2
  let (client, volume) = memoryFolder(grant)
  var nodes: [UInt64] = []
  for index in 0..<4 {
    let made = try #require(client.create("f\(index)"))
    #expect(client.release(made.node, made.handle) == .reply([]))
    nodes.append(made.node)
  }
  #expect(client.call(9, FolderClient.words([0o755, 0]) + FolderClient.name("d")) == .error(23))
  #expect(client.call(35, FolderClient.words([2, 0o644, 0, 0]) + FolderClient.name("f4")) == .error(23))
  #expect(volume.held.count == 4 && volume.openHandles.isEmpty && volume.files.count == 5)
  let first = try #require(client.open(nodes[0]))
  _ = try #require(client.open(nodes[1]))
  #expect(client.call(14, node: nodes[2], FolderClient.words([0, 0])) == .error(23))
  #expect(volume.openHandles.count == 2)
  // A handle is of its own kind and is closed once.
  #expect(client.release(nodes[0], first, directory: true) == .error(9))
  #expect(client.release(nodes[0], first) == .reply([]))
  #expect(client.release(nodes[0], first) == .error(9))
  #expect(client.read(nodes[0], first, at: 0, 8) == .error(9))

  #expect(client.call(38) == .reply([]))
  #expect(volume.held.isEmpty && volume.openHandles.isEmpty)
  let left = (client.service.nodeCount, client.service.handleCount)
  #expect(left == (0, 0))
  #expect(client.call(3, node: nodes[0], [UInt8](repeating: 0, count: 16)) == .error(2))
  let found = client.lookup("f0")
  #expect(found != nil)
}

/// The guest sees the grant's owner on every file and cannot name another;
/// a reply that does not fit the room the guest gave changes nothing.
@Test func folderOwnerIsTheGrantsAndShortRoomChangesNothing() throws {
  var grant = TvmmFolderGrant()
  grant.owner = 1000
  grant.group = 100
  let (client, volume) = memoryFolder(grant)
  let made = try #require(client.create("a"))
  guard case .reply(let bytes) = client.call(3, node: made.node, [UInt8](repeating: 0, count: 16))
  else {
    Issue.record("no attributes")
    return
  }
  #expect(client.order.load32(bytes, 16 + 68) == 1000 && client.order.load32(bytes, 16 + 72) == 100)
  func chown(_ owner: UInt32, _ group: UInt32) -> FuseHostAnswer {
    var payload = FolderClient.words([6, 0]) + [UInt8](repeating: 0, count: 80)
    payload.replaceSubrange(76..<84, with: FolderClient.words([owner, group]))
    return client.call(4, node: made.node, payload)
  }
  #expect(chown(0, 100) == .error(1) && chown(1000, 0) == .error(1))
  if case .error = chown(1000, 100) { Issue.record("the owner it has was refused") }

  let files = volume.files.count
  #expect(client.call(9, FolderClient.words([0o755, 0]) + FolderClient.name("d"), room: 100) == .error(22))
  #expect(client.call(35, FolderClient.words([2, 0o644, 0, 0]) + FolderClient.name("c"), room: 130) == .error(22))
  #expect(volume.files.count == files && volume.openHandles.count == 1)
  // A write that says it holds more than it does is not written.
  var short = FolderClient.longs([made.handle, 0]) + FolderClient.words([8, 0]) + FolderClient.longs([0])
  short += FolderClient.words([0, 0]) + [1, 2, 3]
  #expect(client.call(16, node: made.node, short) == .error(22))
  #expect(volume.files.values.allSatisfy { $0.bytes.isEmpty })
  // A device file would name a device of the host's.
  #expect(client.call(8, FolderClient.words([0o020644, 0x0801, 0, 0]) + FolderClient.name("dev")) == .error(1))
}

/// A directory is read whole whatever room each reply has.
@Test func folderDirectoryIsReadWholeInBoundedReplies() throws {
  let (client, _) = memoryFolder()
  let directory = try #require(client.makeDirectory("d"))
  var expected: [String] = []
  for index in 0..<500 {
    let name = "entry-\(index)-" + String(repeating: "x", count: index % 40)
    let made = try #require(client.create(name, in: directory))
    #expect(client.release(made.node, made.handle) == .reply([]))
    expected.append(name)
  }
  #expect(client.names(directory, room: 512) == expected.sorted())
  #expect(client.names(directory, room: 65536) == expected.sorted())
  // Room for less than one entry of any name is refused, not answered
  // with an end the directory has not reached.
  let handle = try #require(client.open(directory, directory: true))
  #expect(client.read(directory, handle, at: 0, 64, directory: true) == .error(22))
}

/// A request costs the same whatever the guest holds: with two hundred
/// thousand files found and four thousand open, finding, opening, reading
/// and forgetting one takes what it takes with a handful.
@Test func folderRequestCostDoesNotGrowWithWhatTheGuestHolds() throws {
  func round(_ client: FolderClient, _ directory: UInt64, _ rounds: Int) throws -> Duration {
    let start = ContinuousClock.now
    for index in 0..<rounds {
      let found = try #require(client.lookup("probe", in: directory))
      let handle = try #require(client.open(found.node))
      #expect(client.read(found.node, handle, at: UInt64(index % 64), 64) != .error(9))
      #expect(client.release(found.node, handle) == .reply([]))
      client.forget(found.node)
    }
    return ContinuousClock.now - start
  }
  func folder(files: Int, open: Int) throws -> (FolderClient, UInt64) {
    var grant = TvmmFolderGrant()
    grant.nodeLimit = files + 16
    grant.handleLimit = open + 16
    let (client, _) = memoryFolder(grant)
    let directory = try #require(client.makeDirectory("d"))
    for index in 0..<files {
      let made = try #require(client.create("f\(index)", in: directory))
      if index >= open { #expect(client.release(made.node, made.handle) == .reply([])) }
    }
    let probe = try #require(client.create("probe", in: directory))
    #expect(client.write(probe.node, probe.handle, at: 0, [UInt8](repeating: 7, count: 256)) != .error(9))
    #expect(client.release(probe.node, probe.handle) == .reply([]))
    client.forget(probe.node)
    return (client, directory)
  }
  let (small, smallDirectory) = try folder(files: 16, open: 4)
  let (large, largeDirectory) = try folder(files: 200_000, open: 4_000)
  #expect(large.service.nodeCount == 200_001 && large.service.handleCount == 4_000)
  _ = try round(small, smallDirectory, 2_000)
  _ = try round(large, largeDirectory, 2_000)
  let few = try round(small, smallDirectory, 20_000)
  let many = try round(large, largeDirectory, 20_000)
  print("folder service: 20000 find/open/read/release/forget rounds: \(few) holding 17 files, \(many) holding 200001")
  #expect(many < few * 4 + .milliseconds(50))
  #expect(many < .seconds(5))
}

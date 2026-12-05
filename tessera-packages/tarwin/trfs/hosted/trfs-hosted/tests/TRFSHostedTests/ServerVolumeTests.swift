#if os(macOS)
import Darwin
#else
import Glibc
#endif
import TRFS
import TarwinDevice
import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS
import XCTest

@testable import TarwinHostFolder

/// The kernel's side of a server volume in one process: the server runs
/// when the kernel waits for it, and reaches a stage only through a share
/// the kernel granted and has not revoked.
final class FolderLink: FsServerLink, ReadOnlyShares {
  var server: HostFolderServer?
  let input: UnsafeMutableRawBufferPointer, output: UnsafeMutableRawBufferPointer
  var watch: UnsafeMutableRawBufferPointer?
  var granted: [UInt64: FsShare] = [:]
  var refused = 0, grants = 0, revokes = 0, notified = 0
  /// Server-originated watch deliveries: overflow rescan count and events.
  var overflows = 0
  var watchEvents = 0
  /// The server's process ends after this many more requests.
  var dieAfter = Int.max
  /// What the server answers instead of the folder's bytes, once.
  var forge: ((UnsafeMutableRawBufferPointer) -> Void)?

  init(input: UnsafeMutableRawBufferPointer, output: UnsafeMutableRawBufferPointer) {
    self.input = input
    self.output = output
  }
  func grant(_ share: FsShare) -> Bool {
    guard dieAfter > 0 else { return false }
    grants += 1
    granted[share.id] = share
    return true
  }
  func revoke(input: UInt64, output: UInt64) -> Bool {
    revokes += 1
    granted[input] = nil
    granted[output] = nil
    return true
  }
  func notify() { notified += 1 }
  func watchOverflow() { overflows += 1 }
  func watchEvent(
    mask: UInt16, object: UInt64, node: UInt64, cookie: UInt16, name: UnsafeBufferPointer<UInt8>
  ) { watchEvents += 1 }
  func wait() -> Bool {
    guard dieAfter > 0, server != nil else { return false }
    dieAfter -= 1
    var me = self
    switch server!.step(shares: &me, signalSpace: {}, signalReply: {}) {
    case .replied, .waitRequest, .waitReply:
      if let forge {
        forge(output)
        self.forge = nil
      }
      return true
    case .stopped: return false
    }
  }
  func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? {
    guard let s = granted[share], !s.writable, s.length == length else {
      refused += 1
      return nil
    }
    return Array(UnsafeRawBufferPointer(rebasing: input[0..<Int(length)]))
  }
  func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
    guard let s = granted[share], s.writable, s.length == capacity, bytes.count <= capacity else {
      refused += 1
      return false
    }
    let buffer: UnsafeMutableRawBufferPointer
    switch share {
    case 2: buffer = output
    case 3:
      guard let watch else {
        refused += 1
        return false
      }
      buffer = watch
    default:
      refused += 1
      return false
    }
    for (index, byte) in bytes.enumerated() { buffer[index] = byte }
    return true
  }
}

/// A granted folder mounted as a server volume.
final class FolderMount {
  let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
  let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 80)
  let walk = UnsafeMutableRawBufferPointer.allocate(
    byteCount: TrfsWalkStorage.byteCount, alignment: 8)
  let input: UnsafeMutableRawBufferPointer, output: UnsafeMutableRawBufferPointer
  let link: FolderLink

  init(stage: Int = 8192) {
    input = .allocate(byteCount: stage, alignment: 8)
    output = .allocate(byteCount: stage, alignment: 8)
    link = FolderLink(input: input, output: output)
  }
  deinit {
    raw.deallocate()
    slots.deallocate()
    walk.deallocate()
    input.deallocate()
    output.deallocate()
    watchBuffer?.deallocate()
  }
  /// The dedicated watch stage's backing, allocated when a mount
  /// subscribes to server-originated events (ST-078).
  var watchBuffer: UnsafeMutableRawBufferPointer?

  func mount(_ path: String, readOnly: Bool = false, watchStage: Bool = false)
    -> ServerVolume<FolderLink>
  {
    let m = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    slots.initialize(repeating: FsPendingSlot())
    let session = FsRingSession(
      volume: 9, epoch: 17, slots: slots, requests: m.endpoint(completion: false, producer: true)!,
      replies: m.endpoint(completion: true, producer: false)!)!
    link.server = HostFolderServer(
      volume: HostFolderVolume(path: path, readOnly: readOnly)!, epoch: 17,
      requests: m.endpoint(completion: false, producer: false)!,
      replies: m.endpoint(completion: true, producer: true)!)!
    var watch: FsStage?
    if watchStage {
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
      watchBuffer = bytes
      link.watch = bytes
      watch = FsStage(id: 3, backing: 42, offset: 0, bytes: bytes)
    }
    return ServerVolume(
      session: session, root: 1, link: link,
      input: FsStage(id: 1, backing: 40, offset: 0, bytes: input)!,
      output: FsStage(id: 2, backing: 41, offset: 0, bytes: output)!,
      walk: TrfsWalkStorage(bytes: walk)!, watch: watch)!
  }
}

private func nanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

extension ServerVolume {
  mutating func find(_ path: String, from: UInt64? = nil, follow: Bool = true)
    -> MountedLookupResult
  {
    Array(path.utf8).withUnsafeBytes { lookup(from: from ?? root, relative: $0, followLinks: follow) }
  }
  mutating func node(_ path: String) -> UInt64? {
    if case .found(let node) = find(path) { return node.node }
    return nil
  }
  mutating func make(_ parent: UInt64, _ name: String, directory: Bool = false)
    -> Result<UInt64, ServerVolumeError>
  {
    Array(name.utf8).withUnsafeBytes { create(in: parent, name: $0, directory: directory) }
  }
  mutating func put(_ node: UInt64, _ offset: UInt64, _ bytes: [UInt8])
    -> Result<Int, ServerVolumeError>
  {
    bytes.withUnsafeBytes { write(node, at: offset, from: $0) }
  }
  mutating func hardLink(_ node: UInt64, _ directory: UInt64, _ name: String)
    -> ServerVolumeError?
  {
    Array(name.utf8).withUnsafeBytes { link(node, into: directory, name: $0) }
  }
  mutating func get(_ node: UInt64, _ offset: UInt64, _ count: Int) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0xEE, count: count)
    let done = bytes.withUnsafeMutableBytes { read(node, at: offset, into: $0) }
    guard case .success(let n) = done else { return nil }
    return Array(bytes[..<n])
  }
  mutating func names(_ directory: UInt64) -> [String]? {
    var found: [String] = []
    var index: UInt64 = 0
    while true {
      switch entry(of: directory, at: index) {
      case .failure: return nil
      case .success(nil): return found.sorted()
      case .success(let entry?): found.append(String(decoding: entry.name, as: UTF8.self))
      }
      index += 1
    }
  }
}

final class ServerVolumeTests: XCTestCase {
  var dir = "", outside = ""
  var mount: FolderMount!

  override func setUp() {
    dir = tempDir()
    outside = tempDir()
    mkdir(dir + "/docs", 0o755)
    writeFile(dir + "/docs/a.txt", "alpha")
    writeFile(outside + "/secret", "nope")
    symlink("a.txt", dir + "/docs/inside")
    symlink(outside + "/secret", dir + "/docs/link")
    mount = FolderMount()
  }
  override func tearDown() {
    mount = nil
    removeTree(dir)
    removeTree(outside)
  }

  func testAFolderIsReadThroughTheVolume() throws {
    var volume = mount.mount(dir)
    guard case .found(let file) = volume.find("docs/a.txt") else { return XCTFail() }
    XCTAssertEqual(file.type, .file)
    XCTAssertEqual(file.size, 5)
    XCTAssertEqual(volume.get(file.node, 0, 64), Array("alpha".utf8))
    XCTAssertEqual(volume.get(file.node, 2, 2), Array("ph".utf8))
    XCTAssertEqual(volume.get(file.node, 5, 8), [])
    XCTAssertEqual(try volume.attributes(of: file.node).get(), file)
    let docs = try XCTUnwrap(volume.node("docs"))
    XCTAssertEqual(volume.names(docs), ["a.txt", "inside", "link"])
    XCTAssertEqual(volume.find("docs/none"), .notFound)
    XCTAssertEqual(volume.node("docs/inside"), file.node, "a link inside the volume is followed")
    guard case .found(let link) = volume.find("docs/inside", follow: false) else {
      return XCTFail()
    }
    XCTAssertEqual(link.type, .symlink)
    XCTAssertEqual(volume.find("docs/link"), .escape, "a link out of the volume is refused")
    XCTAssertEqual(volume.find("../x"), .invalid, "a name that climbs out is not a name")
    let stat = try volume.statistics().get()
    XCTAssertGreaterThan(stat.blockBytes, 0)
    XCTAssertEqual(mount.link.refused, 0)
    XCTAssertFalse(volume.lost)
  }

  func testChangesMadeThroughTheVolumeAreInTheFolder() throws {
    var volume = mount.mount(dir)
    let docs = try XCTUnwrap(volume.node("docs"))
    let made = try volume.make(docs, "new.txt").get()
    XCTAssertEqual(volume.node("docs/new.txt"), made)
    XCTAssertEqual(volume.make(docs, "new.txt"), .failure(.status(.exists)))
    XCTAssertEqual(try volume.put(made, 0, Array("hello world".utf8)).get(), 11)
    XCTAssertEqual(readFile(dir + "/docs/new.txt"), "hello world")
    XCTAssertEqual(try volume.put(made, 6, Array("there".utf8)).get(), 5)
    XCTAssertEqual(try volume.put(made, .max, Array("!".utf8)).get(), 1)
    XCTAssertEqual(readFile(dir + "/docs/new.txt"), "hello there!")
    XCTAssertNil(volume.resize(made, to: 5))
    XCTAssertEqual(try volume.attributes(of: made).get().size, 5)
    XCTAssertEqual(volume.get(made, 0, 64), Array("hello".utf8))
    XCTAssertNil(volume.sync(made))

    let sub = try volume.make(docs, "sub", directory: true).get()
    XCTAssertEqual(try volume.attributes(of: sub).get().type, .directory)
    let renamed: ServerVolumeError? = Array("new.txt".utf8).withUnsafeBytes { old in
      Array("moved".utf8).withUnsafeBytes { new in
        volume.rename(from: docs, name: old, to: sub, newName: new)
      }
    }
    XCTAssertNil(renamed)
    XCTAssertEqual(readFile(dir + "/docs/sub/moved"), "hello")
    XCTAssertNil(readFile(dir + "/docs/new.txt"))
    XCTAssertEqual(volume.names(sub), ["moved"])
    let busy = Array("sub".utf8).withUnsafeBytes { volume.remove(from: docs, name: $0) }
    XCTAssertEqual(busy, .status(.notEmpty))
    XCTAssertNil(Array("moved".utf8).withUnsafeBytes { volume.remove(from: sub, name: $0) })
    XCTAssertNil(Array("sub".utf8).withUnsafeBytes { volume.remove(from: docs, name: $0) })
    XCTAssertEqual(volume.find("docs/sub"), .notFound)
    XCTAssertEqual(mount.link.refused, 0)
  }

  func testHardLinksCrossTheServerRing() throws {
    var volume = mount.mount(dir)
    let docs = try XCTUnwrap(volume.node("docs"))
    guard case .found(let file) = volume.find("docs/a.txt") else { return XCTFail() }
    XCTAssertNil(volume.hardLink(file.node, docs, "copy.txt"))
    let copy = try XCTUnwrap(volume.node("docs/copy.txt"))
    XCTAssertEqual(try volume.put(copy, 0, Array("ALPHA".utf8)).get(), 5)
    XCTAssertEqual(volume.get(file.node, 0, 8), Array("ALPHA".utf8))
    XCTAssertEqual(volume.hardLink(file.node, docs, "copy.txt"), .status(.exists))
    XCTAssertEqual(volume.hardLink(docs, docs, "dircopy"), .status(.invalid))
    XCTAssertEqual(volume.hardLink(file.node, docs, "bad/name"), .invalid)
    XCTAssertEqual(readFile(dir + "/docs/copy.txt"), "ALPHA")
    XCTAssertEqual(mount.link.refused, 0)
    XCTAssertFalse(volume.lost)
  }

  /// A hard-link create/remove cycle is the same two requests and bounded
  /// staging however much the volume already holds.
  func testHardLinkCostDoesNotGrowWithTheFolderOrItsHistory() throws {
    var volume = mount.mount(dir)
    guard case .found(let file) = volume.find("docs/a.txt") else { return XCTFail() }
    func removeBenchLink() -> ServerVolumeError? {
      Array("benchlink".utf8).withUnsafeBytes { volume.remove(from: volume.root, name: $0) }
    }
    XCTAssertNil(volume.hardLink(file.node, volume.root, "benchlink"))
    XCTAssertNil(removeBenchLink())
    func round(_ count: Int) -> (time: UInt64, requests: UInt64) {
      let before = volume.requests
      let start = nanoseconds()
      for _ in 0..<count {
        if volume.hardLink(file.node, volume.root, "benchlink") != nil
          || removeBenchLink() != nil
        {
          XCTFail("the measured hard-link cycle failed")
          return (0, 0)
        }
      }
      let spent = nanoseconds() - start
      return (spent / UInt64(count), volume.requests - before)
    }
    let early = round(400)
    for index in 0..<2_000 { _ = try volume.make(volume.root, "linkfill\(index)").get() }
    for _ in 0..<2_000 { _ = volume.find("docs/a.txt") }
    let late = round(400)
    print(
      "server volume hard-link cycle: \(early.time) ns early, \(late.time) ns after 2000 files "
        + "and 2000 calls, \(late.requests / 400) requests each")
    XCTAssertEqual(late.requests, early.requests)
    XCTAssertEqual(late.requests, 800, "one link and one remove request per cycle")
    XCTAssertEqual(mount.link.refused, 0)
  }

  func testFileDataLargerThanTheStagesMovesWhole() throws {
    var volume = mount.mount(dir)
    let made = try volume.make(volume.root, "big").get()
    var bytes = [UInt8](repeating: 0, count: 100_003)
    for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ index >> 8) }
    XCTAssertEqual(try volume.put(made, 0, bytes).get(), bytes.count)
    XCTAssertEqual(volume.get(made, 0, bytes.count + 50), bytes)
    XCTAssertEqual(volume.get(made, 70_001, 9_000), Array(bytes[70_001..<79_001]))
    XCTAssertEqual(mount.link.refused, 0)
  }

  func testAServerNeverGetsAPathOrABadName() throws {
    var volume = mount.mount(dir)
    for name in ["", "a/b", "a\u{0}b", String(repeating: "n", count: 256)] {
      XCTAssertEqual(volume.make(volume.root, name), .failure(.invalid), name)
      XCTAssertEqual(
        Array(name.utf8).withUnsafeBytes { volume.remove(from: volume.root, name: $0) }, .invalid)
    }
    XCTAssertEqual(volume.requests, 0, "nothing was sent")
    XCTAssertFalse(volume.lost)
  }

  func testTheServerHoldsAStageOnlyWhileARequestIsOutstanding() throws {
    var volume = mount.mount(dir)
    let made = try volume.make(volume.root, "f").get()
    _ = try volume.put(made, 0, Array("secret bytes".utf8)).get()
    XCTAssertTrue(mount.link.granted.isEmpty, "every share was withdrawn")
    XCTAssertTrue(mount.input.prefix(12).allSatisfy { $0 == 0 },
      "written bytes do not stay in the stage")
    _ = volume.find("docs/a.txt")
    XCTAssertTrue(mount.link.granted.isEmpty)
    XCTAssertGreaterThan(mount.link.revokes, 0)
  }

  func testAReadOnlyGrantRefusesChanges() throws {
    var volume = mount.mount(dir, readOnly: true)
    let file = try XCTUnwrap(volume.node("docs/a.txt"))
    XCTAssertEqual(volume.put(file, 0, [1]), .failure(.status(.readOnly)))
    XCTAssertEqual(volume.make(volume.root, "x"), .failure(.status(.readOnly)))
    XCTAssertEqual(volume.resize(file, to: 0), .status(.readOnly))
    XCTAssertEqual(readFile(dir + "/docs/a.txt"), "alpha")
    XCTAssertFalse(volume.lost, "a refusal is an answer, not a failure of the server")
  }

  func testAServerThatGoesAwayEndsTheVolume() throws {
    var volume = mount.mount(dir)
    let file = try XCTUnwrap(volume.node("docs/a.txt"))
    mount.link.dieAfter = 0
    XCTAssertNil(volume.get(file, 0, 5))
    XCTAssertTrue(volume.lost)
    XCTAssertTrue(mount.link.granted.isEmpty, "its access to the stages ended")
    mount.link.dieAfter = .max
    XCTAssertEqual(volume.find("docs"), .unmounted, "the volume does not come back")
    XCTAssertEqual(volume.make(volume.root, "x"), .failure(.unmounted))
    XCTAssertNil(readFile(dir + "/x"))
  }

  func testAnAnswerTheProtocolDoesNotAllowIsNotUsed() throws {
    var volume = mount.mount(dir)
    let file = try XCTUnwrap(volume.node("docs/a.txt"))
    // The server answers attributes of another node than the one asked.
    mount.link.forge = { output in output[0] ^= 0x40 }
    XCTAssertEqual(volume.attributes(of: file), .failure(.damaged))
    // Damage ends the volume for good: an answer the protocol does not
    // allow means the server cannot be trusted, so the second scenario
    // runs on a fresh mount rather than the damaged one.
    XCTAssertEqual(volume.attributes(of: file), .failure(.unmounted))
    let remounted = FolderMount()
    var second = remounted.mount(dir)
    remounted.link.forge = { output in for index in 0..<8 { output[index] = 0 } }
    XCTAssertEqual(second.make(second.root, "zero"), .failure(.damaged))
    XCTAssertEqual(second.make(second.root, "zero"), .failure(.unmounted))
  }

  /// A call costs the same whatever the folder holds and however many
  /// calls came before: one request, one reply, bounded staging.
  func testCallCostDoesNotGrowWithTheFolderOrItsHistory() throws {
    var volume = mount.mount(dir)
    let made = try volume.make(volume.root, "bench").get()
    _ = try volume.put(made, 0, [UInt8](repeating: 7, count: 4096)).get()
    func round(_ count: Int) -> (time: UInt64, requests: UInt64) {
      let before = volume.requests
      let start = nanoseconds()
      for index in 0..<count {
        _ = volume.get(made, UInt64(index & 1023), 512)
        _ = volume.find("docs/a.txt")
      }
      let spent = nanoseconds() - start
      return (spent / UInt64(count), volume.requests - before)
    }
    let early = round(2_000)
    for index in 0..<2_000 { _ = try volume.make(volume.root, "fill\(index)").get() }
    for _ in 0..<20_000 { _ = volume.get(made, 0, 16) }
    let late = round(2_000)
    print(
      "server volume: read+lookup \(early.time) ns early, \(late.time) ns after 2000 files "
        + "and 20000 calls, \(late.requests / 2_000) requests each")
    XCTAssertEqual(late.requests, early.requests, "the same requests, whatever came before")
    XCTAssertLessThan(late.time, early.time * 6 + 20_000)
    XCTAssertEqual(mount.link.refused, 0)
  }
}

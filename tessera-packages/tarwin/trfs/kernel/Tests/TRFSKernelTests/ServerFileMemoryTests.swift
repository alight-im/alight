import TRFS
import TRFSKernel
import TarwinABI
import TarwinFsWire
import TarwinMM
import TarwinObject
import TarwinSyscall
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func nanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Memory objects over the files of a file-system server's volume (Tarwin
/// section 20.5): the kernel caches their data as it caches a TRFS file's,
/// with the pages read from and written back to the server.
final class ServerFileMemoryTests: XCTestCase {
  private func words(_ values: [UInt64]) -> [UInt8] {
    values.flatMap { value in (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
  }
  private func pattern(_ seed: UInt8, _ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }
  }
  private func open(_ c: inout Caller, _ root: UInt64, _ name: String, mode: UInt64 = 3)
    -> UInt64
  {
    let at = c.put(name, at: 0)
    let node = c.submit(
      TarwinCall.nodeLookup, [root, at, UInt64(name.utf8.count), TarwinRights.same])
    XCTAssertEqual(node.error, 0)
    let opened = c.submit(TarwinCall.fileOpen, [node.result0, mode])
    XCTAssertEqual(opened.error, 0)
    return opened.result0
  }
  private func write(_ c: inout Caller, _ file: UInt64, _ bytes: [UInt8], at offset: UInt64)
    -> Completion
  {
    let data = c.put(bytes, at: 4096)
    let list = c.put(words([data, UInt64(bytes.count)]), at: 2048)
    return c.submit(TarwinCall.fileWrite, [file, offset, list, 1])
  }
  private func read(_ c: inout Caller, _ file: UInt64, _ count: Int, at offset: UInt64) -> [UInt8]
  {
    let list = c.put(words([c.address(4096), UInt64(count)]), at: 2048)
    let done = c.submit(TarwinCall.fileRead, [file, offset, list, 1])
    XCTAssertEqual(done.error, 0)
    return c.bytes(at: 4096, Int(done.result0))
  }
  private func served(_ host: CallHost, _ name: String, _ bytes: [UInt8]) -> (MemoryServer, UInt64)
  {
    let server = host.serve()
    let id = server.add(1, name)
    server.nodes[id]!.bytes = bytes
    return (server, id)
  }
  private func event(mask: UInt16, object: UInt64, node: UInt64, name: [UInt8] = []) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 280)
    let produced = bytes.withUnsafeMutableBufferPointer { output in
      name.withUnsafeBufferPointer { name in
        FsWatchEvent.encode(into: output, mask: mask, node: node, object: object, cookie: 0, name: name)
      }
    }
    guard let produced else { return [] }
    return Array(bytes[..<produced])
  }
  private func pump(_ c: inout Caller, _ root: UInt64) {
    XCTAssertEqual(c.submit(TarwinCall.nodeInfo, [root, c.address(8192), 128]).error, 0)
  }
  private func armWatch(_ c: inout Caller, _ root: UInt64) {
    XCTAssertEqual(c.call(TarwinCall.nodeWatch, [root, UInt64(TrfsWatchMask.modified)]).status, 0)
    pump(&c, root)
  }

  func testAMappingShowsTheServersFileAndItsTailIsZero() {
    let host = CallHost(userBytes: 1 << 17)
    let contents = pattern(3, 9000)
    let (server, _) = served(host, "image", contents)
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = open(&c, c.serverRoot(), "image")
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertEqual(mapping.size, 9000)
    XCTAssertEqual(mapper.read(mapping, page: 0), Array(contents[0..<4096]))
    XCTAssertEqual(mapper.read(mapping, page: 1), Array(contents[4096..<8192]))
    XCTAssertEqual(
      mapper.read(mapping, page: 2), Array(contents[8192...]) + [UInt8](repeating: 0, count: 12288 - 9000))
    let asked = server.seen.count
    XCTAssertEqual(mapper.read(mapping, page: 1), Array(contents[4096..<8192]))
    XCTAssertEqual(server.seen.count, asked, "a cached page does not ask the server again")
    mapper.unmap(mapping)
    XCTAssertEqual(host.links?.refused, 0)
  }

  func testMemoryCallBackingSharesAServerVersionAndReleaseWritesBack() {
    let host = CallHost(userBytes: 1 << 17)
    let (server, id) = served(host, "backing", pattern(12, 8192))
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = open(&c, c.serverRoot(), "backing")
    let header = c.header(of: handle)
    let first = host.context().acquireFileBacking(header)!
    let second = host.context().acquireFileBacking(header)!
    XCTAssertEqual(first, second)
    XCTAssertEqual(first.size, 8192)
    let direct = mapper.map(header)!
    XCTAssertEqual(first.object, direct.id)
    XCTAssertTrue(mapper.writeBacking(first, page: 1, at: 19, [0x39]))
    XCTAssertTrue(host.context().flushFileBacking(first.object, pager: &mapper.pager))
    XCTAssertEqual(server.nodes[id]!.bytes[4096 + 19], 0x39)
    XCTAssertTrue(mapper.writeBacking(first, page: 0, at: 4, [0x42]))
    host.context().releaseFileBacking(first, pager: &mapper.pager)
    XCTAssertEqual(server.nodes[id]!.bytes[4], 0x42)
    host.context().releaseFileBacking(second, pager: &mapper.pager)
    mapper.unmap(direct)
  }

  func testAServerFileCallWhoseMappedWritebackFailsDoesNotRunStale() {
    let host = CallHost(userBytes: 1 << 17)
    let (server, id) = served(host, "settled", pattern(5, 8192))
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = open(&c, c.serverRoot(), "settled")
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertTrue(mapper.write(mapping, page: 0, at: 12, [0x77]))

    mapper.writebackWorks = false
    let readList = c.put(words([c.address(4096), 1]), at: 2048)
    let staleRead = c.submit(TarwinCall.fileRead, [handle, 12, readList, 1])
    XCTAssertEqual(staleRead.error, 70)
    XCTAssertEqual(staleRead.result0, 0)
    XCTAssertEqual(write(&c, handle, [0x31], at: 4096).error, 70)

    mapper.writebackWorks = true
    XCTAssertEqual(read(&c, handle, 1, at: 12), [0x77])
    XCTAssertEqual(server.nodes[id]!.bytes[12], 0x77)
    XCTAssertEqual(write(&c, handle, [0x31], at: 4096).error, 0)
    XCTAssertEqual(server.nodes[id]!.bytes[4096], 0x31)
    mapper.unmap(mapping)
  }

  func testMappingsOfAnUnchangedServerFileShareOneVersion() {
    let host = CallHost(userBytes: 1 << 17)
    let (server, _) = served(host, "image", pattern(9, 5000))
    var c = Caller(host)
    let mapper = Mapper(host)
    let root = c.serverRoot()
    let first = open(&c, root, "image", mode: 1)
    let second = open(&c, root, "image", mode: 1)
    let a = mapper.map(c.header(of: first))!
    let b = mapper.map(c.header(of: second))!
    XCTAssertEqual(a.id, b.id)
    XCTAssertNotNil(mapper.read(a, page: 0))
    let asked = server.seen.count
    XCTAssertEqual(mapper.read(b, page: 0), Array(pattern(9, 5000)[0..<4096]))
    XCTAssertEqual(server.seen.count, asked)
    XCTAssertFalse(mapper.write(a, page: 0, at: 0, [1]), "a File opened for reading")
    mapper.unmap(a)
    mapper.unmap(b)
  }

  func testAFileCallEndsTheVersionForNewMappings() {
    let host = CallHost(userBytes: 1 << 17)
    let (_, _) = served(host, "image", pattern(1, 6000))
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = open(&c, c.serverRoot(), "image")
    let old = mapper.map(c.header(of: handle))!
    XCTAssertEqual(mapper.read(old, page: 0), Array(pattern(1, 6000)[0..<4096]))
    XCTAssertEqual(write(&c, handle, pattern(77, 7000), at: 0).result0, 7000)
    let new = mapper.map(c.header(of: handle))!
    XCTAssertNotEqual(new.id, old.id)
    XCTAssertEqual(new.size, 7000)
    XCTAssertEqual(mapper.read(new, page: 0), Array(pattern(77, 7000)[0..<4096]))
    XCTAssertEqual(
      mapper.read(old, page: 0), Array(pattern(1, 6000)[0..<4096]),
      "a page the old mapping holds keeps its contents")
    XCTAssertEqual(old.size, 6000)
    mapper.unmap(old)
    mapper.unmap(new)
  }

  func testWhatAMappingWritesReachesTheServerAndFileCallsSeeIt() {
    let host = CallHost(userBytes: 1 << 17)
    let contents = pattern(5, 9000)
    let (server, id) = served(host, "image", contents)
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = open(&c, c.serverRoot(), "image")
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertTrue(mapper.write(mapping, page: 1, at: 10, Array("mapped".utf8)))
    XCTAssertTrue(mapper.write(mapping, page: 2, at: 900, [0xaa, 0xbb]), "beyond the file's end")
    // A File call sees what mappings wrote: they are flushed first.
    XCTAssertEqual(read(&c, handle, 6, at: 4106), Array("mapped".utf8))
    XCTAssertGreaterThan(mapper.flushes, 0)
    var expected = contents
    expected.replaceSubrange(4106..<4112, with: Array("mapped".utf8))
    XCTAssertEqual(server.nodes[id]!.bytes, expected, "a mapping never makes the file longer")
    XCTAssertEqual(host.links?.refused, 0)
    mapper.unmap(mapping)
  }

  func testSyncWritesMappedChangesToTheServer() {
    let host = CallHost(userBytes: 1 << 17)
    let (server, id) = served(host, "image", pattern(5, 4096))
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = open(&c, c.serverRoot(), "image")
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertTrue(mapper.write(mapping, page: 0, at: 0, [9, 8, 7]))
    XCTAssertEqual(Array(server.nodes[id]!.bytes[0..<3]), Array(pattern(5, 3)))
    XCTAssertEqual(c.submit(TarwinCall.fileSync, [handle, 0]).error, 0)
    XCTAssertEqual(Array(server.nodes[id]!.bytes[0..<3]), [9, 8, 7])
    XCTAssertEqual(server.syncs, 1)
    mapper.unmap(mapping)
  }

  func testAServerFileIsNotCutBelowAMappingAndMayGrowUnderOne() {
    let host = CallHost(userBytes: 1 << 17)
    let (server, id) = served(host, "image", pattern(5, 9000))
    var c = Caller(host)
    let mapper = Mapper(host)
    let root = c.serverRoot()
    let handle = open(&c, root, "image")
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [handle, 100]).error, 22, "Busy")
    let at = c.put("image", at: 0)
    let node = c.submit(TarwinCall.nodeLookup, [root, at, 5, TarwinRights.same])
    XCTAssertEqual(
      c.submit(TarwinCall.fileOpen, [node.result0, TrfsOpenMode.write | TrfsOpenMode.truncate])
        .error, 22)
    XCTAssertEqual(server.nodes[id]!.bytes.count, 9000)
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [handle, 20_000]).error, 0)
    XCTAssertEqual(server.nodes[id]!.bytes.count, 20_000)
    mapper.unmap(mapping)
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [handle, 100]).error, 0)
    XCTAssertEqual(server.nodes[id]!.bytes.count, 100)
  }

  func testAServerThatGoesAwayFailsFaultsAndMapsNothingNew() {
    let host = CallHost(userBytes: 1 << 17)
    let (server, _) = served(host, "image", pattern(5, 9000))
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = open(&c, c.serverRoot(), "image")
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertNotNil(mapper.read(mapping, page: 0))
    server.gone = true
    XCTAssertNil(mapper.read(mapping, page: 1), "the page cannot be read: the fault fails")
    XCTAssertNotNil(mapper.read(mapping, page: 0), "a cached page stays")
    XCTAssertNil(mapper.map(c.header(of: handle)))
    mapper.unmap(mapping)
  }

  /// An exact server-originated modification is memory-coherence evidence,
  /// not only a Watch event: a new mapping gets a new version while the
  /// mapping that already exists keeps the contents it was made of.
  func testExactOutsideModificationEndsTheVersionForNewMappings() {
    let host = CallHost(userBytes: 1 << 17)
    let oldBytes = pattern(21, 5000)
    let (server, id) = served(host, "image", oldBytes)
    var c = Caller(host)
    let mapper = Mapper(host)
    let root = c.serverRoot()
    let handle = open(&c, root, "image")
    armWatch(&c, root)
    let old = mapper.map(c.header(of: handle))!
    XCTAssertEqual(mapper.read(old, page: 0), Array(oldBytes[0..<4096]))

    var newBytes = oldBytes
    newBytes[0] ^= 0xff
    server.nodes[id]!.bytes = newBytes
    server.eventPayloads.append(event(mask: FsWatchEventMask.modified, object: id, node: id))
    pump(&c, root)

    let new = mapper.map(c.header(of: handle))!
    XCTAssertNotEqual(new.id, old.id)
    XCTAssertEqual(mapper.read(new, page: 0), Array(newBytes[0..<4096]))
    XCTAssertEqual(mapper.read(old, page: 0), Array(oldBytes[0..<4096]))
    mapper.unmap(old)
    mapper.unmap(new)
  }

  /// The same memory-coherence invalidation runs when the composition's
  /// watch pump services the completed subscription directly, without an
  /// ordinary file operation passing through the mount.
  func testPumpPollEndsTheVersionOfExactlyTheServerModifiedFile() throws {
    let host = CallHost(userBytes: 1 << 17)
    let oldBytes = pattern(31, 5000)
    let (server, id) = served(host, "image", oldBytes)
    var c = Caller(host)
    let mapper = Mapper(host)
    let root = c.serverRoot()
    let handle = open(&c, root, "image")
    armWatch(&c, root)
    let old = mapper.map(c.header(of: handle))!
    XCTAssertEqual(mapper.read(old, page: 0), Array(oldBytes[0..<4096]))

    var newBytes = oldBytes
    newBytes[2] ^= 0xff
    server.nodes[id]!.bytes = newBytes
    server.eventPayloads.append(event(mask: FsWatchEventMask.modified, object: id, node: id))
    XCTAssertEqual(try XCTUnwrap(host.serverLink).wait(), true)
    XCTAssertEqual(
      host.context().pollServerWatch(volume: MemoryServer.volume, mount: MemoryServer.epoch),
      .completed)

    let new = mapper.map(c.header(of: handle))!
    XCTAssertNotEqual(new.id, old.id)
    XCTAssertEqual(mapper.read(new, page: 0), Array(newBytes[0..<4096]))
    XCTAssertEqual(mapper.read(old, page: 0), Array(oldBytes[0..<4096]))
    mapper.unmap(old)
    mapper.unmap(new)
  }

  /// A namespace-only server event does not discard byte coherence: there is
  /// no evidence that the file or its size changed.
  func testOutsideNamespaceEventKeepsTheUnchangedFileVersion() {
    let host = CallHost(userBytes: 1 << 17)
    let (server, _) = served(host, "image", pattern(22, 5000))
    var c = Caller(host)
    let mapper = Mapper(host)
    let root = c.serverRoot()
    let handle = open(&c, root, "image")
    armWatch(&c, root)
    let old = mapper.map(c.header(of: handle))!
    XCTAssertNotNil(mapper.read(old, page: 0))

    server.eventPayloads.append(
      event(mask: FsWatchEventMask.created, object: 1, node: 99, name: Array("outside".utf8)))
    pump(&c, root)

    let again = mapper.map(c.header(of: handle))!
    XCTAssertEqual(again.id, old.id)
    mapper.unmap(old)
    mapper.unmap(again)
  }

  /// Overflow means the server no longer knows which object changed. The
  /// mount crosses a constant-time memory-coherence generation rather than
  /// scanning the memory table or continuing to share potentially stale
  /// versions with new mappings.
  func testOutsideOverflowStartsANewMemoryCoherenceGeneration() {
    let host = CallHost(userBytes: 1 << 17)
    let oldBytes = pattern(23, 5000)
    let (server, id) = served(host, "image", oldBytes)
    var c = Caller(host)
    let mapper = Mapper(host)
    let root = c.serverRoot()
    let handle = open(&c, root, "image")
    armWatch(&c, root)
    let old = mapper.map(c.header(of: handle))!
    XCTAssertNotNil(mapper.read(old, page: 0))
    XCTAssertEqual(host.served?.volume.memoryEpoch, 0)

    var newBytes = oldBytes
    newBytes[1] ^= 0xff
    server.nodes[id]!.bytes = newBytes
    var overflow = [UInt8](repeating: 0, count: 24)
    XCTAssertEqual(
      overflow.withUnsafeMutableBufferPointer { FsWatchEvent.encodeOverflow(into: $0) }, 24)
    server.eventPayloads.append(overflow)
    pump(&c, root)

    XCTAssertEqual(host.served?.volume.memoryEpoch, 1)
    let new = mapper.map(c.header(of: handle))!
    XCTAssertNotEqual(new.id, old.id)
    XCTAssertEqual(mapper.read(new, page: 0), Array(newBytes[0..<4096]))
    XCTAssertEqual(mapper.read(old, page: 0), Array(oldBytes[0..<4096]))
    mapper.unmap(old)
    mapper.unmap(new)
  }

  /// A fault costs one server read of one page whatever the file's size, the
  /// volume's population or the faults before it; a cached page costs none.
  func testFaultsOnAServerFileDoNotSlowWithItsSizeOrHistory() {
    let host = CallHost(objects: 64, handles: 64, userBytes: 1 << 17)
    let pages = 2048
    let (server, _) = served(host, "big", pattern(11, pages * 4096))
    var c = Caller(host)
    let mapper = Mapper(host, pages: 64)
    let handle = open(&c, c.serverRoot(), "big")
    let mapping = mapper.map(c.header(of: handle))!
    func round(_ from: Int, _ count: Int) -> (time: UInt64, requests: Int) {
      let before = server.seen.count
      let start = nanoseconds()
      for index in from..<(from + count) {
        XCTAssertTrue(
          mapper.write(mapping, page: UInt64(index), at: index & 4095, [UInt8(index & 255)]))
        // The memory manager writes changed pages back as the cache fills.
        if index % 32 == 31 { XCTAssertTrue(mapper.pager.flush(object: mapping.id)) }
      }
      return ((nanoseconds() - start) / UInt64(count), server.seen.count - before)
    }
    let early = round(0, 256)
    for index in 0..<20_000 { server.add(1, "fill\(index)") }
    for index in 256..<1_700 { XCTAssertNotNil(mapper.read(mapping, page: UInt64(index))) }
    server.seen.removeAll(keepingCapacity: true)
    let late = round(1_728, 256)
    print(
      "server file memory: fault+write-back \(early.time) ns a page early, \(late.time) ns "
        + "after 20000 more files and 1444 more faults, "
        + "\(Double(late.requests) / 256) requests a page")
    XCTAssertEqual(late.requests, early.requests)
    XCTAssertLessThan(late.time, early.time * 6 + 20_000)
    XCTAssertEqual(server.nodes[server.node("big")!]!.bytes[1_728 * 4096 + 1_728], UInt8(1_728 & 255))
    mapper.unmap(mapping)
  }
}

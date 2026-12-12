import TRFS
import TRFSKernel
import TarwinABI
import TarwinFsWire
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

/// Node, File and Watch calls on a file-system server's volume (Tarwin
/// section 20.5): the same calls, handles and completions as on a TRFS
/// volume, with the server asked over its ring pair.
final class ServerVolumeCallTests: XCTestCase {
  private func create(
    _ c: inout Caller, _ directory: UInt64, _ name: String, directory isDirectory: Bool = false,
    options: UInt64 = 0, rights: UInt64 = KernelFileSpace.nodeMaximumRights
  ) -> Completion {
    let at = c.put(name, at: 0)
    return c.submit(
      TarwinCall.nodeCreate,
      [directory, at, UInt64(name.utf8.count), isDirectory ? 1 : 0, options, rights])
  }
  private func lookup(
    _ c: inout Caller, _ base: UInt64, _ path: String, rights: UInt64 = TarwinRights.same
  ) -> Completion {
    let at = c.put(path, at: 0)
    return c.submit(TarwinCall.nodeLookup, [base, at, UInt64(path.utf8.count), rights])
  }
  private func open(_ c: inout Caller, _ node: UInt64, mode: UInt64) -> Completion {
    c.submit(TarwinCall.fileOpen, [node, mode])
  }
  /// The status a call is refused with before anything is submitted.
  private func refusal(_ c: inout Caller, _ number: UInt64, _ arguments: [UInt64]) -> UInt64 {
    c.call(number, arguments + [c.port, 1]).status
  }
  private var denied: UInt64 { syscallStatus(4, 1) }
  private func words(_ values: [UInt64]) -> [UInt8] {
    values.flatMap { value in (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
  }
  private func write(_ c: inout Caller, _ file: UInt64, _ bytes: [UInt8], at offset: UInt64)
    -> Completion
  {
    let data = c.put(bytes, at: 4096)
    let list = c.put(words([data, UInt64(bytes.count)]), at: 2048)
    return c.submit(TarwinCall.fileWrite, [file, offset, list, 1])
  }
  private func read(_ c: inout Caller, _ file: UInt64, _ count: Int, at offset: UInt64)
    -> (Completion, [UInt8])
  {
    let list = c.put(words([c.address(4096), UInt64(count)]), at: 2048)
    let done = c.submit(TarwinCall.fileRead, [file, offset, list, 1])
    return (done, c.bytes(at: 4096, Int(done.result0)))
  }
  private func delete(_ c: inout Caller, _ directory: UInt64, _ name: String, flags: UInt64 = 0)
    -> Completion
  {
    let at = c.put(name, at: 0)
    return c.submit(TarwinCall.nodeDelete, [directory, at, UInt64(name.utf8.count), flags])
  }
  private func rename(
    _ c: inout Caller, _ from: UInt64, _ old: String, _ to: UInt64, _ new: String,
    flags: UInt64 = 0
  ) -> Completion {
    let a = c.put(old, at: 0), b = c.put(new, at: 512)
    return c.submit(
      TarwinCall.nodeRename,
      [from, a, UInt64(old.utf8.count), to, b, UInt64(new.utf8.count), flags])
  }
  /// The names a directory lists, read `room` bytes at a time.
  private func names(_ c: inout Caller, _ directory: UInt64, room: Int = 4096) -> [String]? {
    var found: [String] = []
    var cursor: UInt64 = 0
    repeat {
      let done = c.submit(
        TarwinCall.nodeList, [directory, cursor, c.address(8192), UInt64(room)])
      guard done.error == 0 else { return nil }
      var at = 0
      while at < Int(done.result0) {
        let size = Int(c.host.user.loadUnaligned(fromByteOffset: 8192 + at, as: UInt16.self))
        let count = Int(c.host.user.loadUnaligned(fromByteOffset: 8192 + at + 4, as: UInt16.self))
        found.append(String(decoding: c.bytes(at: 8192 + at + 32, count), as: UTF8.self))
        at += size
      }
      cursor = done.result1
    } while cursor != 0
    return found
  }
  private func size(_ c: inout Caller, _ node: UInt64) -> (kind: UInt32, size: UInt64)? {
    let done = c.submit(TarwinCall.nodeInfo, [node, c.address(8192), 128])
    guard done.error == 0 else { return nil }
    return (
      c.host.user.loadUnaligned(fromByteOffset: 8192, as: UInt32.self),
      c.host.user.loadUnaligned(fromByteOffset: 8200, as: UInt64.self)
    )
  }
  /// Run one ordinary server operation. Server-originated watch completions
  /// are served while that operation waits; there is no server thread.
  private func pump(_ c: inout Caller, _ root: UInt64) {
    XCTAssertEqual(c.submit(TarwinCall.nodeInfo, [root, c.address(8192), 128]).error, 0)
  }
  private func serverWatchEvent(
    mask: UInt16, object: UInt64, node: UInt64, name: String
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 280)
    let produced = bytes.withUnsafeMutableBufferPointer { output in
      Array(name.utf8).withUnsafeBufferPointer { name in
        FsWatchEvent.encode(into: output, mask: mask, node: node, object: object, cookie: 0, name: name)
      }
    }
    guard let produced else { return [] }
    return Array(bytes[..<produced])
  }
  private func watchFacts(_ c: inout Caller, _ watch: UInt64)
    -> [(mask: UInt16, name: String, node: UInt64)]
  {
    let done = c.call(TarwinCall.watchRead, [watch, c.address(8192), 2048])
    guard done.status == 0 else { return [] }
    var result: [(UInt16, String, UInt64)] = []
    var at = 8192
    while at < 8192 + Int(done.first) {
      let count = Int(c.host.user.loadUnaligned(fromByteOffset: at + 4, as: UInt16.self))
      result.append(
        (
          c.host.user.loadUnaligned(fromByteOffset: at + 2, as: UInt16.self),
          String(decoding: c.bytes(at: at + 16, count), as: UTF8.self),
          c.host.user.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self)
        ))
      at += Int(c.host.user.loadUnaligned(fromByteOffset: at, as: UInt16.self))
    }
    return result
  }

  func testAServerVolumeIsReachedByTheSameCalls() throws {
    let host = CallHost()
    let server = host.serve()
    let docs = server.add(1, "docs", .directory)
    server.add(docs, "note", bytes: "hello from the server")
    server.add(docs, "second")
    var c = Caller(host)
    let root = c.serverRoot()
    XCTAssertNotEqual(root, 0)

    let note = lookup(&c, root, "docs/note")
    XCTAssertEqual(note.error, 0)
    let info = try XCTUnwrap(size(&c, note.result0))
    XCTAssertEqual(info.kind, 0)
    XCTAssertEqual(info.size, 21)
    XCTAssertEqual(lookup(&c, root, "docs/none").error, 20)
    let folder = lookup(&c, root, "docs")
    XCTAssertEqual(try XCTUnwrap(size(&c, folder.result0)).kind, 1)
    XCTAssertEqual(names(&c, folder.result0), ["note", "second"])
    XCTAssertEqual(names(&c, folder.result0, room: 40), ["note", "second"], "one entry a call")

    let file = open(&c, note.result0, mode: TrfsOpenMode.read)
    XCTAssertEqual(file.error, 0)
    let (done, bytes) = read(&c, file.result0, 64, at: 6)
    XCTAssertEqual(done.error, 0)
    XCTAssertEqual(String(decoding: bytes, as: UTF8.self), "from the server")
    // UInt64.max is not a read append sentinel: it is the ordinary EOF
    // position and reaches the server as one valid wire request.
    let readsBeforeEOF = server.seen.filter { $0.op == .read }.count
    let (eofDone, eofBytes) = read(&c, file.result0, 1, at: .max)
    XCTAssertEqual(eofDone.error, 0)
    XCTAssertEqual(eofDone.result0, 0)
    XCTAssertEqual(eofBytes, [])
    let eofReads = server.seen.filter { $0.op == .read }
    XCTAssertEqual(eofReads.count, readsBeforeEOF + 1)
    XCTAssertEqual(eofReads.last?.offset, UInt64.max)
    // Two bytes there would need a byte position outside the u64 space. That
    // range is invalid before another wire request, not a longer EOF read.
    let readsBeforeInvalid = server.seen.filter { $0.op == .read }.count
    let (invalidDone, _) = read(&c, file.result0, 2, at: .max)
    XCTAssertEqual(invalidDone.error, 1)
    XCTAssertEqual(server.seen.filter { $0.op == .read }.count, readsBeforeInvalid)
    let list = c.put(words([c.address(4096), 1]), at: 2048)
    XCTAssertEqual(
      refusal(&c, TarwinCall.fileWrite, [file.result0, 0, list, 1]), denied,
      "opened for reading only")
    XCTAssertEqual(host.links?.refused, 0)
  }

  /// EOF is the only short read. When a server answers an I/O failure after
  /// an earlier transfer-sized piece, the File call completes with that
  /// failure; the already copied prefix must not be reshaped into EOF.
  func testAServerReadErrorAfterAPieceIsNotShortEOF() throws {
    let host = CallHost()
    let server = host.serve()
    server.add(1, "long", bytes: String(repeating: "x", count: 9000))
    var c = Caller(host)
    let root = c.serverRoot()
    let node = lookup(&c, root, "long")
    let file = open(&c, node.result0, mode: TrfsOpenMode.read)
    XCTAssertEqual(file.error, 0)

    server.readsBeforeFailure = 1
    let (done, _) = read(&c, file.result0, 9000, at: 0)
    XCTAssertEqual(done.error, 70)
    XCTAssertEqual(done.result0, 0)

    // The memory-object form is a separate kernel transfer loop but carries
    // the same completion rule.
    server.readsBeforeFailure = nil
    let header = host.memory(bytes: 9000)
    let memory = c.install(header, rights: TarwinRights.read | TarwinRights.write)
    server.readsBeforeFailure = 1
    let memoryDone = c.submit(TarwinCall.fileReadMemory, [file.result0, 0, memory, 0, 9000])
    XCTAssertEqual(memoryDone.error, 70)
    XCTAssertEqual(memoryDone.result0, 0)
  }

  func testAServerAppendIsOneAtomicRequestOrNothing() throws {
    let host = CallHost()
    let server = host.serve()
    server.add(1, "note", bytes: "base")
    var c = Caller(host)
    let root = c.serverRoot()
    let note = lookup(&c, root, "note")
    let file = open(&c, note.result0, mode: TrfsOpenMode.read | TrfsOpenMode.write)
    XCTAssertEqual(file.error, 0)

    // The mount's stage and bounce are 8 KiB. A scatter write one byte
    // longer cannot be one server append, so it fails before the server is
    // asked rather than publishing a prefix.
    let oversized = [UInt8](repeating: 0x61, count: 8193)
    let refused = write(&c, file.result0, oversized, at: .max)
    XCTAssertEqual(refused.error, 6)
    XCTAssertEqual(refused.result0, 0)
    XCTAssertEqual(server.text("note"), "base")
    XCTAssertEqual(server.seen.filter { $0.op == .write }.count, 0)

    // Within the mount's atomic capacity the whole scatter list is gathered
    // first and reaches the server as one append request, in list order.
    let firstBytes = [UInt8](repeating: 0x62, count: 5000)
    let secondBytes = [UInt8](repeating: 0x63, count: 2000)
    let first = c.put(firstBytes, at: 4096)
    let second = c.put(secondBytes, at: 12288)
    let list = c.put(words([first, 5000, second, 2000]), at: 2048)
    let written = c.submit(TarwinCall.fileWrite, [file.result0, UInt64.max, list, 2])
    XCTAssertEqual(written.error, 0)
    XCTAssertEqual(written.result0, 7000)
    let writes = server.seen.filter { $0.op == .write }
    XCTAssertEqual(writes.count, 1)
    XCTAssertEqual(writes[0].offset, UInt64.max)
    XCTAssertEqual(writes[0].inputBytes, 7000)
    XCTAssertEqual(server.text("note"), "base" + String(decoding: firstBytes + secondBytes, as: UTF8.self))

    // The memory-object form follows the same contract: too long fails
    // before a request, and a carried write is one append request.
    let header = host.memory(bytes: 8193)
    let memory = c.install(header, rights: TarwinRights.read | TarwinRights.write)
    host.memories[header.pointee.koid]!.initializeMemory(as: UInt8.self, repeating: 0x64)
    let refusedMemory = c.submit(
      TarwinCall.fileWriteMemory, [file.result0, UInt64.max, memory, 0, 8193])
    XCTAssertEqual(refusedMemory.error, 6)
    XCTAssertEqual(refusedMemory.result0, 0)
    XCTAssertEqual(server.seen.filter { $0.op == .write }.count, 1)
    let memoryWritten = c.submit(
      TarwinCall.fileWriteMemory, [file.result0, UInt64.max, memory, 0, 7000])
    XCTAssertEqual(memoryWritten.error, 0)
    XCTAssertEqual(memoryWritten.result0, 7000)
    let allWrites = server.seen.filter { $0.op == .write }
    XCTAssertEqual(allWrites.count, 2)
    XCTAssertEqual(allWrites[1].offset, UInt64.max)
    XCTAssertEqual(allWrites[1].inputBytes, 7000)
    XCTAssertEqual(
      server.text("note").map { String($0.suffix(7000)) }, String(repeating: "d", count: 7000))
  }

  /// A scatter write is one system call with one shape. Another thread may
  /// rewrite the caller's list while an early request is at the server, but
  /// validation and every later request still use the kernel's copied list.
  func testAServerWriteUsesOneCopiedScatterList() throws {
    let host = CallHost()
    let server = host.serve()
    server.add(1, "note")
    var c = Caller(host)
    let root = c.serverRoot()
    let note = lookup(&c, root, "note")
    let file = open(&c, note.result0, mode: TrfsOpenMode.read | TrfsOpenMode.write)
    XCTAssertEqual(file.error, 0)

    let firstBytes = [UInt8](repeating: 0x61, count: 5000)
    let secondBytes = [UInt8](repeating: 0x62, count: 4000)
    let first = c.put(firstBytes, at: 4096)
    let second = c.put(secondBytes, at: 12288)
    let list = c.put(words([first, 5000, second, 4000]), at: 2048)
    var interfered = false
    server.writeHook = { request in
      guard !interfered, request.offset == 0 else { return }
      interfered = true
      // Make the second entry impossible as user memory now describes it.
      // A use of this changed list would end the write after the first entry.
      for byte in 0..<8 { host.user[2048 + 16 + 8 + byte] = 0xff }
    }
    let written = c.submit(TarwinCall.fileWrite, [file.result0, 0, list, 2])
    XCTAssertTrue(interfered)
    XCTAssertEqual(written.error, 0)
    XCTAssertEqual(written.result0, 9000)
    XCTAssertEqual(
      server.text("note"), String(decoding: firstBytes + secondBytes, as: UTF8.self))
    XCTAssertEqual(server.seen.filter { $0.op == .write }.map { $0.inputBytes }, [5000, 4000])

    // The same Appendix A.3 bound as a TRFS mount: all 1,024 entries fit the
    // pinned copy, including empty entries. Entry 1,025 is outside the call
    // surface and is refused synchronously before the mount or server is asked.
    let pattern: [UInt8] = [3, 1, 4, 1, 5, 9, 2, 6, 5, 3]
    let data = c.put(pattern, at: 61440)
    var entries: [UInt64] = []
    for index in 0..<1024 {
      entries.append(data)
      entries.append(index == 0 ? 10 : index == 1023 ? 1 : 0)
    }
    let widest = c.put(words(entries), at: 40960)
    let widestWrite = c.submit(TarwinCall.fileWrite, [file.result0, 0, widest, 1024])
    XCTAssertEqual(widestWrite.error, 0)
    XCTAssertEqual(widestWrite.result0, 11)
    let writesBefore = server.seen.filter { $0.op == .write }.count
    let refused = c.call(
      TarwinCall.fileWrite, [file.result0, 0, widest, 1025, c.port, c.key + 1])
    XCTAssertEqual(refused.status, syscallStatus(1, 1))
    XCTAssertNil(c.take())
    XCTAssertEqual(server.seen.filter { $0.op == .write }.count, writesBefore)
  }

  func testChangesGoToTheServer() throws {
    let host = CallHost()
    let server = host.serve()
    var c = Caller(host)
    let root = c.serverRoot()
    let made = create(&c, root, "new.txt")
    XCTAssertEqual(made.error, 0)
    XCTAssertEqual(create(&c, root, "new.txt", options: 1).error, 21)
    XCTAssertEqual(create(&c, root, "new.txt", options: 2).error, 0, "the file that is there")
    let file = open(&c, made.result0, mode: TrfsOpenMode.read | TrfsOpenMode.write)
    XCTAssertEqual(write(&c, file.result0, Array("hello world".utf8), at: 0).result0, 11)
    XCTAssertEqual(write(&c, file.result0, Array("!".utf8), at: .max).result0, 1)
    XCTAssertEqual(server.text("new.txt"), "hello world!")
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [file.result0, 5]).error, 0)
    XCTAssertEqual(server.text("new.txt"), "hello")
    XCTAssertEqual(c.submit(TarwinCall.fileSync, [file.result0, 0]).error, 0)
    XCTAssertEqual(server.syncs, 1)
    XCTAssertEqual(c.call(TarwinCall.fileInfo, [file.result0, c.address(8192)]).status, 0)
    XCTAssertEqual(host.user.loadUnaligned(fromByteOffset: 8192, as: UInt64.self), 5)

    let sub = create(&c, root, "sub", directory: true)
    XCTAssertEqual(sub.error, 0)
    let inner = create(&c, sub.result0, "inner", directory: true)
    XCTAssertEqual(inner.error, 0)
    XCTAssertEqual(create(&c, inner.result0, "leaf").error, 0)
    XCTAssertEqual(rename(&c, root, "new.txt", sub.result0, "moved").error, 0)
    XCTAssertEqual(server.text("sub/moved"), "hello")
    XCTAssertNil(server.node("new.txt"))
    XCTAssertEqual(delete(&c, root, "sub").error, 42, "a directory that holds a name")
    XCTAssertEqual(delete(&c, root, "sub", flags: 1).error, 0, "recursive delete empties it bottom up")
    XCTAssertNil(server.node("sub"))
    let kept = create(&c, root, "t")
    let first = open(&c, kept.result0, mode: TrfsOpenMode.write)
    XCTAssertEqual(write(&c, first.result0, Array("abc".utf8), at: 0).result0, 3)
    XCTAssertEqual(
      open(&c, kept.result0, mode: TrfsOpenMode.write | TrfsOpenMode.truncate).error, 0)
    XCTAssertEqual(server.text("t"), "", "opening to truncate empties the file")
    XCTAssertEqual(host.links?.refused, 0)
  }

  func testAHandleAllowsOnAServerVolumeWhatItAllowsOnTrfs() throws {
    let host = CallHost()
    let server = host.serve()
    let docs = server.add(1, "docs", .directory)
    server.add(docs, "note", bytes: "text")
    server.add(docs, "link", .symlink, bytes: "note")
    var c = Caller(host)
    let root = c.serverRoot()
    let reading = TarwinRights.read | TarwinRights.enumerate | TarwinRights.duplicate
    let narrow = lookup(&c, root, "docs", rights: reading)
    XCTAssertEqual(narrow.error, 0)
    let before = server.seen.count
    let name = c.put("note", at: 0)
    XCTAssertEqual(
      refusal(&c, TarwinCall.nodeCreate, [narrow.result0, name, 4, 0, 0, KernelFileSpace.nodeMaximumRights]),
      denied, "no Create")
    XCTAssertEqual(
      refusal(&c, TarwinCall.nodeDelete, [narrow.result0, name, 4, 0]), denied, "no Delete")
    XCTAssertEqual(
      refusal(&c, TarwinCall.nodeRename, [narrow.result0, name, 4, narrow.result0, name, 4, 1]),
      denied)
    XCTAssertEqual(lookup(&c, narrow.result0, "note", rights: TarwinRights.write).error, 4)
    XCTAssertEqual(server.seen.count, before, "the server is not asked what a handle forbids")
    XCTAssertEqual(lookup(&c, narrow.result0, "link").error, 4, "following needs Traverse")
    let note = lookup(&c, narrow.result0, "note")
    XCTAssertEqual(note.error, 0)
    XCTAssertEqual(
      refusal(&c, TarwinCall.fileOpen, [note.result0, TrfsOpenMode.write]), denied)
    XCTAssertEqual(server.text("docs/note"), "text")
    XCTAssertEqual(open(&c, note.result0, mode: TrfsOpenMode.read).error, 0)
    XCTAssertEqual(open(&c, narrow.result0, mode: TrfsOpenMode.read).error, 41)
    XCTAssertEqual(lookup(&c, root, "docs/link").error, 0, "with Traverse the link is followed")
    XCTAssertEqual(lookup(&c, root, "../x").error, 9)
    XCTAssertEqual(delete(&c, root, "docs/note").error, 9, "a name is one component")
    XCTAssertNotNil(server.node("docs/note"))
    // The server learned node numbers and single names only.
    for record in server.seen { XCTAssertLessThanOrEqual(record.inputBytes, 255) }
  }

  func testServerNodeInfoAllocatedBytesNeverWrap() throws {
    let host = CallHost()
    let server = host.serve()
    let exact = server.add(1, "exact")
    let huge = server.add(1, "huge")
    server.nodes[exact]?.reportedSize = UInt64.max - 4095
    server.nodes[huge]?.reportedSize = UInt64.max - 4094
    var c = Caller(host)
    let root = c.serverRoot()

    func allocated(_ name: String) -> (size: UInt64, allocated: UInt64) {
      let node = lookup(&c, root, name)
      XCTAssertEqual(node.error, 0)
      XCTAssertEqual(c.submit(TarwinCall.nodeInfo, [node.result0, c.address(8192), 128]).error, 0)
      return (
        c.host.user.loadUnaligned(fromByteOffset: 8200, as: UInt64.self),
        c.host.user.loadUnaligned(fromByteOffset: 8304, as: UInt64.self)
      )
    }
    let exactInfo = allocated("exact")
    XCTAssertEqual(exactInfo.size, UInt64.max - 4095)
    XCTAssertEqual(exactInfo.allocated, UInt64.max - 4095)
    let hugeInfo = allocated("huge")
    XCTAssertEqual(hugeInfo.size, UInt64.max - 4094)
    XCTAssertEqual(hugeInfo.allocated, UInt64.max, "an unrepresentable allocation ceiling saturates")

    // FileInfo applies the same allocation-unit ceiling to the same server
    // evidence rather than wrapping the size's last representable page.
    let node = lookup(&c, root, "huge")
    let file = open(&c, node.result0, mode: 1)
    XCTAssertEqual(file.error, 0)
    XCTAssertEqual(c.call(TarwinCall.fileInfo, [file.result0, c.address(8192)]).status, 0)
    XCTAssertEqual(c.host.user.loadUnaligned(fromByteOffset: 8192, as: UInt64.self), UInt64.max - 4094)
    XCTAssertEqual(c.host.user.loadUnaligned(fromByteOffset: 8200, as: UInt64.self), UInt64.max)
  }

  func testWatchesOfAServerVolumeSeeChangesMadeThroughTheKernel() throws {
    let host = CallHost()
    host.serve()
    var c = Caller(host)
    let root = c.serverRoot()
    let watch = c.call(TarwinCall.nodeWatch, [root, UInt64(TrfsWatchMask.created)])
    XCTAssertEqual(watch.status, 0)
    XCTAssertEqual(create(&c, root, "seen").error, 0)
    let read = c.call(TarwinCall.watchRead, [watch.first, c.address(8192), 512])
    XCTAssertEqual(read.status, 0)
    XCTAssertGreaterThan(read.first, 0)
    let event = c.bytes(at: 8192, Int(read.first))
    XCTAssertNotNil(
      event.indices.first { event[$0...].starts(with: Array("seen".utf8)) }, "the event names it")
  }

  func testMalformedWatchMasksCannotArmDirectlyOnAServerVolume() throws {
    let host = CallHost()
    host.serve()
    var c = Caller(host)
    let root = c.serverRoot()

    // The watch mask's closed wire space is the object boundary's own fact,
    // before any mount is tried: a malformed direct mask on a server volume
    // is the same synchronous refusal as on a TRFS volume, the server is
    // never asked, and a word with bits above bit 31 cannot trap the
    // narrowing conversion the mount paths make.
    func refused(_ mask: UInt64, line: UInt = #line) {
      let (outcome, handle) = c.namespace.context.watch(node: root, mask: mask)
      XCTAssertEqual(outcome, .invalidArgument, line: line)
      XCTAssertEqual(handle, 0, line: line)
    }
    refused(0)
    refused(UInt64(TrfsWatchMask.recursive))
    refused(0x200)
    refused(1 << 32)
    refused(UInt64(TrfsWatchMask.created) | 1 << 32)
    refused(.max)

    // The exact direct space still arms over the wire and hears the change.
    let (outcome, watch) = c.namespace.context.watch(
      node: root, mask: UInt64(TrfsWatchMask.created))
    XCTAssertNil(outcome)
    XCTAssertNotEqual(watch, 0)
    XCTAssertEqual(create(&c, root, "direct-seen").error, 0)
    let read = c.call(TarwinCall.watchRead, [watch, c.address(8192), 512])
    XCTAssertEqual(read.status, 0)
    XCTAssertGreaterThan(read.first, 0)
    XCTAssertTrue(c.close(watch))
  }

  func testServerExchangeRenameWatchFactsAndSameNameNoop() throws {
    let host = CallHost()
    let server = host.serve()
    let aServer = server.add(1, "a", .directory)
    let bServer = server.add(1, "b", .directory)
    let oneObject = server.add(aServer, "one", bytes: "one")
    let twoObject = server.add(bServer, "two", bytes: "two")
    var c = Caller(host)
    let root = c.serverRoot()
    let a = lookup(&c, root, "a").result0
    let b = lookup(&c, root, "b").result0
    let onA = c.call(TarwinCall.nodeWatch, [a, UInt64(TrfsWatchMask.renamed)])
    let onB = c.call(TarwinCall.nodeWatch, [b, UInt64(TrfsWatchMask.renamed)])
    XCTAssertEqual(onA.status, 0)
    XCTAssertEqual(onB.status, 0)
    XCTAssertTrue(watchFacts(&c, onA.first).isEmpty)
    XCTAssertTrue(watchFacts(&c, onB.first).isEmpty)

    XCTAssertEqual(rename(&c, a, "one", b, "two", flags: 2).error, 0)
    let sourceHalf = watchFacts(&c, onA.first)
    let destinationHalf = watchFacts(&c, onB.first)
    XCTAssertEqual(sourceHalf.map { $0.mask }, [UInt16(TrfsWatchMask.renamed)])
    XCTAssertEqual(destinationHalf.map { $0.mask }, [UInt16(TrfsWatchMask.renamed)])
    XCTAssertEqual(sourceHalf.first?.name, "one")
    XCTAssertEqual(destinationHalf.first?.name, "two")
    XCTAssertEqual(sourceHalf.first?.node, twoObject)
    XCTAssertEqual(destinationHalf.first?.node, oneObject)

    // The same object now owns the name "one" in directory a. Renaming it
    // to that very name is defined as a no-op: the server is not asked to
    // mutate anything and no watcher is told that anything changed.
    let requests = server.seen.filter { $0.op == .rename }.count
    XCTAssertEqual(rename(&c, a, "one", a, "one", flags: 2).error, 0)
    XCTAssertEqual(server.seen.filter { $0.op == .rename }.count, requests)
    XCTAssertTrue(watchFacts(&c, onA.first).isEmpty)
    XCTAssertTrue(watchFacts(&c, onB.first).isEmpty)
  }

  func testServerOriginatedEventsReachTheirWatches() throws {
    let host = CallHost()
    let server = host.serve()
    let docs = server.add(1, "docs", .directory)
    var c = Caller(host)
    let root = c.serverRoot()
    let folder = lookup(&c, root, "docs")
    XCTAssertEqual(folder.error, 0)

    let direct = c.call(TarwinCall.nodeWatch, [folder.result0, UInt64(TrfsWatchMask.created)])
    XCTAssertEqual(direct.status, 0)
    let recursive = c.call(
      TarwinCall.nodeWatch,
      [root, UInt64(TrfsWatchMask.created | TrfsWatchMask.recursive)])
    XCTAssertEqual(recursive.status, 0)
    pump(&c, root)
    XCTAssertEqual(server.seen.filter { $0.op == .watch }.count, 1)
    XCTAssertNotNil(server.pendingWatch, "the server holds the long poll")

    server.eventPayloads.append(
      serverWatchEvent(mask: FsWatchEventMask.created, object: docs, node: 99, name: "outside"))
    pump(&c, root)

    let facts = watchFacts(&c, direct.first)
    XCTAssertEqual(facts.count, 1)
    XCTAssertEqual(facts.first?.mask, UInt16(TrfsWatchMask.created))
    XCTAssertEqual(facts.first?.name, "outside")
    XCTAssertEqual(facts.first?.node, 99)
    XCTAssertEqual(
      c.call(TarwinCall.watchRead, [recursive.first, c.address(8192), 2048]).status,
      syscallStatus(73, 1), "a recursive watch rescans: the wire names no parent chain")
    XCTAssertEqual(
      c.call(TarwinCall.watchRead, [recursive.first, c.address(8192), 2048]).status, 0,
      "the overrun is reported once")

    // An event of the watched directory itself is exact even for a recursive
    // watch; only an event that may be below it causes a rescan.
    server.eventPayloads.append(
      serverWatchEvent(mask: FsWatchEventMask.created, object: 1, node: 101, name: "rooted"))
    pump(&c, root)
    let rootFacts = watchFacts(&c, recursive.first)
    XCTAssertEqual(rootFacts.count, 1)
    XCTAssertEqual(rootFacts.first?.name, "rooted")
    XCTAssertEqual(rootFacts.first?.node, 101)

    pump(&c, root)
    XCTAssertEqual(server.seen.filter { $0.op == .watch }.count, 3, "the subscription is re-armed")
    XCTAssertNotNil(server.pendingWatch)
  }

  /// The kernel integration for a composition's watch pump: after the pump
  /// waits on its copied link outside the mount lock and the server has
  /// completed the long poll, one nonblocking kernel poll delivers the event
  /// without manufacturing an ordinary file operation.
  func testServerOriginatedEventsReachWatchesThroughThePumpPoll() throws {
    let host = CallHost()
    let server = host.serve()
    let docs = server.add(1, "docs", .directory)
    var c = Caller(host)
    let root = c.serverRoot()
    let folder = lookup(&c, root, "docs")
    XCTAssertEqual(folder.error, 0)
    let direct = c.call(TarwinCall.nodeWatch, [folder.result0, UInt64(TrfsWatchMask.created)])
    XCTAssertEqual(direct.status, 0)
    pump(&c, root)
    XCTAssertNotNil(server.pendingWatch)

    server.eventPayloads.append(
      serverWatchEvent(mask: FsWatchEventMask.created, object: docs, node: 117, name: "pumped"))
    XCTAssertEqual(try XCTUnwrap(host.serverLink).wait(), true, "the server completes the long poll")
    let waitsBeforePoll = host.links?.waits
    XCTAssertNil(host.context().pollServerWatch(volume: MemoryServer.volume, mount: 99))
    XCTAssertEqual(
      host.context().pollServerWatch(volume: MemoryServer.volume, mount: MemoryServer.epoch),
      .completed)
    XCTAssertEqual(host.links?.waits, waitsBeforePoll, "the pump poll never waits inside the mount lock")

    let facts = watchFacts(&c, direct.first)
    XCTAssertEqual(facts.count, 1)
    XCTAssertEqual(facts.first?.mask, UInt16(TrfsWatchMask.created))
    XCTAssertEqual(facts.first?.name, "pumped")
    XCTAssertEqual(facts.first?.node, 117)
    XCTAssertEqual(
      host.context().pollServerWatch(volume: MemoryServer.volume, mount: MemoryServer.epoch),
      .waiting, "the subscription was re-armed and has no second completion")
    XCTAssertEqual(try XCTUnwrap(host.serverLink).wait(), true)
    XCTAssertNotNil(server.pendingWatch, "the re-armed request reaches the server")
  }

  func testAServerWatchOverflowMakesEveryWatchOfTheVolumeRescan() throws {
    let host = CallHost()
    let server = host.serve()
    var c = Caller(host)
    let root = c.serverRoot()
    let direct = c.call(TarwinCall.nodeWatch, [root, UInt64(TrfsWatchMask.created)])
    XCTAssertEqual(direct.status, 0)
    let recursive = c.call(
      TarwinCall.nodeWatch,
      [root, UInt64(TrfsWatchMask.created | TrfsWatchMask.recursive)])
    XCTAssertEqual(recursive.status, 0)
    pump(&c, root)

    var overflow = [UInt8](repeating: 0, count: 24)
    XCTAssertEqual(
      overflow.withUnsafeMutableBufferPointer { FsWatchEvent.encodeOverflow(into: $0) }, 24)
    server.eventPayloads.append(overflow)
    pump(&c, root)

    for watch in [direct.first, recursive.first] {
      XCTAssertEqual(
        c.call(TarwinCall.watchRead, [watch, c.address(8192), 2048]).status,
        syscallStatus(73, 1))
      XCTAssertEqual(c.call(TarwinCall.watchRead, [watch, c.address(8192), 2048]).status, 0)
    }
  }

  /// The production watch-routing link the mount is built over
  /// (`KernelServerWatchLink`) forwards the ring pair's operations to the
  /// decorated link unchanged: the server's accesses are granted and
  /// revoked exactly, and the section 27.3 request and completion events
  /// of one lookup reach the observer in order.
  func testTheWatchRoutingLinkForwardsPairOperationsAndRequestEvents() throws {
    let host = CallHost()
    let server = host.serve()
    server.add(1, "present", bytes: "bytes")
    var c = Caller(host)
    let root = c.serverRoot()
    XCTAssertEqual(lookup(&c, root, "present").error, 0)
    let events = host.links?.events ?? []
    guard case .request(let volume, let epoch, _) = events.first,
      case .completion(_, _, _, let status, _) = events.last
    else {
      return XCTFail("the request and its completion did not reach the observer")
    }
    XCTAssertEqual(volume, MemoryServer.volume)
    XCTAssertEqual(epoch, MemoryServer.epoch)
    XCTAssertEqual(status, .ok)
    XCTAssertEqual(host.links?.refused, 0)
    XCTAssertEqual(host.links?.granted.isEmpty, true, "the server kept no access to a stage")
  }

  /// Rename modes over the wire (decision ST-083): no-replace is enforced
  /// by the server, replace displaces a file, and an exchange swaps the
  /// inode identities of two files in one request.
  func testRenameModesOnAServerVolume() throws {
    let host = CallHost()
    let server = host.serve()
    server.add(1, "first", bytes: "one")
    server.add(1, "second", bytes: "two")
    var c = Caller(host)
    let root = c.serverRoot()

    // No-replace onto an existing name fails and nothing changes.
    XCTAssertEqual(rename(&c, root, "first", root, "second", flags: 0).error, 21)
    XCTAssertEqual(server.text("first"), "one")
    XCTAssertEqual(server.text("second"), "two")
    // No-replace onto an absent name moves.
    XCTAssertEqual(rename(&c, root, "first", root, "moved", flags: 0).error, 0)
    XCTAssertEqual(server.text("moved"), "one")
    XCTAssertNil(server.node("first"))
    // Replace displaces the destination file.
    XCTAssertEqual(rename(&c, root, "moved", root, "second", flags: 1).error, 0)
    XCTAssertEqual(server.text("second"), "one")
    XCTAssertNil(server.node("moved"))
    // Exchange swaps the two files under their names in one request.
    server.add(1, "third", bytes: "three")
    let before = server.seen.filter { $0.op == .rename }.count
    XCTAssertEqual(rename(&c, root, "second", root, "third", flags: 2).error, 0)
    XCTAssertEqual(server.text("second"), "three")
    XCTAssertEqual(server.text("third"), "one")
    XCTAssertEqual(
      server.seen.filter { $0.op == .rename }.count, before + 1,
      "one atomic exchange, not two renames")
    XCTAssertEqual(
      server.seen.last { $0.op == .rename }?.offset, 3, "the wire carries the exchange mode")
    // Exchange needs both names to exist.
    XCTAssertEqual(rename(&c, root, "second", root, "absent", flags: 2).error, 20)
    // The names' nodes resolve to the exchanged contents.
    let second = lookup(&c, root, "second")
    let file = open(&c, second.result0, mode: TrfsOpenMode.read)
    XCTAssertEqual(read(&c, file.result0, 16, at: 0).1, Array("three".utf8))
  }

  /// Enum and flags arguments outside their LibTessera wire enums are
  /// malformed input on a server volume exactly as on a TRFS volume: the
  /// call is refused before the server is asked anything.
  func testMalformedEnumAndFlagArgumentsNeverReachTheServer() throws {
    let host = CallHost()
    let server = host.serve()
    server.add(1, "note", bytes: "hello")
    server.add(1, "other", bytes: "world")
    var c = Caller(host)
    let root = c.serverRoot()
    let note = open(&c, lookup(&c, root, "note").result0, mode: TrfsOpenMode.read | TrfsOpenMode.write)
    XCTAssertEqual(note.error, 0)

    func mutations() -> Int {
      server.seen.filter { $0.op != .getAttributes && $0.op != .lookup }.count
    }
    let before = mutations()

    // LockMode is Shared or Exclusive; SyncOptions is Data or All. A value
    // outside the enum is refused before submission, so the server is never
    // asked; the spelled forms work exactly as on a TRFS volume.
    XCTAssertEqual(refusal(&c, TarwinCall.fileLock, [note.result0, 0, 100, 2]), syscallStatus(1, 1))
    XCTAssertEqual(c.submit(TarwinCall.fileLock, [note.result0, 0, 100, 1]).error, 0)
    XCTAssertEqual(c.call(TarwinCall.fileUnlock, [note.result0, 0, 100]).status, 0)
    XCTAssertEqual(refusal(&c, TarwinCall.fileSync, [note.result0, 2]), syscallStatus(1, 1))
    XCTAssertEqual(c.submit(TarwinCall.fileSync, [note.result0, 1]).error, 0)

    // CreateKind, CreateOptions, DeleteOptions and RenameOptions end at
    // their defined bits; a call outside them changes nothing and is never
    // sent. The Exclusive+OpenExisting and Replace+Exchange combinations are
    // refused with the out-of-range bits.
    let bad = c.put("bad", at: 0)
    XCTAssertEqual(
      refusal(&c, TarwinCall.nodeCreate, [root, bad, 3, 2, 0, KernelFileSpace.nodeMaximumRights]), syscallStatus(1, 1))
    XCTAssertEqual(
      refusal(&c, TarwinCall.nodeCreate, [root, bad, 3, 0, 4, KernelFileSpace.nodeMaximumRights]), syscallStatus(1, 1))
    XCTAssertEqual(
      refusal(&c, TarwinCall.nodeCreate, [root, bad, 3, 0, 3, KernelFileSpace.nodeMaximumRights]), syscallStatus(1, 1))
    XCTAssertNil(server.node("bad"))
    let at = c.put("note", at: 0)
    XCTAssertEqual(refusal(&c, TarwinCall.nodeDelete, [root, at, 4, 4]), syscallStatus(1, 1))
    XCTAssertEqual(server.text("note"), "hello")
    let old = c.put("note", at: 0), new = c.put("other", at: 512)
    XCTAssertEqual(refusal(&c, TarwinCall.nodeRename, [root, old, 4, root, new, 5, 4]), syscallStatus(1, 1))
    XCTAssertEqual(refusal(&c, TarwinCall.nodeRename, [root, old, 4, root, new, 5, 3]), syscallStatus(1, 1))
    XCTAssertEqual(server.text("note"), "hello")
    XCTAssertEqual(server.text("other"), "world")

    // Only the valid sync reached the server as a mutation: no malformed
    // call produced a request.
    XCTAssertEqual(server.seen.filter { $0.op == .create || $0.op == .remove || $0.op == .rename }.count, 0)
    XCTAssertEqual(mutations() - before, 1, "the one valid File.sync is the only mutation asked")
  }

  func testAllocateOnAServerVolume() throws {
    let host = CallHost()
    let server = host.serve()
    server.add(1, "data", bytes: "0123456789abcdef")
    var c = Caller(host)
    let root = c.serverRoot()
    let file = open(&c, lookup(&c, root, "data").result0, mode: TrfsOpenMode.read | TrfsOpenMode.write).result0

    // A zeroed range reads as zeros inside the file.
    XCTAssertEqual(c.submit(TarwinCall.fileAllocate, [file, 2, 4, 2]).error, 0)
    XCTAssertEqual(read(&c, file, 8, at: 0).1, Array("01".utf8) + [0, 0, 0, 0] + Array("67".utf8))
    // A punched hole reads the same on a server whose storage has no holes.
    server.add(1, "punched", bytes: "0123456789")
    let hole = open(&c, lookup(&c, root, "punched").result0, mode: TrfsOpenMode.read | TrfsOpenMode.write).result0
    XCTAssertEqual(c.submit(TarwinCall.fileAllocate, [hole, 0, 3, 1]).error, 0)
    XCTAssertEqual(read(&c, hole, 5, at: 0).1, [0, 0, 0] + Array("34".utf8))
    // Preallocation changes nothing observable and the length stays.
    XCTAssertEqual(c.submit(TarwinCall.fileAllocate, [file, 0, 4096, 0]).error, 0)
    XCTAssertEqual(read(&c, file, 8, at: 0).1.count, 8)
    // The server saw the request once per call, with the wire's encoding.
    XCTAssertEqual(server.seen.filter { $0.op == .allocate }.count, 3)
    XCTAssertEqual(server.seen.last { $0.op == .allocate }?.inputBytes, 12)
    // Both hole and zero in one call and an empty range are invalid; a
    // read-only handle is refused before anything is submitted.
    let allocationsBefore = server.seen.filter { $0.op == .allocate }.count
    XCTAssertNotEqual(c.submit(TarwinCall.fileAllocate, [file, 0, 1, 3]).error, 0)
    XCTAssertNotEqual(c.submit(TarwinCall.fileAllocate, [file, 0, 0, 0]).error, 0)
    XCTAssertEqual(server.seen.filter { $0.op == .allocate }.count, allocationsBefore)
    let reader = open(&c, lookup(&c, root, "data").result0, mode: TrfsOpenMode.read).result0
    XCTAssertNotEqual(refusal(&c, TarwinCall.fileAllocate, [reader, 0, 1, 0]), 0)
  }

  func testCloneOnAServerVolume() throws {
    let host = CallHost()
    let server = host.serve()
    server.add(1, "original", bytes: "the quick brown fox")
    server.add(1, "copy", bytes: "x")
    var c = Caller(host)
    let root = c.serverRoot()
    let mode = TrfsOpenMode.read | TrfsOpenMode.write
    let copyNode = lookup(&c, root, "copy")
    XCTAssertEqual(copyNode.error, 0)
    let destinationCompletion = open(&c, copyNode.result0, mode: mode)
    XCTAssertEqual(destinationCompletion.error, 0)
    let destination = destinationCompletion.result0
    let originalNode = lookup(&c, root, "original")
    XCTAssertEqual(originalNode.error, 0)
    let sourceCompletion = open(&c, originalNode.result0, mode: TrfsOpenMode.read)
    XCTAssertEqual(sourceCompletion.error, 0)
    let source = sourceCompletion.result0

    // The clone replaces the destination's contents with the source's.
    XCTAssertEqual(c.submit(TarwinCall.fileClone, [destination, source]).error, 0)
    XCTAssertEqual(
      read(&c, destination, 32, at: 0).1, Array("the quick brown fox".utf8))
    // The clone is its own file from then on.
    XCTAssertEqual(
      write(&c, destination, Array("THE".utf8), at: 0).error, 0)
    XCTAssertEqual(server.text("original"), "the quick brown fox")
    XCTAssertEqual(server.text("copy"), "THE quick brown fox")
    // The server saw one clone request, not a read and a write of the bytes.
    XCTAssertEqual(server.seen.filter { $0.op == .clone }.count, 1)
    // A write-only source or a read-only destination is refused before
    // anything is submitted.
    let writeOnly = open(&c, lookup(&c, root, "original").result0, mode: TrfsOpenMode.write).result0
    XCTAssertNotEqual(refusal(&c, TarwinCall.fileClone, [destination, writeOnly]), 0)
    let readOnly = open(&c, lookup(&c, root, "copy").result0, mode: TrfsOpenMode.read).result0
    XCTAssertNotEqual(refusal(&c, TarwinCall.fileClone, [readOnly, source]), 0)
  }

  func testServerFileSizeLimitIsPreflightedBeforeAnyPrefix() throws {
    let host = CallHost()
    let server = host.serve(fileSizeLimit: 8)
    server.add(1, "note", bytes: "abc")
    server.add(1, "big", bytes: "123456789")
    server.add(1, "copy", bytes: "x")
    var c = Caller(host)
    let root = c.serverRoot()
    let mode = TrfsOpenMode.read | TrfsOpenMode.write
    let noteCompletion = open(&c, lookup(&c, root, "note").result0, mode: mode)
    XCTAssertEqual(noteCompletion.error, 0)
    let note = noteCompletion.result0

    // Two scatter buffers are one positional range. The first four bytes fit
    // below the ceiling and the second five cross it, so nothing of the
    // first buffer may be published before the failure.
    let firstBytes = Array("1234".utf8), secondBytes = Array("56789".utf8)
    let first = c.put(firstBytes, at: 4096)
    let second = c.put(secondBytes, at: 8192)
    let list = c.put(words([first, 4, second, 5]), at: 2048)
    let writesBefore = server.seen.filter { $0.op == .write }.count
    let crossed = c.submit(TarwinCall.fileWrite, [note, 0, list, 2])
    XCTAssertEqual(crossed.error, 6)
    XCTAssertEqual(crossed.result0, 0)
    XCTAssertEqual(server.text("note"), "abc")
    XCTAssertEqual(server.seen.filter { $0.op == .write }.count, writesBefore)

    // Append checks the serialized end of the file, not merely the explicit
    // offset form: four more bytes reach the ceiling exactly and are written,
    // while one byte past it produces no write request at all.
    XCTAssertEqual(write(&c, note, Array("d".utf8), at: .max).error, 0)
    XCTAssertEqual(server.text("note"), "abcd")
    XCTAssertEqual(write(&c, note, Array("efgh".utf8), at: .max).error, 0)
    XCTAssertEqual(server.text("note"), "abcdefgh")
    let appendsBefore = server.seen.filter { $0.op == .write }.count
    let append = write(&c, note, Array("i".utf8), at: .max)
    XCTAssertEqual(append.error, 6)
    XCTAssertEqual(append.result0, 0)
    XCTAssertEqual(server.text("note"), "abcdefgh")
    XCTAssertEqual(server.seen.filter { $0.op == .write }.count, appendsBefore)

    // Resize, allocation and clone are the same hard ceiling before the wire.
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [note, 9]).error, 6)
    XCTAssertEqual(c.submit(TarwinCall.fileAllocate, [note, 0, 9, 0]).error, 6)
    XCTAssertFalse(server.seen.contains { $0.op == .setAttributes })
    XCTAssertFalse(server.seen.contains { $0.op == .allocate })

    let copy = open(&c, lookup(&c, root, "copy").result0, mode: mode).result0
    let big = open(&c, lookup(&c, root, "big").result0, mode: TrfsOpenMode.read).result0
    XCTAssertEqual(c.submit(TarwinCall.fileClone, [copy, big]).error, 6)
    XCTAssertEqual(server.text("copy"), "x")
    XCTAssertFalse(server.seen.contains { $0.op == .clone })
  }

  func testTheTwoKindsOfVolumeDoNotMix() throws {
    let host = CallHost()
    let server = host.serve()
    server.add(1, "s")
    var c = Caller(host)
    let trfs = c.root(), served = c.serverRoot()
    XCTAssertEqual(create(&c, trfs, "t").error, 0)
    XCTAssertEqual(lookup(&c, trfs, "s").error, 20)
    XCTAssertEqual(lookup(&c, served, "t").error, 20)
    XCTAssertEqual(rename(&c, trfs, "t", served, "t").error, 10, "no rename across volumes")
    XCTAssertEqual(lookup(&c, served, "s").error, 0)
  }

  func testAServerThatGoesAwayTakesItsVolumeWithIt() throws {
    let host = CallHost()
    let server = host.serve()
    server.add(1, "note", bytes: "text")
    var c = Caller(host)
    let root = c.serverRoot()
    let note = lookup(&c, root, "note")
    let file = open(&c, note.result0, mode: TrfsOpenMode.read)
    server.gone = true
    XCTAssertEqual(read(&c, file.result0, 4, at: 0).0.error, 2, "the handle names nothing now")
    server.gone = false
    XCTAssertEqual(lookup(&c, root, "note").error, 2, "and the volume does not come back")
    XCTAssertEqual(host.links?.granted.isEmpty, true, "the server kept no access to a stage")
    // The TRFS volume beside it is untouched.
    let trfs = c.root()
    XCTAssertEqual(create(&c, trfs, "still").error, 0)
  }

  func testAReadOnlyServerRefusesChanges() throws {
    let host = CallHost()
    let server = host.serve()
    server.add(1, "note", bytes: "text")
    server.readOnly = true
    var c = Caller(host)
    let root = c.serverRoot()
    XCTAssertEqual(create(&c, root, "x").error, 4)
    let note = lookup(&c, root, "note")
    let file = open(&c, note.result0, mode: TrfsOpenMode.read | TrfsOpenMode.write)
    XCTAssertEqual(write(&c, file.result0, [1, 2], at: 0).error, 4)
    XCTAssertEqual(server.text("note"), "text")
    XCTAssertEqual(read(&c, file.result0, 4, at: 0).1, Array("text".utf8))
  }

  /// A call on a server volume costs its requests, whatever the volume
  /// holds and however many calls came before.
  func testCallsOnAServerVolumeDoNotSlowWithItsSizeOrHistory() throws {
    let host = CallHost(objects: 64, handles: 64, userBytes: 1 << 16)
    let server = host.serve()
    let docs = server.add(1, "docs", .directory)
    server.add(docs, "note", bytes: String(repeating: "x", count: 4096))
    var c = Caller(host)
    let root = c.serverRoot()
    let note = lookup(&c, root, "docs/note")
    let file = open(&c, note.result0, mode: TrfsOpenMode.read | TrfsOpenMode.write)
    // A server watch subscription is a long poll that stays outstanding;
    // ordinary calls must neither answer it nor pay for it per operation.
    XCTAssertEqual(
      c.call(TarwinCall.nodeWatch, [root, UInt64(TrfsWatchMask.created)]).status, 0)
    pump(&c, root)
    XCTAssertNotNil(server.pendingWatch)
    func round(_ count: Int) -> (time: UInt64, requests: Int) {
      let before = server.seen.count
      let start = nanoseconds()
      for index in 0..<count {
        _ = read(&c, file.result0, 512, at: UInt64(index & 1023))
        _ = write(&c, file.result0, [UInt8(truncatingIfNeeded: index)], at: UInt64(index & 1023))
        let found = lookup(&c, root, "docs/note")
        XCTAssertTrue(c.close(found.result0))
      }
      return ((nanoseconds() - start) / UInt64(count), server.seen.count - before)
    }
    let early = round(2_000)
    for index in 0..<20_000 { server.add(docs, "fill\(index)") }
    for _ in 0..<20_000 { _ = read(&c, file.result0, 16, at: 0) }
    server.seen.removeAll(keepingCapacity: true)
    let late = round(2_000)
    print(
      "server volume calls: read+write+lookup \(early.time) ns early, \(late.time) ns after "
        + "20000 more files and 20000 more calls, \(late.requests / 2_000) requests each")
    XCTAssertEqual(late.requests, early.requests)
    XCTAssertLessThan(late.time, early.time * 6 + 20_000)
  }
}

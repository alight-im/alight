import TRFS
import TRFSKernel
import TarwinABI
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall
import XCTest

final class FileContextTests: XCTestCase {
  private let all = KernelFileSpace.nodeMaximumRights
  private let ok = Completion(key: 0, kind: 0, error: 0, result0: 0, result1: 0)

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
  /// Write `bytes` at `offset` through a one-entry scatter list.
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
  private func words(_ values: [UInt64]) -> [UInt8] {
    values.flatMap { value in (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
  }
  private func load<T>(_ c: Caller, _ offset: Int, as type: T.Type) -> T {
    c.host.user.loadUnaligned(fromByteOffset: offset, as: type)
  }
  private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 1) }
  /// Submit one namespace call directly to the object boundary, beneath the
  /// provider's synchronous wire-shape validation.
  private func forward(
    _ c: inout Caller, _ number: UInt64, _ arguments: [UInt64], line: UInt = #line
  ) -> Completion {
    c.key += 1
    let full = arguments + [c.port, c.key]
    var outcome = NamespaceOutcome.submitted
    full.withUnsafeBufferPointer { words in
      outcome = c.namespace.context.forward(number: number, words: words)
    }
    XCTAssertEqual(outcome, .submitted, line: line)
    guard let done = c.take() else {
      XCTFail("a forwarded call posted no completion", line: line)
      return Completion(key: 0, kind: 0, error: .max, result0: 0, result1: 0)
    }
    return done
  }

  /// Submit one file-control call directly to the object boundary, beneath
  /// the provider's synchronous wire-shape validation.
  private func forwardControl(
    _ c: inout Caller, _ number: UInt64, _ arguments: [UInt64], line: UInt = #line
  ) -> Completion {
    c.key += 1
    let full = arguments + [c.port, c.key]
    var outcome = FileIoOutcome.submitted
    full.withUnsafeBufferPointer { words in
      outcome = c.io.context.control(number: number, words: words)
    }
    XCTAssertEqual(outcome, .submitted, line: line)
    guard let done = c.take() else {
      XCTFail("a forwarded control call posted no completion", line: line)
      return Completion(key: 0, kind: 0, error: .max, result0: 0, result1: 0)
    }
    return done
  }

  func testOnlyTheNamespaceResourceMintsARootNode() {
    let host = CallHost()
    var c = Caller(host)
    let other = c.install(
      UnsafePointer(host.objects.other), rights: ResourceDirectory.maximumRights)
    let refused = c.namespace.context.mintRoot(
      resource: other, volume: CallHost.volume, mount: CallHost.mount,
      rights: TarwinRights.read)
    XCTAssertEqual(refused.status, status(4))
    let unmounted = c.namespace.context.mintRoot(
      resource: c.resource, volume: CallHost.volume, mount: CallHost.mount + 1,
      rights: TarwinRights.read)
    XCTAssertNotEqual(unmounted.status, 0)
    XCTAssertNotEqual(c.root(), 0)
  }

  func testACreatedFileIsFoundByPathAndDescribed() {
    var c = Caller(CallHost())
    let root = c.root()
    let docs = create(&c, root, "docs", directory: true)
    XCTAssertEqual(docs.error, 0)
    XCTAssertEqual(docs.kind, 4)
    let made = create(&c, docs.result0, "a.txt")
    XCTAssertEqual(made.error, 0)
    let found = lookup(&c, root, "docs/a.txt")
    XCTAssertEqual(found.error, 0)
    XCTAssertNotEqual(found.result0, made.result0)

    func info(_ c: inout Caller, _ node: UInt64) -> (kind: UInt32, id: UInt64, size: UInt64) {
      let done = c.submit(TarwinCall.nodeInfo, [node, c.address(8192), 128])
      XCTAssertEqual(done.error, 0)
      XCTAssertEqual(done.result0, 128)
      return (load(c, 8192, as: UInt32.self), load(c, 8208, as: UInt64.self),
        load(c, 8200, as: UInt64.self))
    }
    let viaCreate = info(&c, made.result0)
    let viaLookup = info(&c, found.result0)
    XCTAssertEqual(viaCreate.kind, 0)
    XCTAssertEqual(viaCreate.id, viaLookup.id)
    XCTAssertEqual(info(&c, docs.result0).kind, 1)
    XCTAssertNotEqual(info(&c, docs.result0).id, viaCreate.id)

    XCTAssertEqual(lookup(&c, root, "docs/missing").error, 20)
    XCTAssertEqual(lookup(&c, root, "docs/a.txt/x").error, 40)
    XCTAssertNotEqual(lookup(&c, docs.result0, "../docs").error, 0, "a lookup never leaves its Node")
    XCTAssertEqual(create(&c, docs.result0, "a.txt", options: 1).error, 21)
  }

  func testALookupNeverWidensRightsAndCallsCheckTheHandle() {
    var c = Caller(CallHost())
    let root = c.root()
    XCTAssertEqual(create(&c, root, "f").error, 0)
    let narrow = lookup(
      &c, root, "f", rights: TarwinRights.read | TarwinRights.inspect | TarwinRights.duplicate)
    XCTAssertEqual(narrow.error, 0)
    XCTAssertEqual(lookup(&c, narrow.result0, "", rights: TarwinRights.write).error, 4)
    // File.open for writing needs Write on the Node: refused before any work.
    c.key += 1
    XCTAssertEqual(c.call(TarwinCall.fileOpen, [narrow.result0, 2, c.port, c.key]).status, status(4))
    XCTAssertNil(c.take())
    let opened = open(&c, narrow.result0, mode: 1)
    XCTAssertEqual(opened.error, 0)
    // The File carries Read and not Write.
    let list = c.put(words([c.address(4096), 4]), at: 2048)
    XCTAssertEqual(
      c.call(TarwinCall.fileWrite, [opened.result0, 0, list, 1, c.port, 1]).status, status(4))
    // A Node is not a File.
    XCTAssertEqual(
      c.call(TarwinCall.fileRead, [narrow.result0, 0, list, 1, c.port, 1]).status, status(3))
    XCTAssertNil(c.take())
  }

  func testWrittenBytesAreReadBackAndAppendsLandAtTheEnd() {
    let host = CallHost(bounce: 4096)
    var c = Caller(host)
    let root = c.root()
    let node = create(&c, root, "data")
    let file = open(&c, node.result0, mode: 3)
    XCTAssertEqual(file.error, 0)
    let payload = (0..<10_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
    // Two buffers, longer together than the kernel's bounce buffer.
    let first = c.put(Array(payload[0..<6000]), at: 16384)
    let second = c.put(Array(payload[6000...]), at: 32768)
    let list = c.put(
      words([c.address(45000), 0, first, 6000, c.address(46000), 0, second, 4000, c.address(47000), 0]),
      at: 2048)
    let durableBefore = host.diskDurableWrites
    let wrote = c.submit(TarwinCall.fileWrite, [file.result0, 0, list, 5])
    XCTAssertEqual(wrote.error, 0)
    XCTAssertEqual(wrote.kind, 3)
    XCTAssertEqual(wrote.result0, 10_000)
    XCTAssertEqual(
      host.diskDurableWrites, durableBefore + 1,
      "a scatter write longer than the bounce buffer is one published transaction")

    let sink = c.put(words([c.address(40000), 3000, c.address(50000), 9000]), at: 2048)
    let got = c.submit(TarwinCall.fileRead, [file.result0, 500, sink, 2])
    XCTAssertEqual(got.result0, 9500, "a read ends at the end of the file")
    XCTAssertEqual(c.bytes(at: 40000, 3000) + c.bytes(at: 50000, 6500), Array(payload[500...]))

    XCTAssertEqual(write(&c, file.result0, [1, 2, 3], at: .max).result0, 3)
    let tail = read(&c, file.result0, 16, at: 9998)
    XCTAssertEqual(tail.1, [payload[9998], payload[9999], 1, 2, 3])

    XCTAssertEqual(c.call(TarwinCall.fileInfo, [file.result0, c.address(8192)]).status, 0)
    XCTAssertEqual(load(c, 8192, as: UInt64.self), 10_003)
    // A buffer outside user memory transfers nothing, and for a write the
    // invalid range is rejected before a transaction can publish a prefix.
    let bad = c.put(words([c.address(1 << 20), 8]), at: 2048)
    XCTAssertNotEqual(c.submit(TarwinCall.fileRead, [file.result0, 0, bad, 1]).error, 0)
    let beforeBadWrite = host.diskDurableWrites
    XCTAssertNotEqual(c.submit(TarwinCall.fileWrite, [file.result0, 0, bad, 1]).error, 0)
    XCTAssertEqual(host.diskDurableWrites, beforeBadWrite)
  }

  /// A multi-piece File read is short only at end-of-file. Damage in a
  /// later page is an error for the call even after the first bounce-sized
  /// piece reached user memory; it is never reshaped into a short EOF.
  func testAReadIntegrityFailureAfterAPieceIsNotShortEOF() throws {
    let host = CallHost(bounce: 8192)
    var c = Caller(host)
    let node = create(&c, c.root(), "damaged")
    let file = open(&c, node.result0, mode: 3)
    XCTAssertEqual(file.error, 0)
    XCTAssertEqual(write(&c, file.result0, [UInt8](repeating: 19, count: 9000), at: 0).result0, 9000)

    // The third page holds bytes 8192..<9000 and zero fill after byte 808
    // of its sector. Corrupt that published sector after the write: the
    // first 8 KiB piece can still be genuine while the next piece must fail.
    let block = try XCTUnwrap(
      host.disk.cells.first(where: { $0.value[0] == 19 && $0.value[807] == 19 && $0.value[808] == 0 })?
        .key)
    var sector = try XCTUnwrap(host.disk.cells[block])
    sector[0] ^= 1
    host.disk.cells[block] = sector

    let broken = read(&c, file.result0, 9000, at: 0).0
    XCTAssertEqual(broken.error, 70)
    XCTAssertEqual(broken.result0, 0)

    // The memory-object form is a separate completion path with the same
    // rule.
    let header = host.memory(bytes: 9000)
    let memory = c.install(header, rights: TarwinRights.read | TarwinRights.write)
    let memoryBroken = c.submit(TarwinCall.fileReadMemory, [file.result0, 0, memory, 0, 9000])
    XCTAssertEqual(memoryBroken.error, 70)
    XCTAssertEqual(memoryBroken.result0, 0)
  }

  func testNodeAndFileInfoReportExactSparseAllocation() {
    var c = Caller(CallHost())
    let node = create(&c, c.root(), "sparse")
    let file = open(&c, node.result0, mode: 3)
    XCTAssertEqual(file.error, 0)
    XCTAssertEqual(write(&c, file.result0, [7], at: 8192).result0, 1)

    let nodeInfo = c.submit(TarwinCall.nodeInfo, [node.result0, c.address(8192), 128])
    XCTAssertEqual(nodeInfo.error, 0)
    XCTAssertEqual(load(c, 8192 + 8, as: UInt64.self), 8193)
    XCTAssertEqual(load(c, 8192 + 112, as: UInt64.self), 4096)
    XCTAssertEqual(c.call(TarwinCall.fileInfo, [file.result0, c.address(8192)]).status, 0)
    XCTAssertEqual(load(c, 8192 + 8, as: UInt64.self), 4096)

    XCTAssertEqual(write(&c, file.result0, [8], at: 0).result0, 1)
    XCTAssertEqual(c.call(TarwinCall.fileInfo, [file.result0, c.address(8192)]).status, 0)
    XCTAssertEqual(load(c, 8192 + 8, as: UInt64.self), 8192)

    XCTAssertEqual(c.submit(TarwinCall.fileResize, [file.result0, 4096]).error, 0)
    XCTAssertEqual(c.call(TarwinCall.fileInfo, [file.result0, c.address(8192)]).status, 0)
    XCTAssertEqual(load(c, 8192, as: UInt64.self), 4096)
    XCTAssertEqual(
      load(c, 8192 + 8, as: UInt64.self), 4096,
      "truncate removes the distant mapping from live sparse allocation")
  }

  func testALargeScatterAppendIsOneTransactionAtTheEnd() {
    let host = CallHost(bounce: 4096)
    var c = Caller(host)
    let node = create(&c, c.root(), "append")
    let file = open(&c, node.result0, mode: 3)
    XCTAssertEqual(file.error, 0)
    XCTAssertEqual(write(&c, file.result0, [9, 9], at: 0).result0, 2)
    let firstBytes = (0..<5000).map { UInt8(truncatingIfNeeded: $0 &+ 1) }
    let secondBytes = (0..<4000).map { UInt8(truncatingIfNeeded: $0 &+ 101) }
    let first = c.put(firstBytes, at: 16384)
    let second = c.put(secondBytes, at: 32768)
    let list = c.put(words([first, 5000, second, 4000]), at: 2048)
    let durableBefore = host.diskDurableWrites
    let appended = c.submit(TarwinCall.fileWrite, [file.result0, UInt64.max, list, 2])
    XCTAssertEqual(appended.error, 0)
    XCTAssertEqual(appended.result0, 9000)
    XCTAssertEqual(host.diskDurableWrites, durableBefore + 1)
    let seam = read(&c, file.result0, 8, at: 0)
    XCTAssertEqual(seam.1, [9, 9, 1, 2, 3, 4, 5, 6])
    let tail = read(&c, file.result0, 4, at: 8998)
    XCTAssertEqual(tail.1, Array(secondBytes[3996...]))
  }

  func testAMaximumScatterListWithEmptyEntriesIsOneRange() {
    let host = CallHost(bounce: 4096)
    var c = Caller(host)
    let node = create(&c, c.root(), "wide")
    let file = open(&c, node.result0, mode: 3)
    XCTAssertEqual(file.error, 0)
    let pattern: [UInt8] = [3, 1, 4, 1, 5, 9, 2, 6, 5, 3]
    let data = c.put(pattern, at: 32768)
    var entries: [UInt64] = []
    entries.reserveCapacity(2048)
    for index in 0..<1024 {
      entries.append(data)
      entries.append(index % 2 == 0 ? 10 : 0)
    }
    let list = c.put(words(entries), at: 2048)
    let durableBefore = host.diskDurableWrites
    let written = c.submit(TarwinCall.fileWrite, [file.result0, 0, list, 1024])
    XCTAssertEqual(written.error, 0)
    XCTAssertEqual(written.result0, 5120)
    XCTAssertEqual(host.diskDurableWrites, durableBefore + 1)
    let head = read(&c, file.result0, 64, at: 0)
    XCTAssertEqual(head.1, (0..<64).map { pattern[$0 % 10] })
    let tail = read(&c, file.result0, 32, at: 5088)
    XCTAssertEqual(tail.1, (0..<32).map { pattern[($0 + 5088) % 10] })
  }

  func testAWriteCrossingTheFileSizeLimitPublishesNoPrefix() {
    let host = CallHost(bounce: 4096, fileSizeLimit: 5000)
    var c = Caller(host)
    let node = create(&c, c.root(), "limited")
    let file = open(&c, node.result0, mode: 3)
    XCTAssertEqual(file.error, 0)
    let payload = [UInt8](repeating: 0x5a, count: 5001)
    let data = c.put(payload, at: 4096)
    let list = c.put(words([data, 2500, data + 2500, 2501]), at: 2048)
    let durableBefore = host.diskDurableWrites
    let crossed = c.submit(TarwinCall.fileWrite, [file.result0, 0, list, 2])
    XCTAssertEqual(crossed.error, 6)
    XCTAssertEqual(crossed.result0, 0)
    XCTAssertEqual(host.diskDurableWrites, durableBefore, "the range is refused before publication")
    let empty = read(&c, file.result0, 1, at: 0)
    XCTAssertEqual(empty.1, [])

    let exact = c.put(words([data, 2500, data + 2500, 2500]), at: 2048)
    let written = c.submit(TarwinCall.fileWrite, [file.result0, 0, exact, 2])
    XCTAssertEqual(written.error, 0)
    XCTAssertEqual(written.result0, 5000)
    XCTAssertEqual(host.diskDurableWrites, durableBefore + 1)
    let tail = read(&c, file.result0, 2, at: 4998)
    XCTAssertEqual(tail.1, [0x5a, 0x5a])
  }

  func testMemoryObjectsCarryFileData() {
    let host = CallHost()
    var c = Caller(host)
    let node = create(&c, c.root(), "m")
    let file = open(&c, node.result0, mode: 3)
    let header = host.memory(bytes: 16384)
    let memory = c.install(header, rights: TarwinRights.read | TarwinRights.write)
    let readOnly = c.install(header, rights: TarwinRights.read)
    let buffer = host.memories[header.pointee.koid]!
    for index in 0..<9000 { buffer[100 + index] = UInt8(truncatingIfNeeded: index &* 13) }
    let durableBefore = host.diskDurableWrites
    let wrote = c.submit(TarwinCall.fileWriteMemory, [file.result0, 0, memory, 100, 9000])
    XCTAssertEqual(wrote.result0, 9000)
    XCTAssertEqual(wrote.error, 0)
    XCTAssertEqual(
      host.diskDurableWrites, durableBefore + 1,
      "a memory-object write longer than the bounce buffer is one published transaction")
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
    // Reading into a Memory object needs Write on it.
    XCTAssertEqual(
      c.call(TarwinCall.fileReadMemory, [file.result0, 0, readOnly, 0, 9000, c.port, 1]).status,
      status(4))
    let got = c.submit(TarwinCall.fileReadMemory, [file.result0, 1000, memory, 4000, 8000])
    XCTAssertEqual(got.result0, 8000)
    XCTAssertEqual(
      (0..<8000).map { buffer[4000 + $0] },
      (1000..<9000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
    // A span beyond the object.
    let beyond = c.submit(TarwinCall.fileReadMemory, [file.result0, 0, memory, 16000, 9000])
    XCTAssertEqual(beyond.error, 6)
  }

  func testAFullPortRefusesTheCallBeforeAnythingChanges() {
    var c = Caller(CallHost(portSlots: 1))
    let root = c.root()
    let name = c.put("one", at: 0)
    XCTAssertEqual(c.call(TarwinCall.nodeCreate, [root, name, 3, 0, 0, all, c.port, 1]).status, 0)
    let other = c.put("two", at: 0)
    XCTAssertEqual(
      c.call(TarwinCall.nodeCreate, [root, other, 3, 0, 0, all, c.port, 2]).status, status(32))
    XCTAssertEqual(c.take()?.key, 1)
    XCTAssertEqual(lookup(&c, root, "two").error, 20)
    XCTAssertEqual(lookup(&c, root, "one").error, 0)
  }

  func testAListingPagesThroughEveryEntryOnce() {
    var c = Caller(CallHost())
    let root = c.root()
    let directory = create(&c, root, "d", directory: true).result0
    var expected = Set<String>()
    for index in 0..<40 {
      let name = "entry-\(index)" + String(repeating: "x", count: index % 7)
      XCTAssertEqual(create(&c, directory, name, directory: index % 5 == 0).error, 0)
      expected.insert(name)
    }
    var seen: [String] = []
    var kinds: [String: UInt8] = [:]
    var cursor: UInt64 = 0
    var pages = 0
    repeat {
      let done = c.submit(TarwinCall.nodeList, [directory, cursor, c.address(8192), 400])
      XCTAssertEqual(done.error, 0)
      XCTAssertLessThanOrEqual(done.result0, 400)
      var at = 8192
      let end = 8192 + Int(done.result0)
      while at < end {
        let size = Int(load(c, at, as: UInt16.self))
        let length = Int(load(c, at + 4, as: UInt16.self))
        let name = String(decoding: c.bytes(at: at + 32, length), as: UTF8.self)
        seen.append(name)
        kinds[name] = load(c, at + 2, as: UInt8.self)
        XCTAssertEqual(size % 8, 0)
        at += size
      }
      XCTAssertEqual(at, end, "only whole entries are returned")
      cursor = done.result1
      pages += 1
    } while cursor != 0 && pages < 100
    XCTAssertEqual(seen.count, 40)
    XCTAssertEqual(Set(seen), expected)
    XCTAssertGreaterThan(pages, 1)
    XCTAssertEqual(kinds["entry-0"], 1)
    XCTAssertEqual(kinds["entry-1x"], 0)
    // A buffer no entry fits in.
    XCTAssertEqual(c.submit(TarwinCall.nodeList, [directory, 0, c.address(8192), 16]).error, 6)
    // Listing needs Enumerate.
    let blind = lookup(&c, root, "d", rights: TarwinRights.read | TarwinRights.traverse)
    XCTAssertEqual(
      c.call(TarwinCall.nodeList, [blind.result0, 0, c.address(8192), 400, c.port, 1]).status,
      status(4))
  }

  /// The events a Watch holds: (mask, name, cookie, node).
  private func events(_ c: inout Caller, _ watch: UInt64) -> [(UInt16, String, UInt16, UInt64)] {
    let done = c.call(TarwinCall.watchRead, [watch, c.address(8192), 2048])
    XCTAssertEqual(done.status, 0)
    var result: [(UInt16, String, UInt16, UInt64)] = []
    var at = 8192
    while at < 8192 + Int(done.first) {
      let length = Int(load(c, at + 4, as: UInt16.self))
      result.append(
        (
          load(c, at + 2, as: UInt16.self),
          String(decoding: c.bytes(at: at + 16, length), as: UTF8.self),
          load(c, at + 6, as: UInt16.self), load(c, at + 8, as: UInt64.self)
        ))
      at += Int(load(c, at, as: UInt16.self))
    }
    return result
  }

  func testNamespaceChangesReachTheWatchesOfTheirDirectory() {
    let host = CallHost(queueBytes: 1024)
    var c = Caller(host)
    let root = c.root()
    let a = create(&c, root, "a", directory: true).result0
    let b = create(&c, root, "b", directory: true).result0
    let onA = c.call(TarwinCall.nodeWatch, [a, 0x0F])
    XCTAssertEqual(onA.status, 0)
    let onRoot = c.call(TarwinCall.nodeWatch, [root, 0x10F])
    XCTAssertEqual(onRoot.status, 0)
    let onB = c.call(TarwinCall.nodeWatch, [b, 0x0F])
    XCTAssertTrue(events(&c, onA.first).isEmpty)

    let changes = host.signalChanges
    let made = create(&c, a, "new.txt")
    XCTAssertGreaterThan(host.signalChanges, changes, "the Watch became Readable")
    let created = events(&c, onA.first)
    XCTAssertEqual(created.map { $0.0 }, [1])
    XCTAssertEqual(created.first?.1, "new.txt")
    // The recursive watch above sees it; the sibling's watch does not.
    XCTAssertEqual(events(&c, onRoot.first).map { $0.1 }, ["new.txt"])
    XCTAssertTrue(events(&c, onB.first).isEmpty)

    let from = c.put("new.txt", at: 0)
    let to = c.put("moved.txt", at: 512)
    XCTAssertEqual(c.submit(TarwinCall.nodeRename, [a, from, 7, b, to, 9, 0]).error, 0)
    let left = events(&c, onA.first)
    let arrived = events(&c, onB.first)
    XCTAssertEqual(left.map { $0.0 }, [8])
    XCTAssertEqual(arrived.map { $0.1 }, ["moved.txt"])
    XCTAssertNotEqual(left.first?.2, 0)
    XCTAssertEqual(left.first?.2, arrived.first?.2, "both halves of a rename share a cookie")
    XCTAssertEqual(left.first?.3, arrived.first?.3)
    XCTAssertEqual(lookup(&c, root, "b/moved.txt").error, 0)
    XCTAssertEqual(lookup(&c, root, "a/new.txt").error, 20)

    let gone = c.put("moved.txt", at: 0)
    XCTAssertEqual(c.submit(TarwinCall.nodeDelete, [b, gone, 9, 0]).error, 0)
    XCTAssertEqual(events(&c, onB.first).map { $0.0 }, [2])
    XCTAssertEqual(c.submit(TarwinCall.nodeDelete, [b, gone, 9, 0]).error, 20)
    XCTAssertTrue(events(&c, onB.first).isEmpty, "a failed change posts nothing")

    // An exchange reports the node arriving at each name: the destination's
    // old node at the source name, and the moved source node at the
    // destination. A rename to its own name is a successful no-op and posts
    // no change evidence at all.
    _ = create(&c, a, "x")
    _ = create(&c, b, "y")
    _ = events(&c, onA.first)
    _ = events(&c, onB.first)
    func objectID(_ node: UInt64) -> UInt64 {
      XCTAssertEqual(c.submit(TarwinCall.nodeInfo, [node, c.address(8192), 128]).error, 0)
      return load(c, 8208, as: UInt64.self)
    }
    let xObject = objectID(lookup(&c, root, "a/x").result0)
    let yObject = objectID(lookup(&c, root, "b/y").result0)
    let xName = c.put("x", at: 0), yName = c.put("y", at: 512)
    XCTAssertEqual(c.submit(TarwinCall.nodeRename, [a, xName, 1, b, yName, 1, 2]).error, 0)
    let sourceHalf = events(&c, onA.first)
    let destinationHalf = events(&c, onB.first)
    XCTAssertEqual(sourceHalf.map { $0.0 }, [8])
    XCTAssertEqual(destinationHalf.map { $0.0 }, [8])
    XCTAssertEqual(sourceHalf.first?.1, "x")
    XCTAssertEqual(destinationHalf.first?.1, "y")
    XCTAssertEqual(sourceHalf.first?.3, yObject)
    XCTAssertEqual(destinationHalf.first?.3, xObject)
    XCTAssertEqual(sourceHalf.first?.2, destinationHalf.first?.2)

    let same = c.put("x", at: 256)
    XCTAssertEqual(c.submit(TarwinCall.nodeRename, [a, same, 1, a, same, 1, 2]).error, 0)
    XCTAssertTrue(events(&c, onA.first).isEmpty, "a same-name rename is not a change")
    XCTAssertTrue(events(&c, onB.first).isEmpty)
    _ = made
    // A closed Watch gives its queue back: watches can be made again.
    for _ in 0..<12 {
      let again = c.call(TarwinCall.nodeWatch, [b, 0x0F])
      XCTAssertEqual(again.status, 0)
      XCTAssertTrue(c.close(again.first))
    }
  }

  func testAWatchThatLosesEventsReportsAnOverrunOnce() {
    var c = Caller(CallHost(queueBytes: 96))
    let root = c.root()
    let watch = c.call(TarwinCall.nodeWatch, [root, 0x0F]).first
    for index in 0..<12 { XCTAssertEqual(create(&c, root, "file-number-\(index)").error, 0) }
    XCTAssertEqual(
      c.call(TarwinCall.watchRead, [watch, c.address(8192), 2048]).status, status(73))
    XCTAssertEqual(c.call(TarwinCall.watchRead, [watch, c.address(8192), 2048]).status, 0)
    XCTAssertEqual(create(&c, root, "after").error, 0)
    XCTAssertEqual(events(&c, watch).map { $0.1 }, ["after"])
  }

  func testAWriteTellsTheWatchOfItsFile() {
    var c = Caller(CallHost())
    let node = create(&c, c.root(), "w").result0
    let watch = c.call(TarwinCall.nodeWatch, [node, 0x04]).first
    let file = open(&c, node, mode: 3).result0
    XCTAssertTrue(events(&c, watch).isEmpty)
    XCTAssertEqual(write(&c, file, [9, 9], at: 0).result0, 2)
    XCTAssertEqual(events(&c, watch).map { $0.0 }, [4])
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [file, 1]).error, 0)
    XCTAssertEqual(events(&c, watch).map { $0.0 }, [4])
    _ = read(&c, file, 2, at: 0)
    XCTAssertTrue(events(&c, watch).isEmpty)
  }

  func testAConflictingLockWaitsForTheUnlockOrTheClose() {
    var c = Caller(CallHost())
    let node = create(&c, c.root(), "l").result0
    let first = open(&c, node, mode: 3).result0
    let second = open(&c, node, mode: 3).result0
    let third = open(&c, node, mode: 3).result0
    XCTAssertEqual(c.submit(TarwinCall.fileLock, [first, 0, 100, 1]).error, 0)
    XCTAssertEqual(c.call(TarwinCall.fileLock, [second, 50, 10, 1, c.port, 7]).status, 0)
    XCTAssertNil(c.take(), "the lock is held by another File")
    XCTAssertEqual(c.call(TarwinCall.fileLock, [third, 60, 10, 0, c.port, 8]).status, 0)
    XCTAssertNil(c.take())
    // The waiter that closes its File is told so; the other gets the lock.
    XCTAssertTrue(c.close(third))
    let cancelled = c.take()
    XCTAssertEqual(cancelled?.key, 8)
    XCTAssertEqual(cancelled?.error, 26)
    XCTAssertEqual(c.call(TarwinCall.fileUnlock, [first, 0, 100]).status, 0)
    let granted = c.take()
    XCTAssertEqual(granted?.key, 7)
    XCTAssertEqual(granted?.error, 0)
    XCTAssertEqual(granted?.kind, 3)
    // Shared locks of two Files overlap.
    XCTAssertEqual(c.call(TarwinCall.fileUnlock, [second, 50, 10]).status, 0)
    XCTAssertEqual(c.submit(TarwinCall.fileLock, [first, 0, 10, 0]).error, 0)
    XCTAssertEqual(c.submit(TarwinCall.fileLock, [second, 0, 10, 0]).error, 0)
  }

  func testResizeAllocateCloneAndSyncChangeWhatAFileHolds() {
    var c = Caller(CallHost())
    let root = c.root()
    let source = open(&c, create(&c, root, "s").result0, mode: 3).result0
    let copy = open(&c, create(&c, root, "c").result0, mode: 3).result0
    let text = Array("the quick brown fox".utf8)
    XCTAssertEqual(write(&c, source, text, at: 0).error, 0)
    XCTAssertEqual(c.submit(TarwinCall.fileSync, [source, 1]).error, 0)
    XCTAssertEqual(c.submit(TarwinCall.fileClone, [copy, source]).error, 0)
    XCTAssertEqual(read(&c, copy, 64, at: 0).1, text)
    // The clone is its own file from then on.
    XCTAssertEqual(write(&c, source, Array("THE".utf8), at: 0).error, 0)
    XCTAssertEqual(read(&c, copy, 3, at: 0).1, Array("the".utf8))
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [copy, 9]).error, 0)
    XCTAssertEqual(read(&c, copy, 64, at: 0).1, Array("the quick".utf8))
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [copy, 12]).error, 0)
    XCTAssertEqual(read(&c, copy, 64, at: 0).1, Array("the quick".utf8) + [0, 0, 0])
    XCTAssertEqual(c.submit(TarwinCall.fileAllocate, [copy, 4, 5, 2]).error, 0)
    XCTAssertEqual(read(&c, copy, 9, at: 0).1, Array("the ".utf8) + [0, 0, 0, 0, 0])
    XCTAssertNotEqual(c.submit(TarwinCall.fileAllocate, [copy, 4, 0, 2]).error, 0)
    // A read-only File changes nothing.
    let reader = open(&c, lookup(&c, root, "c").result0, mode: 1).result0
    XCTAssertEqual(c.call(TarwinCall.fileResize, [reader, 0, c.port, 1]).status, status(4))
    XCTAssertNil(c.take())
  }

  func testOpeningADirectoryOrTruncatingAMappedFileIsRefused() {
    let host = CallHost()
    var c = Caller(host)
    let root = c.root()
    let directory = create(&c, root, "dir", directory: true).result0
    XCTAssertEqual(open(&c, directory, mode: 1).error, 41)
    let node = create(&c, root, "mapped").result0
    let file = open(&c, node, mode: 3).result0
    XCTAssertEqual(write(&c, file, [UInt8](repeating: 7, count: 5000), at: 0).error, 0)
    XCTAssertEqual(c.submit(TarwinCall.nodeInfo, [node, c.address(8192), 128]).error, 0)
    let mapping = host.context().acquireFileMemory(c.header(of: file))
    XCTAssertEqual(mapping?.size, 5000)
    XCTAssertEqual(open(&c, node, mode: 2 | 8).error, 22)
    XCTAssertEqual(read(&c, file, 8000, at: 0).0.result0, 5000)
    XCTAssertFalse(host.memory.pointee.release(mapping?.id ?? 0))
    XCTAssertEqual(open(&c, node, mode: 2 | 8).error, 0)
    XCTAssertEqual(read(&c, file, 8000, at: 0).0.result0, 0)
  }

  func testDeletingRespectsProtectionAndContents() {
    var c = Caller(CallHost())
    let root = c.root()
    let directory = create(&c, root, "full", directory: true).result0
    XCTAssertEqual(create(&c, directory, "inner").error, 0)
    let name = c.put("full", at: 0)
    XCTAssertNotEqual(c.submit(TarwinCall.nodeDelete, [root, name, 4, 0]).error, 0)
    XCTAssertEqual(lookup(&c, root, "full/inner").error, 0)
    XCTAssertEqual(c.submit(TarwinCall.nodeDelete, [root, name, 4, 1]).error, 0)
    XCTAssertEqual(lookup(&c, root, "full").error, 20)
    // Without Delete on the directory handle the call is refused.
    let weak = lookup(&c, root, "", rights: TarwinRights.read | TarwinRights.traverse)
    XCTAssertEqual(weak.error, 0)
    XCTAssertEqual(
      c.call(TarwinCall.nodeDelete, [weak.result0, name, 4, 0, c.port, 1]).status, status(4))
  }

  func testSharedContainersAndDisplayPathsComeFromTheNamespaceService() {
    let host = CallHost()
    var c = Caller(host)
    let root = c.root()
    XCTAssertEqual(create(&c, root, "shared", directory: true).error, 0)
    XCTAssertEqual(c.submit(TarwinCall.nodeInfo, [lookup(&c, root, "shared").result0, c.address(8192), 128]).error, 0)
    let object = load(c, 8208, as: UInt64.self)
    let containerRights = TarwinRights.read | TarwinRights.enumerate | TarwinRights.traverse
      | TarwinRights.inspect
    host.containers["group.docs"] = .found(
      FileRoot(
        volume: CallHost.volume, mount: CallHost.mount, object: object,
        rights: containerRights))
    host.containers["group.secret"] = .notEntitled
    func openContainer(_ c: inout Caller, _ id: String, _ rights: UInt64) -> Completion {
      let at = c.put(id, at: 0)
      return c.submit(TarwinCall.sharedContainerOpen, [at, UInt64(id.utf8.count), rights])
    }
    let opened = openContainer(&c, "group.docs", containerRights)
    XCTAssertEqual(opened.error, 0)
    XCTAssertEqual(c.submit(TarwinCall.nodeInfo, [opened.result0, c.address(8192), 128]).error, 0)
    XCTAssertEqual(load(c, 8208, as: UInt64.self), object)
    // The container's rights bound the handle: nothing can be created in it.
    let name = c.put("x", at: 0)
    XCTAssertEqual(
      c.call(TarwinCall.nodeCreate, [opened.result0, name, 1, 0, 0, all, c.port, 1]).status,
      status(4))
    XCTAssertEqual(openContainer(&c, "group.docs", TarwinRights.write).error, 4)
    XCTAssertEqual(openContainer(&c, "group.secret", containerRights).error, 5)
    XCTAssertEqual(openContainer(&c, "group.none", containerRights).error, 20)

    host.paths[object] = "Shared Documents"
    let path = c.submit(TarwinCall.nodeDisplayPath, [opened.result0, c.address(8192), 256])
    XCTAssertEqual(path.error, 0)
    XCTAssertEqual(
      String(decoding: c.bytes(at: 8192, Int(path.result0)), as: UTF8.self), "Shared Documents")
    XCTAssertEqual(c.submit(TarwinCall.nodeDisplayPath, [root, c.address(8192), 256]).error, 10)
  }

  func testClosedHandlesReturnTheirObjectsToTheSpace() {
    let host = CallHost(objects: 8, handles: 32)
    var c = Caller(host)
    let root = c.root()
    let node = create(&c, root, "n").result0
    // Far more opens than the space has objects: each close gives one back.
    for round in 0..<200 {
      let file = open(&c, node, mode: 1)
      XCTAssertEqual(file.error, 0, "round \(round)")
      guard file.error == 0 else { break }
      XCTAssertTrue(c.close(file.result0))
    }
    // With every object in use the open fails and leaks nothing.
    var held: [UInt64] = []
    while true {
      let file = open(&c, node, mode: 1)
      if file.error != 0 {
        XCTAssertEqual(file.error, 30)
        break
      }
      held.append(file.result0)
      if held.count > 16 { break }
    }
    XCTAssertEqual(held.count, 6)
    XCTAssertTrue(c.close(held[0]))
    XCTAssertEqual(open(&c, node, mode: 1).error, 0)
  }

  /// The providers refuse enum and flags arguments outside their LibTessera
  /// wire enums synchronously, before any volume is asked: nothing is
  /// submitted, nothing completes and nothing changes.
  func testEnumAndFlagArgumentsOutsideTheirWireEnumsAreRefusedUnchanged() {
    var c = Caller(CallHost())
    let root = c.root()
    let node = create(&c, root, "m").result0
    let file = open(&c, node, mode: 3).result0

    func refused(_ number: UInt64, _ arguments: [UInt64], line: UInt = #line) {
      c.key += 1
      XCTAssertEqual(c.call(number, arguments + [c.port, c.key]).status, status(1), line: line)
      XCTAssertNil(c.take(), "a refused call posts no completion", line: line)
    }

    // LockMode is Shared or Exclusive: another value is malformed input,
    // never a silent shared lock, and it locks nothing.
    refused(TarwinCall.fileLock, [file, 0, 100, 2])
    XCTAssertEqual(c.submit(TarwinCall.fileLock, [file, 0, 100, 1]).error, 0)
    XCTAssertEqual(c.call(TarwinCall.fileUnlock, [file, 0, 100]).status, 0)

    // SyncOptions is Data or All; both spell TRFS's one flush, 2 spells none.
    refused(TarwinCall.fileSync, [file, 2])
    XCTAssertEqual(c.submit(TarwinCall.fileSync, [file, 0]).error, 0)
    XCTAssertEqual(c.submit(TarwinCall.fileSync, [file, 1]).error, 0)

    // CreateKind is File or Directory; CreateOptions bits end at OpenExisting
    // and the Exclusive+OpenExisting combination is refused with them.
    let bad = c.put("bad", at: 0)
    refused(TarwinCall.nodeCreate, [root, bad, 3, 2, 0, all])
    refused(TarwinCall.nodeCreate, [root, bad, 3, 0, 4, all])
    refused(TarwinCall.nodeCreate, [root, bad, 3, 1, 4, all])
    refused(TarwinCall.nodeCreate, [root, bad, 3, 0, 3, all])
    XCTAssertEqual(lookup(&c, root, "bad").error, 20)
    let made = c.submit(TarwinCall.nodeCreate, [root, bad, 3, 1, 0, all])
    XCTAssertEqual(made.error, 0)
    XCTAssertEqual(c.submit(TarwinCall.nodeInfo, [made.result0, c.address(8192), 128]).error, 0)
    XCTAssertEqual(load(c, 8192, as: UInt32.self), 1, "a valid directory kind still creates")

    // DeleteOptions bits end at Permanent. A deletion with bits outside the
    // flags removes nothing; the Permanent bit is ignored exactly as before.
    _ = create(&c, root, "victim")
    let at = c.put("victim", at: 0)
    refused(TarwinCall.nodeDelete, [root, at, 6, 4])
    XCTAssertEqual(lookup(&c, root, "victim").error, 0)
    XCTAssertEqual(c.submit(TarwinCall.nodeDelete, [root, at, 6, 2]).error, 0)
    XCTAssertEqual(lookup(&c, root, "victim").error, 20)

    // Allocate options end at their flags and a clone never has its source
    // for a destination: both are refused before the file is touched.
    let text = Array("copy me".utf8)
    XCTAssertEqual(write(&c, file, text, at: 0).error, 0)
    refused(TarwinCall.fileAllocate, [file, 0, 1, 4])
    refused(TarwinCall.fileClone, [file, file])
    XCTAssertEqual(c.submit(TarwinCall.fileAllocate, [file, 0, 1, 0]).error, 0)
    let copy = open(&c, create(&c, root, "copy").result0, mode: 3).result0
    XCTAssertEqual(c.submit(TarwinCall.fileClone, [copy, file]).error, 0)
    XCTAssertEqual(read(&c, copy, 7, at: 0).1, text)

    // RenameOptions bits end at Exchange: a mode with wider bits is malformed
    // input exactly as the Replace+Exchange combination is, and neither moves
    // anything.
    _ = create(&c, root, "from")
    _ = create(&c, root, "to")
    let old = c.put("from", at: 0), new = c.put("to", at: 512)
    refused(TarwinCall.nodeRename, [root, old, 4, root, new, 2, 4])
    refused(TarwinCall.nodeRename, [root, old, 4, root, new, 2, 3])
    XCTAssertEqual(lookup(&c, root, "from").error, 0, "nothing moved")
    XCTAssertEqual(
      c.submit(TarwinCall.nodeRename, [root, old, 4, root, new, 2, 1]).error, 0)
    XCTAssertEqual(lookup(&c, root, "from").error, 20)
    XCTAssertEqual(lookup(&c, root, "to").error, 0)
  }

  /// The providers refuse open modes outside their bits or with no access
  /// bit, watch masks outside their bits or with no event class, and scatter
  /// lists beyond the entry cap or outside user memory — all synchronously,
  /// before anything is submitted, minted or written.
  func testOpenModesWatchMasksAndScatterListsAreRefusedUnchanged() {
    var c = Caller(CallHost())
    let root = c.root()
    let node = create(&c, root, "m").result0

    // OpenMode is bits 0-5 with at least one access bit in bits 0-3: zero,
    // a flag bit alone and a bit past bit 5 are all malformed input.
    func refusedOpen(_ mode: UInt64, line: UInt = #line) {
      c.key += 1
      XCTAssertEqual(
        c.call(TarwinCall.fileOpen, [node, mode, c.port, c.key]).status, status(1), line: line)
      XCTAssertNil(c.take(), "a refused open posts no completion", line: line)
    }
    refusedOpen(0)
    refusedOpen(0x10)
    refusedOpen(0x40)
    XCTAssertEqual(open(&c, node, mode: 1).error, 0, "a valid mode still opens")

    // WatchMask is event classes in bits 0-4 plus Recursive at bit 8: empty,
    // Recursive alone and a wider bit are all malformed input. The call
    // completes inline, so a refusal mints nothing at all.
    XCTAssertEqual(c.call(TarwinCall.nodeWatch, [node, 0]).status, status(1))
    XCTAssertEqual(c.call(TarwinCall.nodeWatch, [node, 0x100]).status, status(1))
    XCTAssertEqual(c.call(TarwinCall.nodeWatch, [node, 0x200]).status, status(1))
    let watch = c.call(TarwinCall.nodeWatch, [node, 0x04])
    XCTAssertEqual(watch.status, 0)
    XCTAssertTrue(c.close(watch.first))

    // A scatter list is at most 1024 entries and itself inside user memory:
    // past the cap or outside the range is malformed input, and nothing is
    // submitted either way.
    let file = open(&c, node, mode: 3).result0
    func refusedWrite(_ list: UInt64, _ count: UInt64, line: UInt = #line) {
      c.key += 1
      XCTAssertEqual(
        c.call(TarwinCall.fileWrite, [file, 0, list, count, c.port, c.key]).status,
        status(1), line: line)
      XCTAssertNil(c.take(), "a refused write posts no completion", line: line)
    }
    refusedWrite(2048, 1025)
    refusedWrite(0x2_0000_0000, 1)
    refusedWrite(0, 1)
    XCTAssertEqual(c.submit(TarwinCall.nodeInfo, [node, c.address(8192), 128]).error, 0)
    XCTAssertEqual(load(c, 8200, as: UInt64.self), 0, "no byte landed anywhere")
    XCTAssertEqual(write(&c, file, Array("ok".utf8), at: 0).error, 0)
    XCTAssertEqual(read(&c, file, 2, at: 0).1, Array("ok".utf8))
  }


  func testMalformedNamespaceBitsCannotCreateDeleteOrRenameDirectly() {
    var c = Caller(CallHost())
    let root = c.root()
    let directory = create(&c, root, "direct", directory: true).result0
    XCTAssertNotEqual(directory, 0)

    // An unknown direct number cannot fall through into file-open's shape,
    // and a truncated create cannot index the completion words it lacks.
    // Neither reserves nor posts a completion.
    var unknown = NamespaceOutcome.submitted
    [directory, 1, c.port, c.key + 1].withUnsafeBufferPointer { words in
      unknown = c.namespace.context.forward(number: .max, words: words)
    }
    XCTAssertEqual(unknown, .invalidArgument)
    var truncated = NamespaceOutcome.submitted
    let truncatedName = c.put("truncated", at: 2304)
    [directory, truncatedName, 9, 0, 0, all, c.port].withUnsafeBufferPointer { words in
      truncated = c.namespace.context.forward(number: TarwinCall.nodeCreate, words: words)
    }
    XCTAssertEqual(truncated, .invalidArgument)
    XCTAssertNil(c.take())
    XCTAssertEqual(lookup(&c, root, "direct/truncated").error, 20)

    // Lookup admits RIGHTS_SAME as its one symbolic rights value; wider bits
    // are malformed. SharedContainer.open has no symbolic spelling at all:
    // the sentinel cannot become the container root's full rights beneath
    // the provider.
    XCTAssertEqual(forward(&c, TarwinCall.nodeLookup, [directory, 0, 0, 1 << 15]).error, 1)
    let same = forward(&c, TarwinCall.nodeLookup, [directory, 0, 0, .max])
    XCTAssertEqual(same.error, 0)
    XCTAssertNotEqual(same.result0, 0)
    c.host.containers["group.direct"] = .found(
      FileRoot(volume: CallHost.volume, mount: CallHost.mount, object: 1, rights: all))
    let containerID = c.put("group.direct", at: 2560)
    let containerBytes = UInt64("group.direct".utf8.count)
    XCTAssertEqual(
      forward(&c, TarwinCall.sharedContainerOpen, [containerID, containerBytes, .max]).error, 1)
    XCTAssertEqual(
      forward(&c, TarwinCall.sharedContainerOpen, [containerID, containerBytes, all]).error, 0)

    // CreateKind is file (0) or directory (1). Create options are exclusive
    // in bit 0 and open-existing in bit 1, with their conjunction invalid.
    let kindAt = c.put("badkind", at: 256)
    XCTAssertEqual(
      forward(&c, TarwinCall.nodeCreate, [directory, kindAt, 7, 2, 0, all]).error, 1)
    XCTAssertEqual(lookup(&c, root, "direct/badkind").error, 20)
    let contradictoryName = c.put("contradictory", at: 1536)
    XCTAssertEqual(
      forward(&c, TarwinCall.nodeCreate, [directory, contradictoryName, 13, 0, 3, all]).error, 1)
    let wideOptionsName = c.put("wideoptions", at: 1792)
    XCTAssertEqual(
      forward(&c, TarwinCall.nodeCreate, [directory, wideOptionsName, 11, 0, 4, all]).error, 1)
    let sameRightsName = c.put("samerights", at: 1280)
    XCTAssertEqual(
      forward(&c, TarwinCall.nodeCreate, [directory, sameRightsName, 10, 0, 0, .max]).error, 1)
    XCTAssertEqual(lookup(&c, root, "direct/contradictory").error, 20)
    XCTAssertEqual(lookup(&c, root, "direct/wideoptions").error, 20)
    XCTAssertEqual(lookup(&c, root, "direct/samerights").error, 20)
    let badRightsName = c.put("badrights", at: 2048)
    XCTAssertEqual(
      forward(&c, TarwinCall.nodeCreate, [directory, badRightsName, 9, 0, 0, 1 << 15]).error, 1)
    XCTAssertEqual(lookup(&c, root, "direct/badrights").error, 20)

    // Delete mode bits are recursive in bit 0 and permanent in bit 1. A wider
    // bit cannot widen the operation into recursive deletion or anything else.
    let doomed = create(&c, directory, "doomed").result0
    let doomedName = c.put("doomed", at: 512)
    XCTAssertNotEqual(doomed, 0)
    XCTAssertEqual(forward(&c, TarwinCall.nodeDelete, [directory, doomedName, 6, 4]).error, 1)
    XCTAssertEqual(lookup(&c, root, "direct/doomed").error, 0)

    // Rename mode bits are replace and exchange without their contradictory
    // conjunction. Neither a wide bit nor bit pair 3 changes the namespace.
    let from = c.put("doomed", at: 768)
    let to = c.put("moved", at: 1024)
    XCTAssertEqual(forward(&c, TarwinCall.nodeRename, [directory, from, 6, directory, to, 5, 4]).error, 1)
    XCTAssertEqual(forward(&c, TarwinCall.nodeRename, [directory, from, 6, directory, to, 5, 3]).error, 1)
    XCTAssertEqual(lookup(&c, root, "direct/doomed").error, 0)
    XCTAssertEqual(lookup(&c, root, "direct/moved").error, 20)
    XCTAssertEqual(c.submit(TarwinCall.nodeRename, [directory, from, 6, directory, to, 5, 1]).error, 0)
    XCTAssertEqual(lookup(&c, root, "direct/moved").error, 0)
  }

  func testMalformedFileControlsCannotSyncAllocateCloneOrLockDirectly() {
    var c = Caller(CallHost())
    let root = c.root()
    let node = create(&c, root, "controlled").result0
    let file = open(&c, node, mode: 3).result0
    let other = open(&c, node, mode: 3).result0
    let text = Array("control boundary".utf8)
    XCTAssertEqual(write(&c, file, text, at: 0).error, 0)

    // The control number and exact argument count are closed as well: an
    // unknown number cannot fall through into clone's shape, and a truncated
    // lock cannot index a missing completion word. Neither posts completion.
    var unknown = FileIoOutcome.submitted
    [UInt64.max, 0, 0, 0].withUnsafeBufferPointer { words in
      unknown = c.io.context.control(number: .max, words: words)
    }
    XCTAssertEqual(unknown, .invalidArgument)
    var truncated = FileIoOutcome.submitted
    [file, 0, 100, 1, c.port].withUnsafeBufferPointer { words in
      truncated = c.io.context.control(number: TarwinCall.fileLock, words: words)
    }
    XCTAssertEqual(truncated, .invalidArgument)
    XCTAssertNil(c.take())

    // SyncOptions is Data (0) or All (1). A wider direct word is malformed;
    // it is not silently another spelling of TRFS's one publication rule.
    XCTAssertEqual(forwardControl(&c, TarwinCall.fileSync, [file, 2]).error, 1)
    XCTAssertEqual(forwardControl(&c, TarwinCall.fileSync, [file, 0]).error, 0)
    XCTAssertEqual(forwardControl(&c, TarwinCall.fileSync, [file, 1]).error, 0)

    // AllocateOptions occupies bits 0 and 1, and punch-hole plus zero-range
    // is not a mode. Neither a wide bit nor their conjunction changes bytes,
    // length or backing; the exact single modes still run.
    XCTAssertEqual(forwardControl(&c, TarwinCall.fileAllocate, [file, 0, 1, 4]).error, 1)
    XCTAssertEqual(forwardControl(&c, TarwinCall.fileAllocate, [file, 0, 1, 3]).error, 1)
    XCTAssertEqual(c.call(TarwinCall.fileInfo, [file, c.address(8192)]).status, 0)
    XCTAssertEqual(load(c, 8192, as: UInt64.self), UInt64(text.count))
    XCTAssertEqual(read(&c, file, text.count, at: 0).1, text)
    XCTAssertEqual(forwardControl(&c, TarwinCall.fileAllocate, [file, 0, 1, 0]).error, 0)
    XCTAssertEqual(
      forwardControl(&c, TarwinCall.fileAllocate, [file, UInt64(text.count), 1, 2]).error, 0)
    XCTAssertEqual(read(&c, file, text.count, at: 0).1, text)

    // File.clone's destination and source are distinct files at the wire.
    // On native TRFS the volume primitive happens to treat a same-object
    // clone as a no-op, so the object boundary itself must keep the malformed
    // direct call closed rather than inheriting that implementation detail.
    XCTAssertEqual(forwardControl(&c, TarwinCall.fileClone, [file, file]).error, 1)
    let duplicate = c.call(TarwinCall.handleDuplicate, [file, UInt64.max]).first
    XCTAssertNotEqual(duplicate, 0)
    XCTAssertEqual(forwardControl(&c, TarwinCall.fileClone, [file, duplicate]).error, 1)
    XCTAssertEqual(read(&c, file, text.count, at: 0).1, text)
    let copy = open(&c, create(&c, root, "controlled-copy").result0, mode: 3).result0
    XCTAssertEqual(forwardControl(&c, TarwinCall.fileClone, [copy, file]).error, 0)
    XCTAssertEqual(read(&c, copy, text.count, at: 0).1, text)

    // LockMode is Shared or Exclusive. A malformed direct mode must not fall
    // through to the implementation's Boolean split and become a shared lock:
    // an exclusive lock of the same range is still immediately available.
    XCTAssertEqual(forwardControl(&c, TarwinCall.fileLock, [file, 0, 100, 2]).error, 1)
    XCTAssertEqual(c.submit(TarwinCall.fileLock, [other, 0, 100, 1]).error, 0)
    XCTAssertEqual(c.call(TarwinCall.fileUnlock, [other, 0, 100]).status, 0)

    // The exact direct modes continue to mean exactly Shared and Exclusive.
    XCTAssertEqual(forwardControl(&c, TarwinCall.fileLock, [file, 0, 100, 1]).error, 0)
    c.key += 1
    XCTAssertEqual(c.call(TarwinCall.fileLock, [other, 50, 10, 1, c.port, c.key]).status, 0)
    XCTAssertNil(c.take(), "a valid exclusive direct lock still conflicts")
    XCTAssertEqual(c.call(TarwinCall.fileUnlock, [file, 0, 100]).status, 0)
    XCTAssertEqual(c.take()?.key, c.key)
    XCTAssertEqual(c.call(TarwinCall.fileUnlock, [other, 50, 10]).status, 0)
  }

  func testMalformedWatchMasksCannotArmDirectly() {
    var c = Caller(CallHost())
    let root = c.root()
    let node = create(&c, root, "watched").result0
    XCTAssertNotEqual(node, 0)

    // WatchMask is a closed wire space at the object boundary as well as at
    // the provider: event classes in bits 0-4 plus Recursive at bit 8, with
    // at least one event class. A malformed direct mask refuses the call
    // synchronously and mints nothing; a word with bits above bit 31 is the
    // same refusal rather than a trapped narrowing conversion.
    func refused(_ mask: UInt64, line: UInt = #line) {
      let (outcome, handle) = c.namespace.context.watch(node: node, mask: mask)
      XCTAssertEqual(outcome, .invalidArgument, line: line)
      XCTAssertEqual(handle, 0, "a refused watch mints no handle", line: line)
    }
    refused(0)
    refused(UInt64(TrfsWatchMask.recursive))
    refused(0x200)
    refused(1 << 9 | UInt64(TrfsWatchMask.created))
    refused(1 << 32)
    refused(UInt64(TrfsWatchMask.created) | 1 << 32)
    refused(.max)

    // The exact direct space still arms: every event class alone, and
    // Recursive only together with one on a directory.
    let (plainOutcome, plain) = c.namespace.context.watch(
      node: node, mask: UInt64(TrfsWatchMask.created))
    XCTAssertNil(plainOutcome)
    XCTAssertNotEqual(plain, 0)
    XCTAssertTrue(c.close(plain))
    let directory = create(&c, root, "watched-dir", directory: true).result0
    let (deepOutcome, deep) = c.namespace.context.watch(
      node: directory, mask: UInt64(TrfsWatchMask.created | TrfsWatchMask.recursive))
    XCTAssertNil(deepOutcome)
    XCTAssertNotEqual(deep, 0)

    // A watch refused by the boundary never took a queue or posted an event:
    // the armed recursive watch hears exactly the next real change.
    XCTAssertEqual(create(&c, directory, "inside").error, 0)
    let read = c.call(TarwinCall.watchRead, [deep, c.address(8192), 512])
    XCTAssertEqual(read.status, 0)
    XCTAssertGreaterThan(read.first, 0)
    XCTAssertTrue(c.close(deep))
  }
}

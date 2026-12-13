import TRFS
import TarwinDevice
import TarwinFsWire
import TarwinIPC
import XCTest

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

private func nanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// A small file-system server used to drive the kernel mount's long-poll
/// watch subscription. Ordinary requests are answered at once; a watch
/// request is held until the test queues event bytes, or answered
/// unsupported when the server does not offer the service.
private final class WatchServer {
  enum Mode {
    case events
    case unsupported
  }

  var requests: RingEndpoint
  var replies: RingEndpoint
  var pendingWatch: TRFS.FsRecord?
  var payloads: [[UInt8]] = []
  var mode = Mode.events
  var seen: [TRFS.FsRecord] = []
  var xattrs: [UInt64: [[UInt8]: [UInt8]]] = [:]
  var links: [UInt64: [UInt8]] = [:]
  var fileNodes: Set<UInt64> = []
  var hardLinkNames: [[UInt8]] = []
  var nextNode: UInt64 = 100
  /// The node a lookup answers, including zero when a test makes the server
  /// answer a malformed node number. Nil is an ordinary missing name.
  var lookupNode: UInt64?
  /// When set, the exact malformed or controlled list stream to return.
  var listXattrBytes: [UInt8]?
  /// Positional file bytes and the number of read requests to answer before
  /// the next one fails with `io`.
  var fileBytes: [UInt8] = []
  var readRequests = 0
  var failAfterReads: Int?
  var readsUnsupported = true

  init(requests: consuming RingEndpoint, replies: consuming RingEndpoint) {
    self.requests = requests
    self.replies = replies
  }

  private func reply(_ request: TRFS.FsRecord, status: FsStatus, produced: UInt32) -> Bool {
    guard let reply = FsReply(
      epoch: 17, id: request.id, status: status, produced: status == .ok ? produced : 0)
    else { return false }
    if case .transferred = replies.push(reply.record()) { return true }
    return false
  }

  private func write(_ bytes: [UInt8], for request: TRFS.FsRecord, link: WatchServerLink) -> Bool {
    guard let share = link.granted[request.output], share.writable,
      bytes.count <= Int(share.length)
    else { return false }
    let buffer: UnsafeMutableRawBufferPointer
    switch request.output {
    case 2: buffer = link.output
    case 3: buffer = link.watch
    default: return false
    }
    for (index, byte) in bytes.enumerated() { buffer[index] = byte }
    return true
  }

  private func inputBytes(for request: TRFS.FsRecord, link: WatchServerLink) -> [UInt8]? {
    guard request.input == 1, let share = link.granted[request.input], !share.writable,
      share.length == request.inputBytes, Int(request.inputBytes) <= link.input.count
    else { return nil }
    return (0..<Int(request.inputBytes)).map { link.input[$0] }
  }

  private func finishWatch(_ request: TRFS.FsRecord, link: WatchServerLink) -> Bool {
    pendingWatch = nil
    if mode == .unsupported { return reply(request, status: .unsupported, produced: 0) }
    guard !payloads.isEmpty else { return false }
    let bytes = payloads.removeFirst()
    guard write(bytes, for: request, link: link) else { return false }
    return reply(request, status: .ok, produced: UInt32(bytes.count))
  }

  /// Consume one request or produce one ready reply. False is server loss.
  func step(link: WatchServerLink) -> Bool {
    if let watch = pendingWatch, mode == .unsupported || !payloads.isEmpty {
      return finishWatch(watch, link: link)
    }
    var wire = RingRecord()
    switch requests.pop(into: &wire) {
    case .wait: return true
    case .transferred: break
    default: return false
    }
    guard let request = TRFS.FsRecord(record: wire) else { return false }
    seen.append(request)
    switch request.op {
    case .watch:
      pendingWatch = request
      return true
    case .sync:
      return reply(request, status: .ok, produced: 0)
    case .getAttributes:
      let type: FsNodeType =
        fileNodes.contains(request.node) ? .file : links[request.node] == nil ? .directory : .symlink
      guard let entry = TarwinFsWire.FsEntry(
        id: request.node, size: type == .file ? UInt64(fileBytes.count) : 0, type: type, name: [])
      else { return false }
      let bytes = entry.bytes()
      guard write(bytes, for: request, link: link) else { return false }
      return reply(request, status: .ok, produced: UInt32(bytes.count))
    case .lookup:
      guard let input = inputBytes(for: request, link: link), !input.isEmpty
      else { return reply(request, status: .invalid, produced: 0) }
      guard let id = lookupNode else { return reply(request, status: .notFound, produced: 0) }
      var bytes = [UInt8](repeating: 0, count: 8)
      for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: id >> (index * 8)) }
      guard write(bytes, for: request, link: link) else { return false }
      return reply(request, status: .ok, produced: UInt32(bytes.count))
    case .link:
      guard let input = inputBytes(for: request, link: link), !input.isEmpty,
        !input.contains(0), !input.contains(UInt8(ascii: "/")), fileNodes.contains(request.node),
        request.other == 1
      else { return reply(request, status: .invalid, produced: 0) }
      hardLinkNames.append(input)
      return reply(request, status: .ok, produced: 0)
    case .symbolicLink:
      guard let input = inputBytes(for: request, link: link),
        let separator = input.firstIndex(of: 0), separator != input.startIndex,
        separator + 1 < input.endIndex
      else { return reply(request, status: .invalid, produced: 0) }
      let id = nextNode
      nextNode += 1
      links[id] = Array(input[(separator + 1)...])
      var bytes = [UInt8](repeating: 0, count: 8)
      for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: id >> (index * 8)) }
      guard write(bytes, for: request, link: link) else { return false }
      return reply(request, status: .ok, produced: UInt32(bytes.count))
    case .read:
      readRequests += 1
      if readsUnsupported { return reply(request, status: .unsupported, produced: 0) }
      if let failAfterReads, readRequests > failAfterReads {
        return reply(request, status: .io, produced: 0)
      }
      guard request.offset <= UInt64(fileBytes.count) else {
        return reply(request, status: .ok, produced: 0)
      }
      let start = Int(request.offset)
      let count = min(Int(request.outputBytes), fileBytes.count - start)
      guard write(Array(fileBytes[start..<(start + count)]), for: request, link: link)
      else { return false }
      return reply(request, status: .ok, produced: UInt32(count))
    case .readLink:
      guard let target = links[request.node] else {
        return reply(request, status: .invalid, produced: 0)
      }
      guard target.count <= Int(request.outputBytes) else {
        return reply(request, status: .noSpace, produced: 0)
      }
      guard write(target, for: request, link: link) else { return false }
      return reply(request, status: .ok, produced: UInt32(target.count))
    case .getXattr:
      guard let input = inputBytes(for: request, link: link), !input.isEmpty,
        !input.contains(0)
      else { return reply(request, status: .invalid, produced: 0) }
      guard let value = xattrs[request.node]?[input] else {
        return reply(request, status: .notFound, produced: 0)
      }
      guard value.count <= Int(request.outputBytes) else {
        return reply(request, status: .noSpace, produced: 0)
      }
      guard write(value, for: request, link: link) else { return false }
      return reply(request, status: .ok, produced: UInt32(value.count))
    case .setXattr:
      guard let input = inputBytes(for: request, link: link),
        let separator = input.firstIndex(of: 0), separator != input.startIndex
      else { return reply(request, status: .invalid, produced: 0) }
      let name = Array(input[..<separator])
      let value = Array(input[(separator + 1)...])
      xattrs[request.node, default: [:]][name] = value
      return reply(request, status: .ok, produced: 0)
    case .listXattr:
      let packed: [UInt8]
      if let listXattrBytes {
        packed = listXattrBytes
      } else {
        let names = (xattrs[request.node] ?? [:]).keys.sorted {
          $0.lexicographicallyPrecedes($1)
        }
        packed = names.flatMap { $0 + [0] }
      }
      guard packed.count <= Int(request.outputBytes) else {
        return reply(request, status: .noSpace, produced: 0)
      }
      guard write(packed, for: request, link: link) else { return false }
      return reply(request, status: .ok, produced: UInt32(packed.count))
    case .removeXattr:
      guard let input = inputBytes(for: request, link: link), !input.isEmpty,
        !input.contains(0)
      else { return reply(request, status: .invalid, produced: 0) }
      guard xattrs[request.node]?[input] != nil else {
        return reply(request, status: .notFound, produced: 0)
      }
      xattrs[request.node]?[input] = nil
      return reply(request, status: .ok, produced: 0)
    default:
      return reply(request, status: .unsupported, produced: 0)
    }
  }
}

private final class WatchServerLink: FsServerLink {
  struct Event {
    var mask: UInt16
    var object: UInt64
    var node: UInt64
    var cookie: UInt16
    var name: [UInt8]
  }

  let server: WatchServer
  let input: UnsafeMutableRawBufferPointer
  let output: UnsafeMutableRawBufferPointer
  let watch: UnsafeMutableRawBufferPointer
  var granted: [UInt64: FsShare] = [:]
  var refusedGrants: Set<UInt64> = []
  /// Grant attempts made while the link lived, and the first attempt to
  /// refuse: a walk that needs several requests can be cut in the middle.
  var grantAttempts = 0
  var refuseAfter: Int?
  var events: [Event] = []
  var overflows = 0
  var waits = 0
  var live = true

  init(
    server: WatchServer, input: UnsafeMutableRawBufferPointer,
    output: UnsafeMutableRawBufferPointer, watch: UnsafeMutableRawBufferPointer
  ) {
    self.server = server
    self.input = input
    self.output = output
    self.watch = watch
  }

  func grant(_ share: FsShare) -> Bool {
    guard live else { return false }
    grantAttempts += 1
    if let refuseAfter, grantAttempts >= refuseAfter { return false }
    guard !refusedGrants.contains(share.id) else { return false }
    granted[share.id] = share
    return true
  }
  func revoke(input: UInt64, output: UInt64) -> Bool {
    granted[input] = nil
    granted[output] = nil
    return true
  }
  func notify() {}
  func wait() -> Bool {
    waits += 1
    return live && server.step(link: self)
  }
  func watchEvent(
    mask: UInt16, object: UInt64, node: UInt64, cookie: UInt16,
    name: UnsafeBufferPointer<UInt8>
  ) {
    events.append(Event(mask: mask, object: object, node: node, cookie: cookie, name: Array(name)))
  }
  func watchOverflow() { overflows += 1 }
}

private func serverEvent(
  mask: UInt16, object: UInt64, node: UInt64, cookie: UInt16 = 0, name: [UInt8] = []
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 24 + name.count + 8)
  let produced = bytes.withUnsafeMutableBufferPointer { output in
    name.withUnsafeBufferPointer { name in
      FsWatchEvent.encode(
        into: output, mask: mask, node: node, object: object, cookie: cookie, name: name)
    }
  }
  guard let produced else { return [] }
  return Array(bytes[..<produced])
}

private func withServerVolume(
  mode: WatchServer.Mode = .events,
  _ body: (inout ServerVolume<WatchServerLink>, WatchServer, WatchServerLink) throws -> Void
) throws {
  let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
  defer { raw.deallocate() }
  let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 80)
  slots.initialize(repeating: FsPendingSlot())
  defer { slots.deallocate() }
  let input = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 8)
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let watch = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 8)
  let walkBytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: TrfsWalkStorage.byteCount, alignment: 8)
  defer {
    input.deallocate()
    output.deallocate()
    watch.deallocate()
    walkBytes.deallocate()
  }
  for buffer in [input, output, watch] {
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
  }
  let ring = IoRingMapping(initializing: raw, count: 64, stride: 64)!
  let session = FsRingSession(
    volume: 9, epoch: 17, slots: slots,
    requests: ring.endpoint(completion: false, producer: true)!,
    replies: ring.endpoint(completion: true, producer: false)!)!
  let server = WatchServer(
    requests: ring.endpoint(completion: false, producer: false)!,
    replies: ring.endpoint(completion: true, producer: true)!)
  server.mode = mode
  let link = WatchServerLink(server: server, input: input, output: output, watch: watch)
  var volume = ServerVolume(
    session: session, root: 1, link: link,
    input: FsStage(id: 1, backing: 40, offset: 0, bytes: input)!,
    output: FsStage(id: 2, backing: 41, offset: 0, bytes: output)!,
    walk: TrfsWalkStorage(bytes: walkBytes)!,
    watch: FsStage(id: 3, backing: 42, offset: 0, bytes: watch)!)!
  try body(&volume, server, link)
}

final class ServerWatchTests: XCTestCase {
  /// A multi-request positional range is validated as one caller range.
  /// Without that preflight the first transfer-sized piece can be published
  /// before arithmetic for the next piece discovers that the whole write
  /// would cross the maximum representable file length.
  func testPositionalRangesAreValidatedBeforeTheFirstWireRequest() throws {
    try withServerVolume { volume, server, _ in
      // The first 1,024-byte piece of this write would itself end exactly at
      // UInt64.max. Only the 1,025th byte crosses the representable length,
      // so per-piece validation would publish a prefix (and its next position
      // would even collide with the append sentinel) before failing.
      let writeBytes = [UInt8](repeating: 0xa5, count: 1025)
      let writeResult = writeBytes.withUnsafeBytes {
        volume.write(volume.root, at: .max - 1024, from: $0)
      }
      guard case .failure(.invalid) = writeResult else {
        XCTFail("a write crossing the u64 file-length end must be invalid: \(writeResult)")
        return
      }
      XCTAssertFalse(server.seen.contains { $0.op == .write }, "an invalid write published a prefix")

      // Reads may address the EOF position UInt64.max, but no requested byte
      // position beyond it exists. This 1,026-byte range needs one; its first
      // transfer-sized piece is representable, so only whole-range preflight
      // prevents that piece reaching the wire.
      var readBytes = [UInt8](repeating: 0, count: 1026)
      let readResult = readBytes.withUnsafeMutableBytes {
        volume.read(volume.root, at: .max - 1024, into: $0)
      }
      guard case .failure(.invalid) = readResult else {
        XCTFail("a read outside the u64 byte-position space must be invalid: \(readResult)")
        return
      }
      XCTAssertFalse(server.seen.contains { $0.op == .read }, "an invalid read issued a wire request")

      // One byte at UInt64.max - 1 is the final byte of a maximum-size file:
      // it is representable and therefore reaches the server (this test
      // server's unsupported answer is evidence only that the wire request
      // was formed).
      let finalByte = [UInt8]([7])
      let finalResult = finalByte.withUnsafeBytes {
        volume.write(volume.root, at: .max - 1, from: $0)
      }
      guard case .failure(.status(.unsupported)) = finalResult else {
        XCTFail("the representable final-byte write did not reach the server: \(finalResult)")
        return
      }
      let writes = server.seen.filter { $0.op == .write }
      XCTAssertEqual(writes.count, 1)
      XCTAssertEqual(writes.first?.offset, UInt64.max - 1)

      // UInt64.max is not a read append sentinel: one byte there is an
      // ordinary EOF-position read and is a valid wire request.
      var eofByte = [UInt8](repeating: 0, count: 1)
      let eofResult = eofByte.withUnsafeMutableBytes {
        volume.read(volume.root, at: .max, into: $0)
      }
      guard case .failure(.status(.unsupported)) = eofResult else {
        XCTFail("the representable EOF-position read did not reach the server: \(eofResult)")
        return
      }
      let reads = server.seen.filter { $0.op == .read }
      XCTAssertEqual(reads.count, 1)
      XCTAssertEqual(reads.first?.offset, UInt64.max)
    }
  }

  /// A read is short only at end-of-file. A server failure after an earlier
  /// transfer-sized piece is the read's failure, never EOF evidence.
  func testAReadErrorAfterATransferPieceIsFailureNotEOF() throws {
    try withServerVolume { volume, server, _ in
      server.readsUnsupported = false
      server.fileBytes = [UInt8](repeating: 0x5a, count: 2048)
      server.failAfterReads = 1
      var bytes = [UInt8](repeating: 0, count: 2048)
      let failed = bytes.withUnsafeMutableBytes {
        volume.read(volume.root, at: 0, into: $0)
      }
      guard case .failure(.status(.io)) = failed else {
        XCTFail("a server failure after one piece became a short read: \(failed)")
        return
      }
      XCTAssertEqual(server.seen.filter { $0.op == .read }.count, 2)

      server.failAfterReads = nil
      server.fileBytes = [UInt8](repeating: 0x5a, count: 1500)
      let eof = bytes.withUnsafeMutableBytes {
        volume.read(volume.root, at: 0, into: $0)
      }
      guard case .success(let count) = eof else {
        XCTFail("an end-of-file short read failed: \(eof)")
        return
      }
      XCTAssertEqual(count, 1500)
    }
  }

  /// Allocate mode bits are a closed wire space even though the input is a
  /// share payload rather than fixed-record fields. The client boundary must
  /// not ask a server what an undefined combination means.
  func testAllocateRejectsUndefinedModesBeforeTheWire() throws {
    try withServerVolume { volume, server, _ in
      XCTAssertEqual(volume.allocate(volume.root, at: 0, length: 1, options: 3), .invalid)
      XCTAssertEqual(volume.allocate(volume.root, at: 0, length: 1, options: 4), .invalid)
      XCTAssertEqual(
        volume.allocate(volume.root, at: .max, length: 1, options: TrfsAllocateOptions.zeroRange),
        .invalid)
      XCTAssertFalse(server.seen.contains { $0.op == .allocate })
    }
  }

  func testRefusedOutputGrantWithdrawsTheInputStage() throws {
    try withServerVolume { volume, server, link in
      link.refusedGrants.insert(2)
      let result = [UInt8]("file".utf8).withUnsafeBytes {
        volume.create(in: volume.root, name: $0, directory: false)
      }
      guard case .failure(.unmounted) = result else {
        XCTFail("a refused output grant must end the volume: \(result)")
        return
      }
      XCTAssertNil(link.granted[1], "the already granted input stage was not withdrawn")
      XCTAssertFalse(server.seen.contains { $0.op == .create }, "no request reached the server")
      XCTAssertTrue(volume.lost)
    }
  }

  func testRefusedInputGrantOfAWalkPublishesNothing() throws {
    try withServerVolume { volume, server, link in
      server.lookupNode = 7
      link.refuseAfter = 1
      let result = [UInt8]("a/b".utf8).withUnsafeBytes {
        volume.lookup(from: volume.root, relative: $0, followLinks: true)
      }
      XCTAssertEqual(result, .unmounted, "a refused input grant must end the walk")
      XCTAssertTrue(link.granted.isEmpty, "no stage access may outlive the refused walk")
      XCTAssertFalse(server.seen.contains { $0.op == .lookup }, "no request reached the server")
      XCTAssertTrue(volume.lost)
    }
  }

  func testRefusedOutputGrantMidWalkWithdrawsTheInputStage() throws {
    try withServerVolume { volume, server, link in
      server.lookupNode = 7
      // The first lookup and the attributes of its answer publish and
      // complete: attempts 1 to 3. The second lookup's input share is
      // attempt 4; its output share, attempt 5, is refused.
      link.refuseAfter = 5
      let result = [UInt8]("a/b".utf8).withUnsafeBytes {
        volume.lookup(from: volume.root, relative: $0, followLinks: true)
      }
      XCTAssertEqual(result, .unmounted, "a refused output grant must end the walk")
      XCTAssertTrue(
        link.granted.isEmpty,
        "the input stage granted for the interrupted request was not withdrawn")
      XCTAssertEqual(server.seen.filter { $0.op == .lookup }.count, 1)
      XCTAssertEqual(server.seen.filter { $0.op == .getAttributes }.count, 1)
      XCTAssertTrue(volume.lost)
    }
  }

  func testMintingAWatchArmsTheLazyServerSubscription() throws {
    try withServerVolume { volume, server, _ in
      let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
      defer { backing.deallocate() }
      let root = volume.rootNode(rights: TrfsRights.namespaceMask)!
      switch volume.watch(
        node: root, mask: TrfsWatchMask.created, storage: backing.bindMemory(to: UInt8.self))
      {
      case .failure(let error): XCTFail("watch failed: \(error)")
      case .success: break
      }
      XCTAssertFalse(server.seen.contains { $0.op == .watch }, "the subscription is lazy")
      XCTAssertNil(volume.sync(volume.root))
      XCTAssertEqual(server.seen.filter { $0.op == .watch }.count, 1)
      XCTAssertEqual(server.seen.first { $0.op == .watch }?.node, 1)
    }
  }

  func testServerWatchEventsAreDeliveredAndTheSubscriptionIsRearmed() throws {
    try withServerVolume { volume, server, link in
      XCTAssertTrue(volume.armServerWatch())
      XCTAssertNil(volume.sync(volume.root))
      XCTAssertEqual(server.seen.filter { $0.op == .watch }.count, 1)

      server.payloads.append(
        serverEvent(
          mask: FsWatchEventMask.created, object: 1, node: 44, name: Array("outside".utf8)))
      XCTAssertNil(volume.sync(volume.root))
      XCTAssertEqual(link.events.count, 1)
      XCTAssertEqual(link.events[0].mask, FsWatchEventMask.created)
      XCTAssertEqual(link.events[0].object, 1)
      XCTAssertEqual(link.events[0].node, 44)
      XCTAssertEqual(link.events[0].cookie, 0)
      XCTAssertEqual(link.events[0].name, Array("outside".utf8))

      // The re-armed subscription is consumed as a long poll before the
      // next operation; it does not answer that operation itself.
      XCTAssertNil(volume.sync(volume.root))
      XCTAssertEqual(server.seen.filter { $0.op == .watch }.count, 2)
      XCTAssertEqual(link.events.count, 1)
      XCTAssertEqual(link.overflows, 0)
    }
  }

  func testServerWatchOverflowIsDeliveredAsARescan() throws {
    try withServerVolume { volume, server, link in
      XCTAssertTrue(volume.armServerWatch())
      XCTAssertNil(volume.sync(volume.root))
      var overflow = [UInt8](repeating: 0, count: 24)
      let produced = overflow.withUnsafeMutableBufferPointer {
        FsWatchEvent.encodeOverflow(into: $0)
      }
      XCTAssertEqual(produced, 24)
      server.payloads.append(overflow)
      XCTAssertNil(volume.sync(volume.root))
      XCTAssertEqual(link.overflows, 1)
      XCTAssertTrue(link.events.isEmpty)
    }
  }

  /// The composition can service a signalled long-poll completion without
  /// manufacturing an ordinary operation. The poll itself never waits: the
  /// server runs independently here, exactly as a pump that waited on its
  /// copied link outside the mount lock would observe it.
  func testServerWatchPollServicesCompletionWithoutAnOrdinaryOperation() throws {
    try withServerVolume { volume, server, link in
      XCTAssertEqual(volume.pollServerWatch(), .inactive)
      XCTAssertTrue(volume.armServerWatch())
      XCTAssertEqual(volume.pollServerWatch(), .waiting)
      XCTAssertEqual(link.waits, 0, "the nonblocking pump must not sleep in the mount lock")
      XCTAssertNil(server.pendingWatch, "the server has not even consumed the request")

      XCTAssertTrue(server.step(link: link))
      XCTAssertNotNil(server.pendingWatch)
      XCTAssertEqual(volume.pollServerWatch(), .waiting)
      server.payloads.append(
        serverEvent(mask: FsWatchEventMask.modified, object: 1, node: 44, name: Array("polled".utf8)))
      XCTAssertTrue(server.step(link: link))
      XCTAssertEqual(volume.pollServerWatch(), .completed)
      XCTAssertEqual(link.waits, 0)
      XCTAssertEqual(link.events.count, 1)
      XCTAssertEqual(link.events[0].mask, FsWatchEventMask.modified)
      XCTAssertEqual(link.events[0].name, Array("polled".utf8))
      XCTAssertNil(server.pendingWatch, "the completion was consumed")
      XCTAssertEqual(volume.pollServerWatch(), .waiting, "the subscription re-armed")

      XCTAssertTrue(server.step(link: link))
      var overflow = [UInt8](repeating: 0, count: 24)
      XCTAssertEqual(
        overflow.withUnsafeMutableBufferPointer { FsWatchEvent.encodeOverflow(into: $0) }, 24)
      server.payloads.append(overflow)
      XCTAssertTrue(server.step(link: link))
      XCTAssertEqual(volume.pollServerWatch(), .completed)
      XCTAssertEqual(link.overflows, 1)
      XCTAssertEqual(volume.memoryEpoch, 1)
    }
  }

  /// A server that ends the optional service leaves nothing for the pump to
  /// do, without faulting the volume.
  func testServerWatchPollBecomesInactiveWhenTheServiceEnds() throws {
    try withServerVolume(mode: .unsupported) { volume, server, link in
      XCTAssertTrue(volume.armServerWatch())
      XCTAssertTrue(server.step(link: link))
      XCTAssertTrue(server.step(link: link))
      XCTAssertEqual(volume.pollServerWatch(), .completed)
      XCTAssertEqual(volume.pollServerWatch(), .inactive)
      XCTAssertNil(volume.sync(volume.root), "unsupported watch service is not volume damage")
    }
  }

  /// Malformed long-poll bytes are server damage through the pump too, not
  /// only when an ordinary operation happens to pass.
  func testServerWatchPollRejectsMalformedEventBytes() throws {
    try withServerVolume { volume, server, link in
      XCTAssertTrue(volume.armServerWatch())
      XCTAssertTrue(server.step(link: link))
      server.payloads.append([1, 2, 3])
      XCTAssertTrue(server.step(link: link))
      XCTAssertEqual(volume.pollServerWatch(), .unmounted)
      XCTAssertTrue(volume.lost)
    }
  }

  /// Polling a live but unanswered subscription is one ring attempt,
  /// however many subscriptions and completions came before.
  func testServerWatchPollDoesNotSlowWithSubscriptionHistory() throws {
    try withServerVolume { volume, server, link in
      XCTAssertTrue(volume.armServerWatch())
      XCTAssertTrue(server.step(link: link))
      func round(_ volume: inout ServerVolume<WatchServerLink>, _ count: Int) -> UInt64 {
        var best = UInt64.max
        for _ in 0..<5 {
          let start = nanoseconds()
          for _ in 0..<count { XCTAssertEqual(volume.pollServerWatch(), .waiting) }
          best = min(best, (nanoseconds() - start) / UInt64(count))
        }
        return best
      }
      let early = round(&volume, 2_000)
      for index in 0..<2_000 {
        server.payloads.append(
          serverEvent(mask: FsWatchEventMask.modified, object: 1, node: UInt64(index + 1)))
        XCTAssertTrue(server.step(link: link))
        XCTAssertEqual(volume.pollServerWatch(), .completed)
        XCTAssertTrue(server.step(link: link))
      }
      let late = round(&volume, 2_000)
      print("server watch poll: \(early) ns before and \(late) ns after 2000 completed subscriptions")
      XCTAssertLessThan(late, early * 6 + 1_000)
    }
  }

  func testUnsupportedServerIsNeverAskedAgain() throws {
    try withServerVolume(mode: .unsupported) { volume, server, _ in
      XCTAssertTrue(volume.armServerWatch())
      XCTAssertNil(volume.sync(volume.root))
      XCTAssertEqual(server.seen.filter { $0.op == .watch }.count, 1)
      XCTAssertNil(volume.sync(volume.root))
      XCTAssertNil(volume.sync(volume.root))
      XCTAssertEqual(server.seen.filter { $0.op == .watch }.count, 1)
      XCTAssertEqual(server.seen.filter { $0.op == .sync }.count, 3)
    }
  }

  func testMalformedServerEventStreamEndsTheVolume() throws {
    try withServerVolume { volume, server, _ in
      XCTAssertTrue(volume.armServerWatch())
      XCTAssertNil(volume.sync(volume.root))
      server.payloads.append([1, 2, 3])
      XCTAssertEqual(volume.sync(volume.root), .unmounted)
      XCTAssertTrue(volume.lost)
      XCTAssertEqual(volume.sync(volume.root), .unmounted)
    }
  }

  /// The kernel mount speaks Appendix A.5's symlink operations: creation is
  /// one exact `name 0 target` request, the private input stage is scrubbed,
  /// and reading returns the link's own exact bytes without resolving them.
  func testServerSymlinkRoundTripThroughKernelMount() throws {
    try withServerVolume { volume, server, link in
      let nameBytes = Array("ticket-link".utf8)
      let targetBytes = Array("../documents/ticket".utf8)
      let made: Result<UInt64, ServerVolumeError> = nameBytes.withUnsafeBytes { name in
        targetBytes.withUnsafeBytes { target in
          volume.createSymlink(in: volume.root, name: name, target: target)
        }
      }
      let id: UInt64
      switch made {
      case .failure(let error): XCTFail("symbolicLink failed: \(error)"); return
      case .success(let node): id = node
      }
      let record = server.seen.last
      XCTAssertEqual(record?.op, .symbolicLink)
      XCTAssertEqual(record?.node, volume.root)
      XCTAssertEqual(record?.inputBytes, UInt32(nameBytes.count + 1 + targetBytes.count))
      for index in 0..<(nameBytes.count + 1 + targetBytes.count) {
        XCTAssertEqual(link.input[index], 0, "creation input left at \(index)")
      }
      XCTAssertEqual(server.links[id], targetBytes)

      let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 1)
      defer { output.deallocate() }
      switch volume.readLink(id, into: output) {
      case .failure(let error): XCTFail("readLink failed: \(error)")
      case .success(let count):
        XCTAssertEqual(count, targetBytes.count)
        XCTAssertEqual(Array(UnsafeRawBufferPointer(output).prefix(count)), targetBytes)
      }
      XCTAssertEqual(server.seen.last?.op, .readLink)

      let short = UnsafeMutableRawBufferPointer.allocate(byteCount: targetBytes.count - 1, alignment: 1)
      defer { short.deallocate() }
      guard case .failure(.status(.noSpace)) = volume.readLink(id, into: short) else {
        XCTFail("a short target buffer did not answer noSpace")
        return
      }
    }
  }

  /// The namespace surface applies the same capability and target rules as
  /// TRFS before the server is asked: Create mints the link node, Read reads
  /// its contents, and invalid or unauthorized input publishes nothing.
  func testServerSymlinkNamespaceRules() throws {
    try withServerVolume { volume, server, _ in
      let root = volume.rootNode(rights: TrfsRights.namespaceMask)!
      let nameBytes = Array("lane".utf8)
      let targetBytes = Array("inside/copy".utf8)
      let made: Result<TrfsNodeCapability, TrfsNamespaceError> = nameBytes.withUnsafeBytes { name in
        targetBytes.withUnsafeBytes { target in
          volume.createSymlink(
            directory: root, name: name, target: target, rights: TrfsRights.namespaceMask)
        }
      }
      let linkNode: TrfsNodeCapability
      switch made {
      case .failure(let error): XCTFail("namespace createSymlink failed: \(error)"); return
      case .success(let node): linkNode = node
      }

      let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 1)
      defer { output.deallocate() }
      switch volume.readLink(node: linkNode) {
      case .failure(let error): XCTFail("namespace readLink failed: \(error)")
      case .success(let bytes): XCTAssertEqual(bytes, targetBytes)
      }

      let requestsBefore = server.seen.count
      let unreadable = TrfsNodeCapability(
        volume: linkNode.volume, mount: linkNode.mount, object: linkNode.object,
        rights: linkNode.rights & ~TrfsRights.read)
      switch volume.readLinkBytes(node: unreadable, into: output) {
      case .failure(.accessDenied): break
      case .failure(let error): XCTFail("unreadable link: \(error)")
      case .success(let count): XCTFail("unreadable link returned \(count)")
      }
      let badTarget = Array("/absolute".utf8)
      let bad: Result<TrfsNodeCapability, TrfsNamespaceError> = nameBytes.withUnsafeBytes { name in
        badTarget.withUnsafeBytes { target in
          volume.createSymlink(
            directory: root, name: name, target: target, rights: TrfsRights.namespaceMask)
        }
      }
      guard case .failure(.invalidArgument) = bad else {
        XCTFail("absolute target was admitted: \(bad)")
        return
      }
      let noCreate = TrfsNodeCapability(
        volume: root.volume, mount: root.mount, object: root.object,
        rights: root.rights & ~TrfsRights.create)
      let denied: Result<TrfsNodeCapability, TrfsNamespaceError> = nameBytes.withUnsafeBytes { name in
        targetBytes.withUnsafeBytes { target in
          volume.createSymlink(
            directory: noCreate, name: name, target: target, rights: TrfsRights.namespaceMask)
        }
      }
      guard case .failure(.accessDenied) = denied else {
        XCTFail("a createless directory minted a link: \(denied)")
        return
      }
      XCTAssertEqual(server.seen.count, requestsBefore, "refusals publish no request")

      server.lookupNode = 50
      let collision: Result<TrfsNodeCapability, TrfsNamespaceError> = nameBytes.withUnsafeBytes { name in
        targetBytes.withUnsafeBytes { target in
          volume.createSymlink(
            directory: root, name: name, target: target, rights: TrfsRights.namespaceMask)
        }
      }
      guard case .failure(.alreadyExists) = collision else {
        XCTFail("an occupied name did not refuse creation: \(collision)")
        return
      }
      XCTAssertNotEqual(server.seen.last?.op, .symbolicLink)
    }
  }

  /// A hard link is a namespace operation, not merely a wire primitive:
  /// the destination directory needs Create, the source needs Inspect, and
  /// the namespace proves that the source is a regular file and the
  /// destination a directory before the exact entry operation reaches the
  /// server.
  func testServerHardLinkNamespaceRules() throws {
    try withServerVolume { volume, server, _ in
      server.fileNodes.insert(44)
      let root = volume.rootNode(rights: TrfsRights.namespaceMask)!
      let file = TrfsNodeCapability(
        volume: root.volume, mount: root.mount, object: 44, rights: TrfsRights.namespaceMask)
      let nameBytes = Array("second-name".utf8)
      let linked: Result<Void, TrfsNamespaceError> = nameBytes.withUnsafeBytes { name in
        volume.link(node: file, into: root, name: name)
      }
      guard case .success = linked else {
        XCTFail("namespace hard link failed: \(linked)")
        return
      }
      XCTAssertEqual(server.hardLinkNames, [nameBytes])
      let record = server.seen.last
      XCTAssertEqual(record?.op, .link)
      XCTAssertEqual(record?.node, 44)
      XCTAssertEqual(record?.other, root.object)

      let requestsBefore = server.seen.count
      let uninspected = TrfsNodeCapability(
        volume: file.volume, mount: file.mount, object: file.object,
        rights: file.rights & ~TrfsRights.inspect)
      let sourceDenied: Result<Void, TrfsNamespaceError> = nameBytes.withUnsafeBytes { name in
        volume.link(node: uninspected, into: root, name: name)
      }
      guard case .failure(.accessDenied) = sourceDenied else {
        XCTFail("an uninspected source linked: \(sourceDenied)")
        return
      }
      let createless = TrfsNodeCapability(
        volume: root.volume, mount: root.mount, object: root.object,
        rights: root.rights & ~TrfsRights.create)
      let destinationDenied: Result<Void, TrfsNamespaceError> = nameBytes.withUnsafeBytes { name in
        volume.link(node: file, into: createless, name: name)
      }
      guard case .failure(.accessDenied) = destinationDenied else {
        XCTFail("a createless destination linked: \(destinationDenied)")
        return
      }
      XCTAssertEqual(server.seen.count, requestsBefore, "capability refusals publish no request")

      let linkRequestsBefore = server.seen.filter { $0.op == .link }.count
      let directoryResult: Result<Void, TrfsNamespaceError> = nameBytes.withUnsafeBytes { name in
        volume.link(node: root, into: root, name: name)
      }
      guard case .failure(.invalidArgument) = directoryResult else {
        XCTFail("a directory source linked: \(directoryResult)")
        return
      }
      XCTAssertEqual(
        server.seen.filter { $0.op == .link }.count, linkRequestsBefore,
        "a non-file source reached the wire")

      let fileDestination: Result<Void, TrfsNamespaceError> = nameBytes.withUnsafeBytes { name in
        volume.link(node: file, into: file, name: name)
      }
      guard case .failure(.notDirectory) = fileDestination else {
        XCTFail("a file destination accepted a directory entry: \(fileDestination)")
        return
      }
      XCTAssertEqual(
        server.seen.filter { $0.op == .link }.count, linkRequestsBefore,
        "a non-directory destination reached the wire")
    }
  }

  /// Extended attributes follow the namespace rights boundary: Inspect
  /// reads metadata and SetProperty changes it. A refusal is decided from
  /// the capability before the server can observe the attribute name or
  /// value.
  func testServerXattrNamespaceRules() throws {
    try withServerVolume { volume, server, _ in
      let root = volume.rootNode(rights: TrfsRights.namespaceMask)!
      let nameBytes = Array("user.ticket".utf8)
      let valueBytes: [UInt8] = [7, 0, 8]
      let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 1)
      defer { output.deallocate() }

      let setError: TrfsNamespaceError? = nameBytes.withUnsafeBytes { name in
        valueBytes.withUnsafeBytes { value in
          volume.setXattr(node: root, name: name, value: value)
        }
      }
      XCTAssertNil(setError)
      XCTAssertEqual(server.seen.last?.op, .setXattr)

      let readResult: Result<Int, TrfsNamespaceError> = nameBytes.withUnsafeBytes { name in
        volume.getXattr(node: root, name: name, into: output)
      }
      switch readResult {
      case .failure(let error): XCTFail("namespace getXattr failed: \(error)")
      case .success(let count):
        XCTAssertEqual(Array(UnsafeRawBufferPointer(output).prefix(count)), valueBytes)
      }
      switch volume.listXattrs(node: root, into: output) {
      case .failure(let error): XCTFail("namespace listXattrs failed: \(error)")
      case .success(let count):
        XCTAssertEqual(Array(UnsafeRawBufferPointer(output).prefix(count)), nameBytes + [0])
      }

      let requestsBefore = server.seen.count
      let uninspected = TrfsNodeCapability(
        volume: root.volume, mount: root.mount, object: root.object,
        rights: root.rights & ~TrfsRights.inspect)
      let deniedRead: Result<Int, TrfsNamespaceError> = nameBytes.withUnsafeBytes { name in
        volume.getXattr(node: uninspected, name: name, into: output)
      }
      guard case .failure(.accessDenied) = deniedRead else {
        XCTFail("an uninspected node read an attribute: \(deniedRead)")
        return
      }
      let unsettable = TrfsNodeCapability(
        volume: root.volume, mount: root.mount, object: root.object,
        rights: root.rights & ~TrfsRights.setProperty)
      let deniedWrite: TrfsNamespaceError? = nameBytes.withUnsafeBytes { name in
        valueBytes.withUnsafeBytes { value in
          volume.setXattr(node: unsettable, name: name, value: value)
        }
      }
      XCTAssertEqual(deniedWrite, .accessDenied)
      XCTAssertEqual(server.seen.count, requestsBefore, "capability refusals publish no request")

      XCTAssertNil(nameBytes.withUnsafeBytes { name in
        volume.removeXattr(node: root, name: name)
      })
      XCTAssertEqual(server.seen.last?.op, .removeXattr)
    }
  }

  /// The kernel mount speaks all four extended-attribute operations of
  /// Appendix A.5: values are opaque bytes, lists are validated before
  /// delivery, and set/remove input leaves nothing in the private stage.
  func testServerXattrsRoundTripThroughKernelMount() throws {
    try withServerVolume { volume, server, link in
      let nameBytes = Array("user.tarwin".utf8)
      let valueBytes: [UInt8] = [0, 1, 2, 0, 255]
      let name = UnsafeMutableRawBufferPointer.allocate(byteCount: nameBytes.count, alignment: 1)
      let value = UnsafeMutableRawBufferPointer.allocate(byteCount: valueBytes.count, alignment: 1)
      let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 1)
      defer {
        name.deallocate()
        value.deallocate()
        output.deallocate()
      }
      for (index, byte) in nameBytes.enumerated() { name[index] = byte }
      for (index, byte) in valueBytes.enumerated() { value[index] = byte }
      output.initializeMemory(as: UInt8.self, repeating: 0xaa)

      XCTAssertNil(
        volume.setXattr(
          on: 1, name: UnsafeRawBufferPointer(name), value: UnsafeRawBufferPointer(value)))
      let setRecord = server.seen.last
      XCTAssertEqual(setRecord?.op, .setXattr)
      XCTAssertEqual(setRecord?.node, 1)
      XCTAssertEqual(setRecord?.inputBytes, UInt32(nameBytes.count + 1 + valueBytes.count))
      for index in 0..<(nameBytes.count + 1 + valueBytes.count) {
        XCTAssertEqual(link.input[index], 0, "set input left at \(index)")
      }

      switch volume.getXattr(of: 1, name: UnsafeRawBufferPointer(name), into: output) {
      case .failure(let error): XCTFail("getXattr failed: \(error)")
      case .success(let count):
        XCTAssertEqual(count, valueBytes.count)
        XCTAssertEqual(Array(UnsafeRawBufferPointer(output).prefix(count)), valueBytes)
      }
      let getRecord = server.seen.last
      XCTAssertEqual(getRecord?.op, .getXattr)
      XCTAssertEqual(getRecord?.inputBytes, UInt32(nameBytes.count))
      XCTAssertEqual(getRecord?.outputBytes, 64)
      for index in 0..<nameBytes.count {
        XCTAssertEqual(link.input[index], 0, "get input left at \(index)")
      }

      switch volume.listXattrs(of: 1, into: output) {
      case .failure(let error): XCTFail("listXattrs failed: \(error)")
      case .success(let count):
        XCTAssertEqual(count, nameBytes.count + 1)
        XCTAssertEqual(Array(UnsafeRawBufferPointer(output).prefix(count)), nameBytes + [0])
      }

      let small = UnsafeMutableRawBufferPointer.allocate(byteCount: 2, alignment: 1)
      defer { small.deallocate() }
      switch volume.getXattr(of: 1, name: UnsafeRawBufferPointer(name), into: small) {
      case .failure(.status(.noSpace)): break
      case .failure(let error): XCTFail("short value buffer: \(error)")
      case .success(let count): XCTFail("short value buffer returned \(count)")
      }

      XCTAssertNil(
        volume.removeXattr(from: 1, name: UnsafeRawBufferPointer(name)))
      switch volume.getXattr(of: 1, name: UnsafeRawBufferPointer(name), into: output) {
      case .failure(.status(.notFound)): break
      case .failure(let error): XCTFail("removed attribute: \(error)")
      case .success(let count): XCTFail("removed attribute returned \(count)")
      }
    }
  }

  /// A zero-length extended-attribute value is exact data, not absence.
  func testServerXattrEmptyValueAndEmptyList() throws {
    try withServerVolume { volume, _, _ in
      let nameBytes = Array("user.empty".utf8)
      let name = UnsafeMutableRawBufferPointer.allocate(byteCount: nameBytes.count, alignment: 1)
      let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 1)
      defer {
        name.deallocate()
        output.deallocate()
      }
      for (index, byte) in nameBytes.enumerated() { name[index] = byte }

      XCTAssertNil(
        volume.setXattr(
          on: 1, name: UnsafeRawBufferPointer(name),
          value: UnsafeRawBufferPointer(start: nil, count: 0)))
      switch volume.getXattr(of: 1, name: UnsafeRawBufferPointer(name), into: output) {
      case .failure(let error): XCTFail("empty value: \(error)")
      case .success(let count): XCTAssertEqual(count, 0)
      }
      XCTAssertNil(volume.removeXattr(from: 1, name: UnsafeRawBufferPointer(name)))
      switch volume.listXattrs(of: 1, into: output) {
      case .failure(let error): XCTFail("empty list: \(error)")
      case .success(let count): XCTAssertEqual(count, 0)
      }
    }
  }

  /// A malformed lookup answer is server damage too: the operation reports
  /// the damage and the volume is ended before any later request.
  func testMalformedLookupAnswerEndsTheVolume() throws {
    try withServerVolume { volume, server, _ in
      server.lookupNode = 0
      let path = UnsafeMutableRawBufferPointer.allocate(byteCount: 1, alignment: 1)
      defer { path.deallocate() }
      path[0] = 120
      XCTAssertEqual(
        volume.lookup(from: 1, relative: UnsafeRawBufferPointer(path), followLinks: true),
        .damaged)
      XCTAssertTrue(volume.lost)
      XCTAssertEqual(volume.sync(volume.root), .unmounted)
    }
  }

  /// A sorted extended-attribute list may use one name as the prefix of
  /// the next: the shorter name is strictly first.
  func testServerXattrListAdmitsStrictlyOrderedPrefixes() throws {
    try withServerVolume { volume, server, _ in
      let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 1)
      defer { output.deallocate() }
      let packed = Array("a".utf8) + [0] + Array("aa".utf8) + [0]
      server.listXattrBytes = packed
      switch volume.listXattrs(of: 1, into: output) {
      case .failure(let error): XCTFail("strictly ordered prefixes: \(error)")
      case .success(let count):
        XCTAssertEqual(count, packed.count)
        XCTAssertEqual(Array(UnsafeRawBufferPointer(output).prefix(count)), packed)
      }
    }
  }

  /// A malformed list is server damage and ends the volume; none of its
  /// prefix is delivered as if it were a shorter valid list.
  func testMalformedXattrListEndsTheVolume() throws {
    try withServerVolume { volume, server, _ in
      let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 1)
      defer { output.deallocate() }
      output.initializeMemory(as: UInt8.self, repeating: 0xaa)
      server.listXattrBytes = Array("good".utf8) + [0] + Array("unterminated".utf8)
      switch volume.listXattrs(of: 1, into: output) {
      case .failure(.damaged): break
      case .failure(let error): XCTFail("malformed list: \(error)")
      case .success(let count): XCTFail("malformed list returned \(count)")
      }
      XCTAssertTrue(volume.lost)
      XCTAssertTrue(output.allSatisfy { $0 == 0xaa })
      XCTAssertEqual(volume.sync(volume.root), .unmounted)
    }
  }

  /// Unsorted, repeated and prefix-reversed names all break the sorted-list
  /// wire contract; accepting any of them would make namespace order depend
  /// on one server's violation.
  func testUnorderedOrRepeatedXattrListEndsTheVolume() throws {
    let malformed: [[UInt8]] = [
      Array("b".utf8) + [0] + Array("a".utf8) + [0],
      Array("same".utf8) + [0] + Array("same".utf8) + [0],
      Array("aa".utf8) + [0] + Array("a".utf8) + [0],
    ]
    for packed in malformed {
      try withServerVolume { volume, server, _ in
        let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 1)
        defer { output.deallocate() }
        output.initializeMemory(as: UInt8.self, repeating: 0xaa)
        server.listXattrBytes = packed
        switch volume.listXattrs(of: 1, into: output) {
        case .failure(.damaged): break
        case .failure(let error): XCTFail("unordered list: \(error)")
        case .success(let count): XCTFail("unordered list returned \(count)")
        }
        XCTAssertTrue(volume.lost)
        XCTAssertTrue(output.allSatisfy { $0 == 0xaa })
      }
    }
  }

  /// Dot and dot-dot are navigation spellings, never entry names a server
  /// may be asked to create or remove.
  func testDotEntryNamesNeverReachServer() throws {
    try withServerVolume { volume, server, _ in
      for bytes in [[UInt8(46)], [UInt8(46), UInt8(46)]] {
        bytes.withUnsafeBytes { name in
          switch volume.create(in: volume.root, name: name, directory: false) {
          case .failure(.invalid): break
          case .failure(let error): XCTFail("dot create: \(error)")
          case .success(let node): XCTFail("dot create returned \(node)")
          }
          XCTAssertEqual(volume.remove(from: volume.root, name: name), .invalid)
        }
      }
      XCTAssertFalse(server.seen.contains { $0.op == .create || $0.op == .remove })
    }
  }

  /// Locally invalid extended-attribute names never reach the server.
  func testInvalidXattrNameNeverReachesServer() throws {
    try withServerVolume { volume, server, _ in
      let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 1)
      defer { output.deallocate() }
      let bad: [UInt8] = [65, 0]
      let empty = UnsafeRawBufferPointer(start: nil, count: 0)
      bad.withUnsafeBytes { name in
        switch volume.getXattr(of: 1, name: name, into: output) {
        case .failure(.invalid): break
        case .failure(let error): XCTFail("zero inside name: \(error)")
        case .success(let count): XCTFail("zero inside name returned \(count)")
        }
        XCTAssertEqual(
          volume.setXattr(on: 1, name: name, value: empty), .invalid)
        XCTAssertEqual(volume.removeXattr(from: 1, name: name), .invalid)
      }
      switch volume.getXattr(of: 1, name: empty, into: output) {
      case .failure(.invalid): break
      case .failure(let error): XCTFail("empty name: \(error)")
      case .success(let count): XCTFail("empty name returned \(count)")
      }
      XCTAssertFalse(server.seen.contains {
        $0.op == .getXattr || $0.op == .setXattr || $0.op == .removeXattr
      })
    }
  }
}

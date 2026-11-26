import TRFS
import TarwinDevice
import TarwinFsWire
import TarwinIPC
import XCTest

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
      guard let entry = TarwinFsWire.FsEntry(
        id: request.node, size: 0, type: .directory, name: [])
      else { return false }
      let bytes = entry.bytes()
      guard write(bytes, for: request, link: link) else { return false }
      return reply(request, status: .ok, produced: UInt32(bytes.count))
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
  var events: [Event] = []
  var overflows = 0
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
    live && server.step(link: self)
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
}

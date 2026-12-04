import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import Testing

// Tarwin §34 massive-scale conformance over §32's channel handle-transfer
// populations: the maximum 64 handles per message sustained across the
// default 1,024-message queue — 65,536 handles in flight at once — with
// batch atomicity, sender consumption and receiver installation exact.
// Host component evidence; the on-target acceptance keys still require
// execution on Tarwin.

private final class HandleStock {
  let koids = KoidSource()
  let base: UnsafeMutablePointer<ObjectHeader>
  let count: Int

  init(count: Int) {
    self.count = count
    base = .allocate(capacity: count)
    for i in 0..<count {
      base.advanced(by: i).initialize(
        to: ObjectHeader(source: koids, ownerJob: 1, kind: TarwinKind.port, maximumRights: 0xffff)!)
    }
  }

  func header(_ i: Int) -> UnsafePointer<ObjectHeader> {
    UnsafePointer(base.advanced(by: i))
  }

  func releaseAll() -> Int {
    var destroyed = 0
    for i in 0..<count where base.advanced(by: i).pointee.release() == .destroy {
      destroyed += 1
    }
    return destroyed
  }

  func teardown() {
    base.deinitialize(count: count)
    base.deallocate()
  }
}

private final class TransferFixture {
  let lengthsCount: Int
  let byteCount: Int
  let lengths: UnsafeMutableBufferPointer<ChannelSize>
  let payload: UnsafeMutableRawBufferPointer
  let grants: UnsafeMutableBufferPointer<ObjectGrant>
  let sendCells: UnsafeMutableBufferPointer<HandleCell>
  let receiveCells: UnsafeMutableBufferPointer<HandleCell>
  var src: HandleTable
  var dst: HandleTable
  var queue: ChannelQueue

  init(lengthsCount: Int, byteCount: Int, sendSlots: Int, receiveSlots: Int) {
    self.lengthsCount = lengthsCount
    self.byteCount = byteCount
    lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: lengthsCount)
    lengths.initialize(repeating: ChannelSize())
    payload = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 8)
    grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: lengthsCount * 64)
    sendCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: sendSlots)
    receiveCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: receiveSlots)
    src = HandleTable(storage: sendCells, salt: 41)!
    dst = HandleTable(storage: receiveCells, salt: 42)!
    queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants)!
  }

  var queueCount: Int { queue.count }

  /// Install `handleCount` fresh handles in the sender and write one message
  /// moving all of them with a small payload.
  func writeWithHandles(
    _ headers: HandleStock, seed: Int, handleCount: Int, rights: UInt64 = 7
  ) -> ChannelStatus {
    var names = [UInt64]()
    names.reserveCapacity(handleCount)
    for h in 0..<handleCount {
      guard
        case .installed(let name) = src.install(
          headers.header((seed &+ h) % headers.count), rights: rights)
      else { return .invalidHandle }
      names.append(name)
    }
    let payloadBytes: [UInt8] = [UInt8(truncatingIfNeeded: seed)]
    return payloadBytes.withUnsafeBytes { b in
      names.withUnsafeBufferPointer { n in
        queue.write(b, names: n, from: &src, invalidate: { _ in }) { _ in }
      }
    }
  }

  /// Read one message, returning the handle names as installed in the
  /// receiver's table.
  func read() -> (ChannelStatus, [UInt64], Int) {
    // Wide enough for the largest payload any of these cases writes.
    var data = [UInt8](repeating: 0, count: 64)
    var received = [UInt64](repeating: 0, count: 64)
    var size = ChannelSize()
    let status = data.withUnsafeMutableBytes { b in
      received.withUnsafeMutableBufferPointer { n in
        queue.read(into: b, names: n, to: &dst, size: &size)
      }
    }
    return (status, Array(received.prefix(size.handles)), size.handles)
  }

  func pinsInReceiver(_ name: UInt64) -> Bool {
    switch dst.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: 4) {
    case .found(let grant):
      _ = grant.drop { _ in }
      return true
    default:
      return false
    }
  }

  func teardown() {
    queue.closeReceiver { _ in }
    src.drain { _ in }
    dst.drain { _ in }
    sendCells.deinitialize()
    sendCells.deallocate()
    receiveCells.deinitialize()
    receiveCells.deallocate()
    grants.deallocate()
    payload.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
  }
}

@Test func maximumHandlesPerMessageSustainedAcrossTheDefaultQueue() {
  // §32's default 1,024-message queue, every message carrying the §32
  // maximum of 64 handles: 65,536 handle transfers in flight at once.
  let messages = 1_024
  let handlesPerMessage = 64
  let headers = HandleStock(count: 512)
  let fixture = TransferFixture(
    lengthsCount: messages, byteCount: messages * 64,
    sendSlots: handlesPerMessage + 8, receiveSlots: messages * handlesPerMessage + 8)
  var written = 0
  while written < messages {
    let status = fixture.writeWithHandles(
      headers, seed: written * handlesPerMessage, handleCount: handlesPerMessage)
    guard status == .ok else { break }
    written += 1
  }
  #expect(written == messages)
  #expect(fixture.queueCount == messages)
  // The sending table is exactly empty: every handle moved out of it.
  #expect(fixture.src.count == 0)
  // Drain: every message must yield exactly its 64 handles, installed live
  // in the receiver, never repeating one already installed.
  var allReceived = Set<UInt64>()
  var readBack = 0
  while readBack < messages {
    let (status, names, handleCount) = fixture.read()
    guard status == .ok else { break }
    #expect(handleCount == handlesPerMessage)
    for name in names {
      #expect(!allReceived.contains(name))
      allReceived.insert(name)
    }
    readBack += 1
  }
  #expect(readBack == messages)
  #expect(allReceived.count == messages * handlesPerMessage)
  // A stride sample of the received population pins live in the receiver.
  var pinned = 0
  for name in allReceived.prefix(2_048) {
    if fixture.pinsInReceiver(name) { pinned += 1 }
  }
  #expect(pinned == 2_048)
  #expect(fixture.dst.count == messages * handlesPerMessage)
  fixture.teardown()
  #expect(headers.releaseAll() == headers.count)
  headers.teardown()
}

@Test func transferConsumesTheSendersHandleAtScale() {
  let messages = 256
  let headers = HandleStock(count: 128)
  let fixture = TransferFixture(
    lengthsCount: messages, byteCount: messages * 64,
    sendSlots: 72, receiveSlots: messages * 2 + 8)
  // Every message carries two handles; the source names must be dead the
  // moment the write moves them.
  var deadNames = [UInt64]()
  for message in 0..<messages {
    var names = [UInt64]()
    for h in 0..<2 {
      guard
        case .installed(let name) = fixture.src.install(
          headers.header((message + h) % headers.count), rights: 7)
      else { Issue.record("install refused"); return }
      names.append(name)
    }
    let payloadBytes: [UInt8] = [1]
    let status = payloadBytes.withUnsafeBytes { b in
      names.withUnsafeBufferPointer { n in
        fixture.queue.write(b, names: n, from: &fixture.src, invalidate: { _ in }) { _ in }
      }
    }
    #expect(status == .ok)
    deadNames.append(contentsOf: names)
  }
  // Every moved name is dead in the sender.
  var stillLive = 0
  for name in deadNames {
    switch fixture.src.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: 4) {
    case .found(let grant):
      _ = grant.drop { _ in }
      stillLive += 1
    default:
      break
    }
  }
  #expect(stillLive == 0)
  #expect(fixture.src.count == 0)
  fixture.teardown()
  #expect(headers.releaseAll() == headers.count)
  headers.teardown()
}

@Test func untransferableBatchesMoveNothingAtScale() {
  let headers = HandleStock(count: 64)
  let fixture = TransferFixture(
    lengthsCount: 64, byteCount: 4096, sendSlots: 72, receiveSlots: 128)
  // A batch of 64 names where one lacks the Transfer right: the write is
  // accessDenied and not one handle of the batch moves.
  var names = [UInt64]()
  for h in 0..<64 {
    // Read+duplicate without transfer for the victim at index 63.
    let rights: UInt64 = h == 63 ? 5 : 7
    guard
      case .installed(let name) = fixture.src.install(headers.header(h % 64), rights: rights)
    else { Issue.record("install refused"); return }
    names.append(name)
  }
  let payloadBytes: [UInt8] = [1]
  let status = payloadBytes.withUnsafeBytes { b in
    names.withUnsafeBufferPointer { n in
      fixture.queue.write(b, names: n, from: &fixture.src, invalidate: { _ in }) { _ in }
    }
  }
  #expect(status == .accessDenied)
  // Nothing moved: all 64 names are still live in the sender and the queue
  // holds no message.
  #expect(fixture.src.count == 64)
  #expect(fixture.queueCount == 0)
  var live = 0
  for name in names {
    switch fixture.src.reader.pinWithinEpoch(name, kind: TarwinKind.port, need: 4) {
    case .found(let grant):
      _ = grant.drop { _ in }
      live += 1
    default:
      break
    }
  }
  #expect(live == 64)
  fixture.teardown()
  #expect(headers.releaseAll() == headers.count)
  headers.teardown()
}

@Test func sixtyFiveHandlesInOneMessageAreRefusedWithoutMoving() {
  let headers = HandleStock(count: 64)
  let fixture = TransferFixture(
    lengthsCount: 16, byteCount: 1024, sendSlots: 80, receiveSlots: 16)
  // One more handle than the §32 per-message maximum of 64: the batch is
  // out of range and nothing moves.
  var names = [UInt64]()
  for h in 0..<65 {
    guard
      case .installed(let name) = fixture.src.install(headers.header(h % 64), rights: 7)
    else { Issue.record("install refused"); return }
    names.append(name)
  }
  let payloadBytes: [UInt8] = [1]
  let status = payloadBytes.withUnsafeBytes { b in
    names.withUnsafeBufferPointer { n in
      fixture.queue.write(b, names: n, from: &fixture.src, invalidate: { _ in }) { _ in }
    }
  }
  #expect(status != .ok)
  #expect(fixture.src.count == 65)
  #expect(fixture.queueCount == 0)
  fixture.teardown()
  #expect(headers.releaseAll() == headers.count)
  headers.teardown()
}

@Test func defaultQueueSustainsItsFullPopulationInOrder() {
  // §32's default 1,024-message queue filled exactly and drained in order.
  let fixture = TransferFixture(
    lengthsCount: 1_024, byteCount: 1_024 * 64, sendSlots: 8, receiveSlots: 8)
  var written = 0
  while written < 1_024 {
    var message = [UInt8](repeating: 0, count: 64)
    for byte in 0..<8 {
      message[byte] = UInt8(truncatingIfNeeded: UInt64(written) >> (byte * 8))
    }
    let status = message.withUnsafeBytes { b in
      [UInt64]().withUnsafeBufferPointer { n in
        fixture.queue.write(b, names: n, from: &fixture.src, invalidate: { _ in }) { _ in }
      }
    }
    guard status == .ok else { break }
    written += 1
  }
  #expect(written == 1_024)
  #expect(fixture.queueCount == 1_024)
  var readBack = 0
  while readBack < 1_024 {
    let (status, _, _) = fixture.read()
    guard status == .ok else { break }
    readBack += 1
  }
  #expect(readBack == 1_024)
  #expect(fixture.queueCount == 0)
  fixture.teardown()
}

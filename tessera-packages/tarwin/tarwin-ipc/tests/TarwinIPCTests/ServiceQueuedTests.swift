import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import XCTest

private struct SnapshotTransfers: ChannelPageTransfers {
  var pageSize: UInt64 = 4096
  var next: UInt64 = 1
  var snapshots: [UInt64: [UInt8]] = [:]
  var released: [UInt64] = []

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    guard let base = UnsafeRawPointer(bitPattern: UInt(address)) else { return .invalidUser }
    let token = next
    next += 1
    snapshots[token] = Array(UnsafeRawBufferPointer(start: base, count: byteCount))
    return .captured(token)
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let snapshot = snapshots[token], snapshot.count == byteCount, output.count >= byteCount
    else { return false }
    for index in 0..<byteCount { output[index] = snapshot[index] }
    return true
  }

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    XCTAssertNotNil(snapshots.removeValue(forKey: token))
    released.append(token)
  }
}

private final class QueuedServiceFixture {
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
  let senderCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
  let receiverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 32 * 1024, alignment: 8)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 17 * 1024, alignment: 8)
  let names = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
  let transferSlots = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  var provider = SnapshotTransfers()
  var sender: HandleTable
  var receiver: HandleTable
  var pair: ChannelPair

  init() {
    let ids = KoidSource()
    for index in 0..<2 {
      (heads + index).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 15)!)
    }
    (heads + 2).initialize(
      to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.service, maximumRights: 0)!)
    lengths.initialize(repeating: ChannelSize())
    transferSlots.initialize(repeating: 0)
    output.initializeMemory(as: UInt8.self, repeating: 0xcc)
    names.initialize(repeating: 0)
    sender = HandleTable(storage: senderCells, salt: 21)!
    receiver = HandleTable(storage: receiverCells, salt: 22)!
    let lengths = self.lengths
    let payload = self.payload
    let grants = self.grants
    let transferSlots = self.transferSlots
    func queue(_ index: Int) -> ChannelQueue {
      ChannelQueue(
        lengths: .init(start: lengths.baseAddress! + index, count: 1),
        bytes: .init(start: payload.baseAddress! + index * 16 * 1024, count: 16 * 1024),
        grants: .init(start: grants.baseAddress! + index * 64, count: 64),
        transfers: .init(start: transferSlots.baseAddress! + index, count: 1))!
    }
    pair = ChannelPair(a: .init(heads), b: .init(heads + 1), toA: queue(0), toB: queue(1))!
  }

  deinit {
    pair.close(.a, transfers: &provider, retire: { _ in }, notify: { _ in })
    pair.close(.b, transfers: &provider, retire: { _ in }, notify: { _ in })
    sender.drain { _ in }
    receiver.drain { _ in }
    for index in 0..<3 { XCTAssertEqual((heads + index).pointee.release(), .destroy) }
    heads.deinitialize(count: 3)
    heads.deallocate()
    senderCells.deinitialize()
    senderCells.deallocate()
    receiverCells.deinitialize()
    receiverCells.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    transferSlots.deinitialize()
    transferSlots.deallocate()
    payload.deallocate()
    grants.deallocate()
    output.deallocate()
    names.deinitialize()
    names.deallocate()
  }

  var service: ServiceEnd {
    ServiceEnd(object: .init(heads + 2), pair: pair, end: .b)!
  }

  func send(_ bytes: [UInt8]) {
    bytes.withUnsafeBytes { body in
      [UInt64]().withUnsafeBufferPointer { empty in
        XCTAssertEqual(
          pair.send(
            from: .a, body, names: empty, table: &sender,
            invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
          .ok)
      }
    }
  }

  func sendCopyOnWrite(address: UInt64, byteCount: Int) {
    [UInt64]().withUnsafeBufferPointer { empty in
      XCTAssertEqual(
        pair.sendCopyOnWrite(
          from: .a, address: address, byteCount: byteCount,
          names: empty, transfers: &provider, table: &sender,
          invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
        .ok)
    }
  }

  func receiveChannelWithTransfers() -> (ChannelStatus, ChannelSize) {
    var size = ChannelSize()
    let status = pair.receive(
      at: .b, into: output, names: names, table: &receiver, size: &size,
      transfers: &provider, notify: { _ in })
    return (status, size)
  }

  func receiveWithTransfers(capacity: Int = 17 * 1024) -> ServiceQueuedReceiveResult {
    var size = ChannelSize()
    return ServiceQueuedReceiver.receive(
      service: service, pair: &pair,
      into: .init(start: output.baseAddress, count: capacity),
      names: names, table: &receiver, size: &size, transfers: &provider, notify: { _ in })
  }

  func receive(capacity: Int = 128) -> ServiceQueuedReceiveResult {
    var size = ChannelSize()
    return ServiceQueuedReceiver.receive(
      service: service, pair: &pair,
      into: .init(start: output.baseAddress, count: capacity),
      names: names, table: &receiver, size: &size, notify: { _ in })
  }
}

private func serviceWord(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<8 { bytes[offset + index] = UInt8((value >> UInt64(index * 8)) & 0xff) }
}

private func wireMessage(transaction: UInt64, flags: UInt32, byteCount: Int = 32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0x5a, count: byteCount)
  serviceWord(transaction, into: &bytes, at: 0)
  bytes[16] = UInt8(flags & 0xff)
  bytes[17] = UInt8((flags >> 8) & 0xff)
  bytes[18] = UInt8((flags >> 16) & 0xff)
  bytes[19] = UInt8((flags >> 24) & 0xff)
  return bytes
}

final class ServiceQueuedTests: XCTestCase {
  func testQueuedValidServiceRequestDequeuesWithTransaction() {
    let fixture = QueuedServiceFixture()
    fixture.send(wireMessage(transaction: 0x1122_3344_5566_7788, flags: 0, byteCount: 40))
    XCTAssertEqual(
      fixture.receive(), .received(transaction: 0x1122_3344_5566_7788))
    XCTAssertNil(fixture.pair.peek(at: .b))
  }

  func testMalformedAndOrdinaryInputRemainQueuedForChannelRead() {
    for message in [
      wireMessage(transaction: 0, flags: 0),
      wireMessage(transaction: 9, flags: 1),
      [UInt8](repeating: 1, count: 12),
    ] {
      let fixture = QueuedServiceFixture()
      fixture.send(message)
      XCTAssertEqual(fixture.receive(), .ordinaryMessage)
      XCTAssertEqual(fixture.pair.peek(at: .b)?.bytes, message.count)
    }
  }

  func testRejectedCopyOnWriteInputKeepsSnapshotExactlyOnce() {
    let fixture = QueuedServiceFixture()
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 4096)
    defer { page.deallocate() }
    let message = wireMessage(transaction: 0, flags: 0, byteCount: 16 * 1024)
    message.withUnsafeBytes { page.copyMemory(from: $0) }
    fixture.sendCopyOnWrite(
      address: UInt64(UInt(bitPattern: page.baseAddress!)), byteCount: 16 * 1024)
    XCTAssertEqual(fixture.provider.snapshots.count, 1)
    XCTAssertEqual(fixture.receiveWithTransfers(), .ordinaryMessage)
    XCTAssertTrue(fixture.provider.released.isEmpty)
    XCTAssertEqual(fixture.provider.snapshots.count, 1)
    XCTAssertEqual(fixture.pair.peek(at: .b)?.bytes, 16 * 1024)

    let ordinary = fixture.receiveChannelWithTransfers()
    XCTAssertEqual(ordinary.0, .ok)
    XCTAssertEqual(ordinary.1.bytes, 16 * 1024)
    XCTAssertEqual(fixture.provider.released.count, 1)
    XCTAssertTrue(fixture.provider.snapshots.isEmpty)
  }

  func testQueuedReceiveBufferTooSmallDoesNotConsumeRequest() {
    let fixture = QueuedServiceFixture()
    fixture.send(wireMessage(transaction: 77, flags: 0, byteCount: 40))
    XCTAssertEqual(
      fixture.receive(capacity: 24), .unavailable(.bufferTooSmall(bytes: 40, handles: 0)))
    XCTAssertEqual(fixture.pair.peek(at: .b)?.bytes, 40)
    XCTAssertEqual(fixture.receive(), .received(transaction: 77))
  }
}

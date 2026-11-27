import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import Testing

// Tarwin §34 massive-scale conformance for connections: thousands of channel
// pairs live at once, each passing verifiable traffic in both directions
// while the whole population stays open. Host component evidence; the
// on-target acceptance keys still require execution on Tarwin.

/// A population of channel pairs over bulk-pinned queue storage. Messages
/// never carry handles, so the grant slots are never initialized; the two
// handle tables exist because the transport contract names them.
private final class ConnectionPopulation {
  let count: Int
  private let headers: UnsafeMutablePointer<ObjectHeader>
  private let lengthsBuf: UnsafeMutableBufferPointer<ChannelSize>
  private let payloadBuf: UnsafeMutableRawBufferPointer
  private let grantsBuf: UnsafeMutableBufferPointer<ObjectGrant>
  private let pairsBuf: UnsafeMutablePointer<ChannelPair>
  private let sendCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  private let receiveCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  var src: HandleTable
  var dst: HandleTable
  private(set) var initialized = 0

  // Per-queue sizing: two 128-byte messages in flight per direction.
  private static var laneMessages: Int { 2 }
  private static var laneBytes: Int { 256 }
  private static var laneGrants: Int { laneMessages * 64 }

  init?(count: Int) {
    self.count = count
    let koids = KoidSource()
    headers = .allocate(capacity: count * 2)
    for i in 0..<(count * 2) {
      headers.advanced(by: i).initialize(
        to: ObjectHeader(source: koids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 0xffff)!)
    }
    let queues = count * 2
    lengthsBuf = UnsafeMutableBufferPointer<ChannelSize>.allocate(
      capacity: queues * Self.laneMessages)
    lengthsBuf.initialize(repeating: ChannelSize())
    payloadBuf = UnsafeMutableRawBufferPointer.allocate(
      byteCount: queues * Self.laneBytes, alignment: 8)
    grantsBuf = UnsafeMutableBufferPointer<ObjectGrant>.allocate(
      capacity: queues * Self.laneGrants)
    pairsBuf = .allocate(capacity: count)
    src = HandleTable(storage: sendCells, salt: 51)!
    dst = HandleTable(storage: receiveCells, salt: 52)!

    for i in 0..<count {
      let toA = (
        UnsafeMutableBufferPointer<ChannelSize>(
          start: lengthsBuf.baseAddress! + (i * 2) * Self.laneMessages, count: Self.laneMessages),
        UnsafeMutableRawBufferPointer(
          start: payloadBuf.baseAddress! + (i * 2) * Self.laneBytes, count: Self.laneBytes),
        UnsafeMutableBufferPointer<ObjectGrant>(
          start: grantsBuf.baseAddress! + (i * 2) * Self.laneGrants, count: Self.laneGrants)
      )
      let toB = (
        UnsafeMutableBufferPointer<ChannelSize>(
          start: lengthsBuf.baseAddress! + (i * 2 + 1) * Self.laneMessages,
          count: Self.laneMessages),
        UnsafeMutableRawBufferPointer(
          start: payloadBuf.baseAddress! + (i * 2 + 1) * Self.laneBytes, count: Self.laneBytes),
        UnsafeMutableBufferPointer<ObjectGrant>(
          start: grantsBuf.baseAddress! + (i * 2 + 1) * Self.laneGrants, count: Self.laneGrants)
      )
      guard
        let queueToA = ChannelQueue(lengths: toA.0, bytes: toA.1, grants: toA.2),
        let queueToB = ChannelQueue(lengths: toB.0, bytes: toB.1, grants: toB.2),
        let pair = ChannelPair(
          a: UnsafePointer(headers.advanced(by: i * 2)),
          b: UnsafePointer(headers.advanced(by: i * 2 + 1)),
          toA: queueToA, toB: queueToB)
      else { return nil }
      pairsBuf.advanced(by: i).initialize(to: pair)
      initialized += 1
    }
  }

  private func message(pair: Int, round: Int, direction: UInt64) -> [UInt8] {
    var message = [UInt8](repeating: 0, count: 32)
    var value = UInt64(pair)
    for byte in 0..<8 { message[byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
    value = UInt64(round)
    for byte in 0..<8 { message[8 + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
    value = direction
    for byte in 0..<8 { message[16 + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
    return message
  }

  private func fields(of message: [UInt8]) -> (pair: UInt64, round: UInt64, direction: UInt64) {
    func word(_ offset: Int) -> UInt64 {
      var value: UInt64 = 0
      for byte in 0..<8 { value |= UInt64(message[offset + byte]) << (byte * 8) }
      return value
    }
    return (word(0), word(8), word(16))
  }

  /// One round trip on every live connection: a → b then b → a, each
  /// message verifying its pair, round and direction bytes. Returns the
  /// number of connections that completed both legs correctly.
  func exchange(round: Int) -> Int {
    var good = 0
    for i in 0..<initialized {
      var legOK = true
      for direction: UInt64 in [0, 1] {
        let (from, to): (ChannelEnd, ChannelEnd) = direction == 0 ? (.a, .b) : (.b, .a)
        let bytes = message(pair: i, round: round, direction: direction)
        let sent = bytes.withUnsafeBytes { b in
          [UInt64]().withUnsafeBufferPointer { n in
            pairsBuf.advanced(by: i).pointee.send(
              from: from, b, names: n, table: &src, invalidate: { _ in },
              retire: { _ in }, notify: { _ in })
          }
        }
        guard sent == .ok else { legOK = false; continue }
        var received = [UInt8](repeating: 0, count: 32)
        var size = ChannelSize()
        var noNames = [UInt64]()
        let status = received.withUnsafeMutableBytes { b in
          noNames.withUnsafeMutableBufferPointer { n in
            pairsBuf.advanced(by: i).pointee.receive(
              at: to, into: b, names: n, table: &dst, size: &size) { _ in }
          }
        }
        guard status == .ok, size.bytes == 32 else { legOK = false; continue }
        let parsed = fields(of: received)
        guard parsed.pair == UInt64(i), parsed.round == UInt64(round),
          parsed.direction == direction
        else { legOK = false; continue }
      }
      if legOK { good += 1 }
    }
    return good
  }

  func teardown() {
    for i in 0..<initialized {
      pairsBuf.advanced(by: i).pointee.close(.a, retire: { _ in }, notify: { _ in })
      pairsBuf.advanced(by: i).pointee.close(.b, retire: { _ in }, notify: { _ in })
    }
    pairsBuf.deinitialize(count: initialized)
    pairsBuf.deallocate()
    src.drain { _ in }
    dst.drain { _ in }
    sendCells.deinitialize()
    sendCells.deallocate()
    receiveCells.deinitialize()
    receiveCells.deallocate()
    for i in 0..<(count * 2) {
      _ = headers.advanced(by: i).pointee.release()
    }
    headers.deinitialize(count: count * 2)
    headers.deallocate()
    grantsBuf.deallocate()
    payloadBuf.deallocate()
    lengthsBuf.deinitialize()
    lengthsBuf.deallocate()
  }
}

@Test func thousandsOfConnectionsCarryTrafficSimultaneously() {
  let count = 2_000
  guard let population = ConnectionPopulation(count: count) else {
    Issue.record("connection population construction refused")
    return
  }
  #expect(population.initialized == count)
  // Every connection carries both legs of several rounds while the whole
  // population is open: nothing about one pair's traffic may disturb the
  // framing, ordering or content of another's.
  var round = 0
  while round < 4 {
    #expect(population.exchange(round: round) == count)
    round += 1
  }
  population.teardown()
}

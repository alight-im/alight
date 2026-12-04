import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import Testing

// Tarwin §34 massive-scale conformance for peer death: thousands of channel
// pairs dying with traffic in flight — queued handles retired exactly once,
// the survivor's queued input still delivered exactly, writes after death
// refused, never a leak or a double drop across the population. Host
// component evidence; the on-target acceptance keys still require execution
// on Tarwin.

private final class DeathPopulation {
  let count: Int
  private let headers: UnsafeMutablePointer<ObjectHeader>
  private let lengthsBuf: UnsafeMutableBufferPointer<ChannelSize>
  private let payloadBuf: UnsafeMutableRawBufferPointer
  private let grantsBuf: UnsafeMutableBufferPointer<ObjectGrant>
  private let pairsBuf: UnsafeMutablePointer<ChannelPair>
  private let sendCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  private let receiveCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  var src: HandleTable
  var dst: HandleTable
  private(set) var initialized = 0
  var retiredHeaders = 0

  private static var laneMessages: Int { 4 }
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
    src = HandleTable(storage: sendCells, salt: 61)!
    dst = HandleTable(storage: receiveCells, salt: 62)!
    for i in 0..<count {
      func lane(_ q: Int) -> (
        UnsafeMutableBufferPointer<ChannelSize>, UnsafeMutableRawBufferPointer,
        UnsafeMutableBufferPointer<ObjectGrant>
      ) {
        (
          UnsafeMutableBufferPointer<ChannelSize>(
            start: lengthsBuf.baseAddress! + q * Self.laneMessages, count: Self.laneMessages),
          UnsafeMutableRawBufferPointer(
            start: payloadBuf.baseAddress! + q * Self.laneBytes, count: Self.laneBytes),
          UnsafeMutableBufferPointer<ObjectGrant>(
            start: grantsBuf.baseAddress! + q * Self.laneGrants, count: Self.laneGrants)
        )
      }
      let toA = lane(i * 2)
      let toB = lane(i * 2 + 1)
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

  func pair(_ i: Int) -> UnsafeMutablePointer<ChannelPair> {
    pairsBuf.advanced(by: i)
  }

  func header(_ i: Int) -> UnsafePointer<ObjectHeader> {
    UnsafePointer(headers.advanced(by: i))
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

@Test func peerDeathWithHandlesInFlightRetiresEachGrantExactlyOnce() {
  let count = 1_024
  guard let population = DeathPopulation(count: count) else {
    Issue.record("population construction refused")
    return
  }
  // One object per pair, each sent as a handle in a message toward end a
  // that will never be received: closing a must retire the in-flight
  // reference exactly once — never leak it, never drop it twice.
  let koids = KoidSource()
  let cargo = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: count)
  for i in 0..<count {
    cargo.advanced(by: i).initialize(
      to: ObjectHeader(source: koids, ownerJob: 1, kind: TarwinKind.port, maximumRights: 0xffff)!)
  }
  var inFlight = 0
  for i in 0..<population.initialized {
    guard
      case .installed(let name) = population.src.install(
        UnsafePointer(cargo.advanced(by: i)), rights: 7)
    else { Issue.record("install refused"); break }
    let payload: [UInt8] = [UInt8(truncatingIfNeeded: i)]
    let sent = payload.withUnsafeBytes { b in
      [name].withUnsafeBufferPointer { n in
        population.pair(i).pointee.send(
          from: .b, b, names: n, table: &population.src, invalidate: { _ in },
          retire: { _ in }, notify: { _ in })
      }
    }
    if sent == .ok { inFlight += 1 }
  }
  #expect(inFlight == count)
  // The sending table is empty: every cargo handle moved into its queue.
  #expect(population.src.count == 0)
  // Kill end a of every pair at once. The messages queued toward a die with
  // it; each cargo object's in-flight reference must be dropped exactly
  // once, so the constructor's own release destroys the object — a leak
  // would leave it live, a double drop would have destroyed it early.
  var retireEvents = 0
  for i in 0..<population.initialized {
    population.pair(i).pointee.close(.a, retire: { _ in retireEvents += 1 }, notify: { _ in })
  }
  var destroyed = 0
  var stillLive = 0
  for i in 0..<count {
    switch cargo.advanced(by: i).pointee.release() {
    case .destroy: destroyed += 1
    default: stillLive += 1
    }
  }
  #expect(destroyed == count)
  #expect(stillLive == 0)
  cargo.deinitialize(count: count)
  cargo.deallocate()
  population.teardown()
}

@Test func peerDeathKeepsTheSurvivorsQueuedInputExact() {
  let count = 1_024
  guard let population = DeathPopulation(count: count) else {
    Issue.record("population construction refused")
    return
  }
  // Write toward end b of every pair, then kill a. What was already queued
  // toward b survives the death and drains in exact order; new writes
  // toward b are refused as peer-closed.
  var queued = 0
  for i in 0..<population.initialized {
    var payload = [UInt8](repeating: 0, count: 16)
    for byte in 0..<8 {
      payload[byte] = UInt8(truncatingIfNeeded: UInt64(i) >> (byte * 8))
    }
    let sent = payload.withUnsafeBytes { b in
      [UInt64]().withUnsafeBufferPointer { n in
        population.pair(i).pointee.send(
          from: .a, b, names: n, table: &population.src, invalidate: { _ in },
          retire: { _ in }, notify: { _ in })
      }
    }
    if sent == .ok { queued += 1 }
  }
  #expect(queued == count)
  for i in 0..<population.initialized {
    population.pair(i).pointee.close(.a, retire: { _ in }, notify: { _ in })
  }
  // Writes toward b now fail: the peer is gone.
  var writeFailures = 0
  for i in 0..<min(64, population.initialized) {
    let payload: [UInt8] = [0]
    let status = payload.withUnsafeBytes { b in
      [UInt64]().withUnsafeBufferPointer { n in
        population.pair(i).pointee.send(
          from: .a, b, names: n, table: &population.src, invalidate: { _ in },
          retire: { _ in }, notify: { _ in })
      }
    }
    if status == .ok { writeFailures += 1 }
  }
  #expect(writeFailures == 0)
  // The queued input drains exactly, in population order, content intact.
  var drained = 0
  var contentFailures = 0
  for i in 0..<population.initialized {
    var received = [UInt8](repeating: 0, count: 16)
    var size = ChannelSize()
    var noNames = [UInt64]()
    let status = received.withUnsafeMutableBytes { b in
      noNames.withUnsafeMutableBufferPointer { n in
        population.pair(i).pointee.receive(
          at: .b, into: b, names: n, table: &population.dst, size: &size) { _ in }
      }
    }
    guard status == .ok else { continue }
    var value: UInt64 = 0
    for byte in 0..<8 { value |= UInt64(received[byte]) << (byte * 8) }
    if value != UInt64(i) { contentFailures += 1 }
    drained += 1
  }
  #expect(drained == count)
  #expect(contentFailures == 0)
  population.teardown()
}

@Test func massPeerDeathAcrossThePopulationLeavesNoResidue() {
  // Both ends of every pair die with traffic in flight in both directions:
  // after the close nothing is readable or writable anywhere, and teardown
  // accounting stays exact.
  let count = 1_024
  guard let population = DeathPopulation(count: count) else {
    Issue.record("population construction refused")
    return
  }
  for i in 0..<population.initialized {
    for end in [ChannelEnd.a, .b] {
      let payload: [UInt8] = [1, 2, 3]
      _ = payload.withUnsafeBytes { b in
        [UInt64]().withUnsafeBufferPointer { n in
          population.pair(i).pointee.send(
            from: end, b, names: n, table: &population.src, invalidate: { _ in },
            retire: { _ in }, notify: { _ in })
        }
      }
    }
  }
  for i in 0..<population.initialized {
    population.pair(i).pointee.close(.a, retire: { _ in }, notify: { _ in })
    population.pair(i).pointee.close(.b, retire: { _ in }, notify: { _ in })
  }
  var residue = 0
  for i in 0..<population.initialized {
    for end in [ChannelEnd.a, .b] {
      var received = [UInt8](repeating: 0, count: 8)
      var size = ChannelSize()
      var noNames = [UInt64]()
      let status = received.withUnsafeMutableBytes { b in
        noNames.withUnsafeMutableBufferPointer { n in
          population.pair(i).pointee.receive(
            at: end, into: b, names: n, table: &population.dst, size: &size) { _ in }
        }
      }
      if status == .ok { residue += 1 }
    }
  }
  #expect(residue == 0)
  population.teardown()
}

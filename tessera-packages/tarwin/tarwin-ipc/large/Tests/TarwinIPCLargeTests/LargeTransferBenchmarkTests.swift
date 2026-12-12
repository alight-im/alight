import TarwinIPC
import TarwinIPCChannels
import TarwinIPCLarge
import TarwinObject
import XCTest

/// The capture owner behind the benchmark channels. Snapshots are real
/// copies of the captured bytes, held in one shared store for the whole
/// harness, so a regression that scans outstanding captures anywhere in the
/// large-message path shows up as growth in the measured operation.
private final class BenchmarkCaptureStore {
  var next: UInt64 = 1
  var snapshots: [UInt64: [UInt8]] = [:]

  var outstanding: Int { snapshots.count }
}

private struct BenchmarkTransfers: ChannelPageTransfers {
  let store: BenchmarkCaptureStore
  var pageSize: UInt64 { 4096 }

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    guard byteCount >= 0, let base = UnsafeRawPointer(bitPattern: UInt(address)) else {
      return .invalidUser
    }
    let token = store.next
    store.next += 1
    store.snapshots[token] = Array(UnsafeRawBufferPointer(start: base, count: byteCount))
    return .captured(token)
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard byteCount >= 0, output.count >= byteCount,
      let snapshot = store.snapshots[token], snapshot.count >= byteCount
    else { return false }
    for index in 0..<byteCount { output[index] = snapshot[index] }
    return true
  }

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    store.snapshots.removeValue(forKey: token)
  }
}

private struct BenchmarkSerialization: LargeMessageSerialization {
  func largeMessageSerialized<R: ~Copyable>(_ body: () -> R) -> R? { body() }
}

/// Pinned storage of one population queue, released with the harness.
private final class PopulationStorage {
  let lengths: UnsafeMutableBufferPointer<ChannelSize>
  let payload: UnsafeMutableRawBufferPointer
  let grants: UnsafeMutableBufferPointer<ObjectGrant>
  let slots: UnsafeMutableBufferPointer<UInt64>

  init(messages: Int) {
    lengths = .allocate(capacity: messages)
    lengths.initialize(repeating: ChannelSize())
    payload = .allocate(byteCount: messages * 16 * 1024, alignment: 4096)
    grants = .allocate(capacity: messages * 64)
    slots = .allocate(capacity: messages)
    slots.initialize(repeating: 0)
  }

  func makeQueue() -> ChannelQueue {
    ChannelQueue(lengths: lengths, bytes: payload, grants: grants, transfers: slots)!
  }

  deinit {
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    grants.deallocate()
    slots.deinitialize()
    slots.deallocate()
  }
}

/// One measured channel pair plus the queues that hold a population of
/// outstanding copy-on-write captures. All storage is pinned for the
/// harness's life; nothing is sized per measurement round.
private final class LargeBenchmarkHarness {
  let store = BenchmarkCaptureStore()
  let heads: UnsafeMutablePointer<ObjectHeader>
  let cells: UnsafeMutableBufferPointer<HandleCell>
  var table: HandleTable

  let measuredLengths: UnsafeMutableBufferPointer<ChannelSize>
  let measuredPayload: UnsafeMutableRawBufferPointer
  let measuredGrants: UnsafeMutableBufferPointer<ObjectGrant>
  let measuredTransfers: UnsafeMutableBufferPointer<UInt64>
  var pair: ChannelPair

  let firstPopulationStorage: PopulationStorage
  let secondPopulationStorage: PopulationStorage
  var firstPopulation: ChannelQueue
  var secondPopulation: ChannelQueue

  init(measuredSlots: Int, populationSlots: Int) {
    let objectHeads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
    let objectCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
    let source = KoidSource()
    for index in 0..<2 {
      (objectHeads + index).initialize(
        to: ObjectHeader(
          source: source, ownerJob: 1, kind: TarwinKind.channel,
          maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    }
    heads = objectHeads
    cells = objectCells
    table = HandleTable(storage: objectCells, salt: 9)!
    let bytes = 32 * 1024
    let lengths: UnsafeMutableBufferPointer<ChannelSize> = .allocate(capacity: 2 * measuredSlots)
    lengths.initialize(repeating: ChannelSize())
    let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * bytes, alignment: 4096)
    let grants: UnsafeMutableBufferPointer<ObjectGrant> = .allocate(
      capacity: 2 * measuredSlots * 64)
    let transferSlots: UnsafeMutableBufferPointer<UInt64> = .allocate(capacity: 2 * measuredSlots)
    transferSlots.initialize(repeating: 0)
    measuredLengths = lengths
    measuredPayload = payload
    measuredGrants = grants
    measuredTransfers = transferSlots
    func queue(_ index: Int) -> ChannelQueue {
      let first = index * measuredSlots
      return ChannelQueue(
        lengths: .init(rebasing: lengths[first..<first + measuredSlots]),
        bytes: .init(rebasing: payload[(index * bytes)..<((index + 1) * bytes)]),
        grants: .init(start: grants.baseAddress! + first * 64, count: measuredSlots * 64),
        transfers: .init(rebasing: transferSlots[first..<first + measuredSlots]))!
    }
    pair = ChannelPair(
      a: .init(objectHeads), b: .init(objectHeads + 1), toA: queue(0), toB: queue(1))!
    let heldMessages = Swift.max(populationSlots, 1)
    let firstStorage = PopulationStorage(messages: heldMessages)
    let secondStorage = PopulationStorage(messages: heldMessages)
    firstPopulationStorage = firstStorage
    secondPopulationStorage = secondStorage
    firstPopulation = firstStorage.makeQueue()
    secondPopulation = secondStorage.makeQueue()
  }

  deinit {
    var transfers = BenchmarkTransfers(store: store)
    firstPopulation.closeReceiver(transfers: &transfers, retire: { _ in })
    secondPopulation.closeReceiver(transfers: &transfers, retire: { _ in })
    pair.close(.a, transfers: &transfers, retire: { _ in }, notify: { _ in })
    pair.close(.b, transfers: &transfers, retire: { _ in }, notify: { _ in })
    table.drain { _ in }
    cells.deinitialize()
    cells.deallocate()
    heads.deinitialize(count: 2)
    heads.deallocate()
    measuredLengths.deinitialize()
    measuredLengths.deallocate()
    measuredPayload.deallocate()
    measuredGrants.deallocate()
    measuredTransfers.deinitialize()
    measuredTransfers.deallocate()
  }

  /// Queue `count` unread copy-on-write messages of 16 KiB in the population
  /// queues; they stay outstanding for the whole measurement.
  func holdCaptures(_ count: Int, source: UnsafeRawBufferPointer) {
    var transfers = BenchmarkTransfers(store: store)
    // The benchmark traffic never carries handles, so using the harness
    // table directly cannot install or move anything.
    var remaining = count
    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    let address = UInt64(UInt(bitPattern: source.baseAddress))
    func writeOne(_ queue: inout ChannelQueue) -> Bool {
      guard queue.writable else { return false }
      return queue.writeCopyOnWrite(
        address: address, byteCount: source.count,
        names: empty, transfers: &transfers, from: &table,
        invalidate: { _ in }, retire: { _ in }) == .ok
    }
    var first = true
    while remaining != 0 {
      if first {
        guard writeOne(&firstPopulation) else { break }
      } else {
        guard writeOne(&secondPopulation) else { break }
      }
      first = !first
      remaining -= 1
    }
    XCTAssertEqual(remaining, 0, "the population queues could not hold the captures")
  }

  /// One copy-on-write write + read round trip of `source` on the measured
  /// pair. Returns false when the transport did not behave exactly.
  func roundTrip(
    source: UnsafeRawBufferPointer, output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    var transfers = BenchmarkTransfers(store: store)
    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    let emptyOut = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
    let written = pair.sendCopyOnWrite(
      from: .a, address: UInt64(UInt(bitPattern: source.baseAddress)), byteCount: source.count,
      names: empty, transfers: &transfers, table: &table,
      invalidate: { _ in }, retire: { _ in }, notify: { _ in })
    guard written == .ok else { return false }
    var size = ChannelSize()
    let read = pair.receive(
      at: .b, into: output, names: emptyOut, table: &table, size: &size,
      transfers: &transfers, notify: { _ in })
    guard read == .ok, size.bytes == source.count else { return false }
    return true
  }
}

/// The §16.1 large-message paths must cost the same whether a handful or
/// hundreds of other captures are outstanding and however many message slots
/// a channel's queues have: every structure involved is fixed storage found
/// by arithmetic, and nothing may scan (Tarwin §16.1, §32).
final class LargeTransferBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func makeSource() -> UnsafeMutableRawBufferPointer {
    let source = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 4096)
    for index in source.indices { source[index] = UInt8(index % 251) }
    return source
  }

  /// Nanoseconds for one write + read round trip of a 16 KiB copy-on-write
  /// message while `population` other captures stay outstanding: the fastest
  /// of equal batches, so a preemption on the shared host does not count.
  private func measureRoundTrip(population: Int) -> Double {
    let harness = LargeBenchmarkHarness(measuredSlots: 4, populationSlots: 256)
    let source = makeSource()
    defer { source.deallocate() }
    let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 4096)
    defer { output.deallocate() }
    harness.holdCaptures(population, source: UnsafeRawBufferPointer(source))
    XCTAssertEqual(harness.store.outstanding, population)
    let batches = 20
    let rounds = 500
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard harness.roundTrip(source: UnsafeRawBufferPointer(source), output: output) else {
          XCTFail("the copy-on-write round trip failed")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(harness.store.outstanding, population)
    return Double(best) / Double(rounds)
  }

  func testCopyOnWriteRoundTripCostsTheSameHoweverManyCapturesAreOutstanding() {
    _ = measureRoundTrip(population: 16)
    let small = measureRoundTrip(population: 16)
    let large = measureRoundTrip(population: 512)
    print("copy-on-write round trip: \(small) ns at 16 outstanding, \(large) ns at 512")
    XCTAssertLessThan(large, small * 4)
  }

  /// Nanoseconds for one round trip on a pair whose queues have `slots`
  /// message slots a direction, with no other captures outstanding.
  private func measureRoundTrip(slots: Int) -> Double {
    let harness = LargeBenchmarkHarness(measuredSlots: slots, populationSlots: 0)
    let source = makeSource()
    defer { source.deallocate() }
    let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 4096)
    defer { output.deallocate() }
    let batches = 20
    let rounds = 500
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard harness.roundTrip(source: UnsafeRawBufferPointer(source), output: output) else {
          XCTFail("the copy-on-write round trip failed")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testCopyOnWriteRoundTripCostsTheSameHoweverManySlotsAQueueHas() {
    _ = measureRoundTrip(slots: 4)
    let small = measureRoundTrip(slots: 4)
    let large = measureRoundTrip(slots: 1024)
    print("copy-on-write round trip: \(small) ns at 4 slots, \(large) ns at 1024")
    XCTAssertLessThan(large, small * 4)
  }

  /// Nanoseconds for one precapture prepare + consume + release + finish
  /// cycle through `LargeMessagePrecapturingTransfers` while `population`
  /// other captures stay outstanding.
  private func measurePrecaptureCycle(population: Int) -> Double {
    let harness = LargeBenchmarkHarness(measuredSlots: 4, populationSlots: 256)
    let source = makeSource()
    defer { source.deallocate() }
    harness.holdCaptures(population, source: UnsafeRawBufferPointer(source))
    XCTAssertEqual(harness.store.outstanding, population)
    let state = UnsafeMutablePointer<LargeMessageTransferPrecaptureState>.allocate(capacity: 1)
    state.initialize(to: LargeMessageTransferPrecaptureState())
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
    }
    var owner = LargeMessagePrecapturingTransfers(
      base: BenchmarkTransfers(store: harness.store), state: state)
    let serialization = BenchmarkSerialization()
    let address = UInt64(UInt(bitPattern: source.baseAddress))
    let batches = 20
    let rounds = 2_000
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        var consumed = false
        largeMessageWithPreparedCapture(
          address: address, byteCount: source.count,
          transfers: &owner, serialization: serialization
        ) { operation in
          if case .captured(let token) = operation.captureCopyOnWrite(
            address: address, byteCount: source.count), token != 0
          {
            operation.releaseCopyOnWrite(token)
            consumed = true
          }
        }
        guard consumed else {
          XCTFail("the prepared capture was not consumed")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(harness.store.outstanding, population)
    return Double(best) / Double(rounds)
  }

  func testPrecaptureCycleCostsTheSameHoweverManyCapturesAreOutstanding() {
    _ = measurePrecaptureCycle(population: 16)
    let small = measurePrecaptureCycle(population: 16)
    let large = measurePrecaptureCycle(population: 512)
    print("precapture cycle: \(small) ns at 16 outstanding, \(large) ns at 512")
    XCTAssertLessThan(large, small * 4)
  }
}

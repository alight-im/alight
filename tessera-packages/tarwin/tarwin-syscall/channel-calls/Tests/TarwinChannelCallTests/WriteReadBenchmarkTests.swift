import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// The measured user-input boundary: a real copy of the payload bytes on
/// every capture, at a fixed cost that does not depend on any population.
private final class BenchInput: ChannelUserInput {
  let userRange: Range<UInt64> = 0x1000..<0x8000
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
  let copy = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
  init() {
    for index in payload.indices { payload[index] = UInt8(index % 241) }
  }
  deinit {
    payload.deallocate()
    copy.deallocate()
  }
  func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? {
    guard names.isEmpty else { return nil }
    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    guard let bytes, bytes.count == 64, bytes.lowerBound == 0x1000 else {
      return body(empty, nil)
    }
    copy.copyMemory(from: UnsafeRawBufferPointer(payload))
    return body(empty, UnsafeRawBufferPointer(copy))
  }
}

/// The measured user-output boundary: one real writable payload span.
private final class BenchOutput: ChannelUserOutput {
  let userRange: Range<UInt64> = 0x1000..<0x8000
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
  deinit { payload.deallocate() }
  func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? {
    guard bytes.count <= 64, names.isEmpty else { return nil }
    return body(
      .init(rebasing: payload.prefix(bytes.count)),
      UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0))
  }
}

private struct BenchEvents: HandleRetirement {
  mutating func invalidate(_ name: UInt64) {}
  func retire(_ header: UnsafePointer<ObjectHeader>) {}
  mutating func lastHandleClosed(koid: UInt64, kind: UInt32) {}
}

/// One channel pair and one handle table behind the syscall providers, in
/// storage pinned for the harness's life. `slots` is the message capacity of
/// each direction's queue; the table's population is set by `filler`,
/// the number of unrelated handles installed before the measurement.
private final class BenchOwner: ChannelNamespace {
  static let objects = 130
  let koids = KoidSource()
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: objects)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16384)
  var table: HandleTable
  let slots: Int
  let lengths: UnsafeMutableBufferPointer<ChannelSize>
  let payload: UnsafeMutableRawBufferPointer
  let grants: UnsafeMutableBufferPointer<ObjectGrant>
  var pair: ChannelPair

  init(slots: Int) {
    self.slots = slots
    for index in 0..<Self.objects {
      (heads + index).initialize(
        to: ObjectHeader(
          source: koids, ownerJob: 1,
          kind: index < 2 ? TarwinKind.channel : TarwinKind.port,
          maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    }
    table = HandleTable(storage: cells, salt: 9)!
    lengths = .allocate(capacity: 2 * slots)
    lengths.initialize(repeating: ChannelSize())
    payload = .allocate(byteCount: 2 * slots * 64, alignment: 4096)
    grants = .allocate(capacity: 2 * slots * 64)
    let lengths = self.lengths
    let payload = self.payload
    let grants = self.grants
    func queue(_ index: Int) -> ChannelQueue {
      let first = index * slots
      return ChannelQueue(
        lengths: .init(rebasing: lengths[first..<first + slots]),
        bytes: .init(rebasing: payload[(first * 64)..<(first * 64 + slots * 64)]),
        grants: .init(start: grants.baseAddress! + first * 64, count: slots * 64))!
    }
    pair = ChannelPair(a: .init(heads), b: .init(heads + 1), toA: queue(0), toB: queue(1))!
  }

  deinit {
    pair.close(.a, retire: { _ in }, notify: { _ in })
    pair.close(.b, retire: { _ in }, notify: { _ in })
    table.drain { _ in }
    for index in 0..<Self.objects { _ = (heads + index).pointee.release() }
    heads.deinitialize(count: Self.objects)
    heads.deallocate()
    cells.deinitialize()
    cells.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    grants.deallocate()
  }

  func install(_ index: Int, rights: UInt64) -> UInt64 {
    guard case .installed(let name) = table.install(.init(heads + index), rights: rights)
    else {
      XCTFail("install failed")
      return 0
    }
    return name
  }

  /// Install `count` unrelated handles round-robin over the harness's port
  /// objects, so the table holds them for the whole measurement.
  func fillTable(_ count: Int) {
    var installed = 0
    while installed < count {
      for index in 2..<Self.objects where installed < count {
        _ = install(index, rights: 4)
        installed += 1
      }
    }
  }

  /// Queue `count` unread 64-byte messages on the way to end B, so the
  /// measured round trip runs with them already queued. Each is balanced
  /// by the measurement's reads: the occupancy stays exactly `count`.
  func fillQueue(_ count: Int, data: UnsafeRawBufferPointer) {
    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    for _ in 0..<count {
      // No measured message carries handles, so the write never installs in
      // or moves from the table it is given.
      let written = pair.send(
        from: .a, data, names: empty, table: &self.table,
        invalidate: { _ in }, retire: { _ in }, notify: { _ in })
      guard written == .ok else {
        XCTFail("the population writes filled the queue early")
        return
      }
    }
  }

  func withPair(
    named: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    body(&pair, &table) { _ in }
  }
}

/// The `Channel.write` and `Channel.read` system calls must cost the same
/// however many other handles the calling process's table holds and however
/// many messages are already queued: every structure on the path is found
/// by hashing or arithmetic and nothing may scan (Tarwin §10.5, §32).
final class WriteReadBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one write + read round trip of a 64-byte message
  /// through the two system-call providers, with the harness prepared by
  /// `prepare`: the fastest of equal batches, so a preemption on the shared
  /// host does not count.
  private func measureRoundTrip(prepare: (BenchOwner) -> Void) -> Double {
    let owner = BenchOwner(slots: 2048)
    let writer = owner.install(0, rights: 8)
    let reader = owner.install(1, rights: 4)
    prepare(owner)
    var writes = ChannelWriteCalls(
      space: owner, memory: BenchInput(), lifecycle: BenchEvents(),
      transfers: ChannelWriteNoPageTransfers())
    var reads = ChannelReceiveCalls(space: owner, memory: BenchOutput())
    let writeWords: [UInt64] = [writer, 0x1000, 64, 0, 0]
    let readWords: [UInt64] = [reader, 0x3000, 64, 0, 0]
    let batches = 20
    let rounds = 500
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        let written = writeWords.withUnsafeBufferPointer {
          writes.invoke(number: TarwinCall.channelWrite, words: $0)
        }
        guard written.status == 0 else {
          XCTFail("the measured write was refused with \(written.code)")
          return .infinity
        }
        let read = readWords.withUnsafeBufferPointer {
          reads.invoke(number: TarwinCall.channelRead, words: $0)
        }
        guard read.status == 0 else {
          XCTFail("the measured read was refused with \(read.code)")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testRoundTripCostsTheSameHoweverManyHandlesTheTableHolds() {
    _ = measureRoundTrip { _ in }
    let small = measureRoundTrip { $0.fillTable(16) }
    let large = measureRoundTrip { $0.fillTable(4096) }
    print("syscall round trip: \(small) ns at 16 table handles, \(large) ns at 4096")
    XCTAssertLessThan(large, small * 4)
  }

  func testRoundTripCostsTheSameHoweverManyMessagesAreQueued() {
    let data = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    defer { data.deallocate() }
    let source = UnsafeRawBufferPointer(data)
    _ = measureRoundTrip { _ in }
    let small = measureRoundTrip { $0.fillQueue(1, data: source) }
    let large = measureRoundTrip { $0.fillQueue(1000, data: source) }
    print("syscall round trip: \(small) ns at 1 queued, \(large) ns at 1000")
    XCTAssertLessThan(large, small * 4)
  }
}

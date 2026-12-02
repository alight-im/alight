import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import TarwinSched
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// §16.4.4 bounds the round trip of a 64-byte call and reply at 0.6 µs on
/// reference devices. The hosted benchmark cannot reproduce device timing,
/// but the kernel-side work it measures — waiter lookup, message delivery,
/// donation, reply and restoration through the production BootstrapCPU
/// boundary — is exactly the work whose cost must stay constant. This test
/// proves that cost does not grow with the number of round trips performed
/// or with unrelated load in the waiter registry, and records the per-round
/// trip cost so a regression in the state machine is visible.
final class DirectSwitchBenchmarkTests: XCTestCase {

  private final class BenchFixture {
    let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
    let senderCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    let receiverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
    let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 8)
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
    let areaBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
    let areaNames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
    let areaSizes = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
    var sender: HandleTable
    var receiver: HandleTable
    var pair: ChannelPair

    init(ids: borrowing KoidSource) {
      for index in 0..<2 {
        (heads + index).initialize(
          to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 15)!)
      }
      (heads + 2).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.service, maximumRights: 0)!)
      lengths.initialize(repeating: ChannelSize())
      areaBytes.initializeMemory(as: UInt8.self, repeating: 0xcc)
      areaNames.initialize(repeating: 0)
      areaSizes.initialize(repeating: ChannelSize())
      sender = HandleTable(storage: senderCells, salt: 31)!
      receiver = HandleTable(storage: receiverCells, salt: 32)!
      let lengths = self.lengths
      let payload = self.payload
      let grants = self.grants
      func queue(_ index: Int) -> ChannelQueue {
        ChannelQueue(
          lengths: .init(start: lengths.baseAddress! + index, count: 1),
          bytes: .init(start: payload.baseAddress! + index * 256, count: 256),
          grants: .init(start: grants.baseAddress! + index * 64, count: 64))!
      }
      pair = ChannelPair(a: .init(heads), b: .init(heads + 1), toA: queue(0), toB: queue(1))!
    }

    convenience init() {
      let ids = KoidSource()
      self.init(ids: ids)
    }

    deinit {
      pair.close(.a, retire: { _ in }, notify: { _ in })
      pair.close(.b, retire: { _ in }, notify: { _ in })
      sender.drain { _ in }
      receiver.drain { _ in }
      for index in 0..<3 { _ = (heads + index).pointee.release() }
      heads.deinitialize(count: 3)
      heads.deallocate()
      senderCells.deinitialize()
      senderCells.deallocate()
      receiverCells.deinitialize()
      receiverCells.deallocate()
      lengths.deinitialize()
      lengths.deallocate()
      payload.deallocate()
      grants.deallocate()
      areaBytes.deallocate()
      areaNames.deinitialize()
      areaNames.deallocate()
      areaSizes.deinitialize()
      areaSizes.deallocate()
    }

    var service: ServiceEnd { ServiceEnd(object: .init(heads + 2), pair: pair, end: .b)! }

    func area(_ index: Int, _ table: borrowing HandleTable) -> ServiceArea {
      ServiceArea(
        bytes: .init(rebasing: areaBytes[index * 128..<(index + 1) * 128]),
        names: .init(rebasing: areaNames[index * 4..<(index + 1) * 4]),
        size: areaSizes.baseAddress! + index, table: table)
    }
    var serverArea: ServiceArea { area(1, receiver) }
    var clientArea: ServiceArea { area(0, sender) }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// One iteration is the complete §16.4 round trip through the production
  /// scheduler boundary: the server parks in Service.receive, the client's
  /// 64-byte call switches directly onto it under donation, and its 64-byte
  /// reply switches back. Batch timings must not grow as iterations accrue;
  /// the state machine touches only fixed slots and per-thread areas.
  func testRoundTripCostDoesNotGrowAtScale() {
    let ids = KoidSource()
    let fixture = BenchFixture(ids: ids)
    let unrelatedCount = 48
    var unrelated: [BenchFixture] = []
    for _ in 0..<unrelatedCount { unrelated.append(BenchFixture(ids: ids)) }
    var cpu = BootstrapCPU(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.background))
    for index in 0..<unrelatedCount {
      XCTAssertTrue(cpu.create(id: UInt64(100 + index), qos: SchedClass.utility))
    }
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<BootstrapCPU>>.allocate(
      capacity: unrelatedCount + 4)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<BootstrapCPU>(slots: storage)!
    let activeStorage = UnsafeMutableBufferPointer<ActiveServiceCallSlot<BootstrapCPU>>.allocate(
      capacity: 1)
    activeStorage.baseAddress!.initialize(to: ActiveServiceCallSlot())
    defer {
      activeStorage.deinitialize()
      activeStorage.deallocate()
    }
    var active = ActiveServiceCalls<BootstrapCPU>(slots: activeStorage)!

    // Keep unrelated services parked in lower slots for the whole benchmark.
    // The measured service is registered after them, so lookup cannot be a
    // slot-order scan without showing up in the per-round-trip cost.
    for index in 0..<unrelatedCount {
      let thread = UInt64(100 + index)
      XCTAssertTrue(cpu.wake(thread, now: 0))
      XCTAssertEqual(cpu.select(now: 0), thread)
      XCTAssertTrue(
        waiters.receive(
          service: unrelated[index].service, pair: unrelated[index].pair,
          into: unrelated[index].serverArea, cpu: &cpu, now: 0))
    }
    XCTAssertEqual(waiters.count, unrelatedCount)
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 1)

    let iterations = 4000
    let batch = 500
    var batchTimes: [UInt64] = []
    var failures = 0
    let request = [UInt8](repeating: 0x5a, count: 64)
    let response = [UInt8](repeating: 0xa5, count: 64)

    request.withUnsafeBytes { requestBytes in
      response.withUnsafeBytes { responseBytes in
        let wireCall = wireRequestMessage(1, byteCount: 64, fill: 0x5a)
        let wireReply = wireReplyMessage(1, byteCount: 64, fill: 0xa5)
        let call = ServiceMessage(
          bytes: wireCall.bytes, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0))
        let reply = ServiceMessage(
          bytes: wireReply.bytes, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0))
        // Assertions live outside the timed loop: each XCTest check costs
        // far more than the state machine being measured.
        var start = Self.nanoseconds()
        var now: UInt64 = 1
        for iteration in 0..<iterations {
          // The server (higher class) is selected and parks in receive.
          now &+= 1
          if cpu.select(now: now, yield: true) != 1 { failures &+= 1 }
          now &+= 1
          if !waiters.receive(
            service: fixture.service, pair: fixture.pair, into: fixture.serverArea,
            cpu: &cpu, now: now)
          { failures &+= 1 }
          // Only the client remains runnable, so it runs and calls.
          now &+= 1
          _ = cpu.wake(2, now: now)
          now &+= 1
          if cpu.select(now: now, yield: true) != 2 { failures &+= 1 }
          now &+= 1
          // Measure the composition edge a kernel syscall uses, not a loose
          // donation token: reservation, direct switch and installation are
          // one table-owned operation.
          if active.submitTracked(
            service: fixture.service, pair: &fixture.pair, from: .a,
            transaction: 1, deadline: .max, now: now, cpu: &cpu,
            waiters: &waiters, message: call, replyTo: fixture.clientArea,
            sender: &fixture.sender, receiver: &fixture.receiver,
            invalidate: { _ in }, retire: { _ in }, notify: { _ in }) != .direct
          { failures &+= 1 }
          now &+= 1
          if active.reply(
            service: fixture.service, transaction: 1, channel: &fixture.pair,
            now: now, cpu: &cpu, message: reply,
            sender: &fixture.receiver, receiver: &fixture.sender,
            invalidate: { _ in }) != .replied
          { failures &+= 1 }
          if (iteration + 1) % batch == 0 {
            let end = Self.nanoseconds()
            batchTimes.append(end - start)
            start = end
          }
        }
      }
    }

    XCTAssertEqual(failures, 0)
    XCTAssertEqual(batchTimes.count, iterations / batch)
    guard let first = batchTimes.first, let last = batchTimes.last else { return }
    let perTrip = Double(last) / Double(batch)
    print("direct-switch round trip: \(perTrip) ns per 64-byte call+reply")
    print("batch times (ns per \(batch) round trips): \(batchTimes)")
    // No accumulation: the final batch must be within noise of the first.
    // A linear scan over accrued state would diverge far beyond this factor.
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "round-trip cost grew from \(first) to \(last) ns per batch over \(iterations) iterations")
    // Generous debug-build ceiling on the shared host. At -Onone without
    // inlining, the fixed-slot state machine costs tens of microseconds here
    // while the Embedded kernel path is the constant-time work §16.4.4 bounds
    // at 0.6 µs on reference devices. This ceiling only rules out accidental
    // scans over unbounded kernel state; the batch comparison above is the
    // scale-invariance gate.
    XCTAssertLessThan(
      perTrip, 200_000,
      "round trip cost \(perTrip) ns exceeds the constant-time bound for the state machine")
  }
}

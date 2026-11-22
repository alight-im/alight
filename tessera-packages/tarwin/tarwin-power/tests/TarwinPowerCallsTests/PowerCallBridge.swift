import TarwinABI
import TarwinKernelCalls
import TarwinPower
import TarwinPowerCalls
import TarwinSyscall
import XCTest

/// The rest of the kernel as the power calls see it: entitlements, port
/// handles with completion capacity, user memory per process, handle tables.
struct Host: PowerCallHost, PowerCallUserMemory {
  var now: UInt64 = 1_000
  var wakeLockEntitled: Set<UInt64> = []
  var wakeEntitled: Set<UInt64> = []
  var frontMost: UInt64 = 0
  var ports: [UInt64: [UInt64: PowerPort]] = [:]
  var room: [UInt64: Int] = [:]
  /// Mapped user bytes per process, keyed by address.
  var memory: [UInt64: [UInt64: UInt8]] = [:]
  var readOnly: Set<UInt64> = []
  var handles: [UInt64: [UInt64: UInt64]] = [:]
  var completions: [(port: UInt64, key: UInt64, result: UInt64)] = []
  var audited: [WakeHolder] = []
  var ended: [(id: UInt64, state: WakeLockState)] = []
  var woken: [WakeAlarm] = []

  mutating func bootNow() -> UInt64 { now }
  mutating func holds(_ entitlement: PowerEntitlement, process: UInt64) -> Bool {
    entitlement == .wakeLock
      ? wakeLockEntitled.contains(process) : wakeEntitled.contains(process)
  }
  mutating func isFrontMost(process: UInt64) -> Bool { frontMost == process }
  mutating func hasAudioOutput(process: UInt64) -> Bool { false }
  mutating func resolvePort(process: UInt64, handle: UInt64) -> PowerPort {
    ports[process]?[handle] ?? .invalidHandle
  }
  mutating func reserveCompletion(port: UInt64) -> Bool {
    guard room[port, default: 0] > 0 else { return false }
    room[port, default: 0] -= 1
    return true
  }
  mutating func cancelCompletion(port: UInt64) { room[port, default: 0] += 1 }
  mutating func copyReason(
    process: UInt64, address: UInt64, into: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool {
    for index in 0..<into.count {
      guard let byte = memory[process]?[address + UInt64(index)] else { return false }
      into[index] = byte
    }
    return true
  }
  mutating func installWakeLock(process: UInt64, lock: UInt64) -> UInt64? {
    let handle = UInt64(handles[process, default: [:]].count) + 0x100
    handles[process, default: [:]][handle] = lock
    return handle
  }
  mutating func complete(port: UInt64, key: UInt64, result: UInt64) {
    completions.append((port, key, result))
  }
  mutating func audit(_ holder: WakeHolder) { audited.append(holder) }
  mutating func wakeLockEnded(_ holder: WakeHolder, state: WakeLockState) {
    ended.append((holder.id, state))
  }
  mutating func wake(_ alarm: WakeAlarm) { woken.append(alarm) }
  mutating func writeBytes(process: UInt64, to: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    guard !readOnly.contains(process) else { return false }
    for index in 0..<from.count {
      guard memory[process]?[to + UInt64(index)] != nil else { return false }
    }
    for index in 0..<from.count { memory[process]![to + UInt64(index)] = from[index] }
    return true
  }
}

private let second: UInt64 = 1_000_000_000
private let userRange: Range<UInt64> = 0x1000..<0x10_0000

/// A kernel's pinned power storage: lock and alarm slots, the power page and
/// the call state built over them.
final class Kernel {
  let lockSlots = UnsafeMutableBufferPointer<WakeLockSlot>.allocate(capacity: 4)
  let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
  let alarmSlots = UnsafeMutableBufferPointer<WakeAlarmSlot>.allocate(capacity: 4)
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  let state = UnsafeMutablePointer<PowerCallState<Host>>.allocate(capacity: 1)
  var writer: PowerPageWriter
  private var built = false

  init() {
    writer = PowerPageWriter(initializing: page)!
  }

  func publish(percent: UInt32, thermal: ThermalBand, updated: UInt64) {
    let sample = PowerSample(
      percent: percent, state: 1, external: 0, thermal: thermal, lowPower: false,
      timeToEmpty: 3_600 * second, timeToFull: 0, drawMilliwatts: 4_200, cpuThrottle: 0,
      gpuThrottle: 0, updated: updated)!
    XCTAssertTrue(writer.publish(sample) {})
  }

  /// Process 7 holds both entitlements, port handle 5 and one mapped page;
  /// process 9 holds nothing but a port and a page.
  func build() -> Bool {
    // A refused composition has consumed the tables; start from fresh slots.
    lockSlots.initialize(repeating: WakeLockSlot())
    buckets.initialize(repeating: -1)
    alarmSlots.initialize(repeating: WakeAlarmSlot())
    var host = Host()
    host.wakeLockEntitled = [7]
    host.wakeEntitled = [7]
    host.ports[7] = [5: .port(500), 6: .wrongType]
    host.ports[9] = [5: .port(900)]
    host.room = [500: 2, 900: 2]
    for process in [UInt64(7), 9] {
      host.memory[process] = [:]
      for offset in UInt64(0)..<256 { host.memory[process]![0x4000 + offset] = 0 }
    }
    for (index, byte) in "sync photos".utf8.enumerated() {
      host.memory[7]![0x4000 + UInt64(index)] = byte
    }
    let policy = WakeLockPolicy(
      cpu: WakeLockKindPolicy(
        scope: .system, defaultTimeout: 30 * second, maximumTimeout: 600 * second)!,
      display: WakeLockKindPolicy(scope: .device(1), defaultTimeout: 0, maximumTimeout: 0)!,
      audio: WakeLockKindPolicy(scope: .device(2), defaultTimeout: 0, maximumTimeout: 0)!,
      network: WakeLockKindPolicy(scope: .device(3), defaultTimeout: 0, maximumTimeout: 0)!)!
    guard
      let made = PowerCallState(
        locks: WakeLocks(slots: lockSlots, deviceBuckets: buckets)!,
        alarms: WakeAlarms(slots: alarmSlots)!, host: host, policy: policy,
        page: UnsafeRawBufferPointer(page))
    else { return false }
    state.initialize(to: made)
    built = true
    return true
  }

  func call(_ process: UInt64, _ number: UInt64, _ words: [UInt64]) -> CallResult {
    var calls = PowerCalls(
      context: PowerCallBridge(state: state, process: process, userRange: userRange)!)
    return words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
  }

  deinit {
    if built { state.deinitialize(count: 1) }
    state.deallocate()
    lockSlots.deallocate()
    buckets.deallocate()
    alarmSlots.deallocate()
    page.deallocate()
  }
}

final class PowerCallBridgeTests: XCTestCase {
  func testNoCallStateExistsBeforeThePowerPageIsPublished() {
    let kernel = Kernel()
    XCTAssertFalse(kernel.build())
    kernel.publish(percent: 80, thermal: .nominal, updated: 900)
    XCTAssertTrue(kernel.build())
  }

  func testTheKernelProcessCannotTrap() {
    let kernel = Kernel()
    kernel.publish(percent: 80, thermal: .nominal, updated: 900)
    XCTAssertTrue(kernel.build())
    XCTAssertNil(PowerCallBridge(state: kernel.state, process: 0, userRange: userRange))
  }

  func testPowerReadTrapReturnsWhatAMappingReaderSees() {
    let kernel = Kernel()
    kernel.publish(percent: 80, thermal: .nominal, updated: 900)
    XCTAssertTrue(kernel.build())
    kernel.publish(percent: 61, thermal: .serious, updated: 2_000)

    XCTAssertEqual(kernel.call(9, TarwinCall.powerRead, [0x4010]).status, 0)
    let expected = readPowerPage(UnsafeRawBufferPointer(kernel.page))!
    var bytes = [UInt8](repeating: 0, count: 4096)
    for index in 0..<64 {
      bytes[index] = kernel.state.pointee.host.memory[9]![0x4010 + UInt64(index)]!
    }
    // The user copy is the record alone; only the first 64 bytes carry it.
    var words = [UInt64](repeating: 0, count: 8)
    for index in 0..<8 {
      for byte in 0..<8 { words[index] |= UInt64(bytes[index * 8 + byte]) << (8 * UInt64(byte)) }
    }
    XCTAssertEqual(UInt32(truncatingIfNeeded: words[0]), expected.percent)
    XCTAssertEqual(UInt32(truncatingIfNeeded: words[1] >> 32), 2)
    XCTAssertEqual(words[7], expected.updated)
    XCTAssertEqual(expected.percent, 61)
    XCTAssertEqual(expected.thermal, .serious)
  }

  func testPowerReadIntoUnwritableMemoryFailsAndWritesNothing() {
    let kernel = Kernel()
    kernel.publish(percent: 80, thermal: .nominal, updated: 900)
    XCTAssertTrue(kernel.build())
    kernel.state.pointee.host.readOnly = [9]
    XCTAssertEqual(kernel.call(9, TarwinCall.powerRead, [0x4000]).code, 1)
    XCTAssertEqual(kernel.state.pointee.host.memory[9]![0x4000], 0)
    // Mapped for only part of the record.
    kernel.state.pointee.host.readOnly = []
    XCTAssertEqual(kernel.call(9, TarwinCall.powerRead, [0x4000 + 200]).code, 1)
    XCTAssertEqual(kernel.state.pointee.host.memory[9]![0x4000 + 200], 0)
  }

  func testAcquireThroughTheTrapHoldsTheSystemAwakeForItsCaller() {
    let kernel = Kernel()
    kernel.publish(percent: 80, thermal: .nominal, updated: 900)
    XCTAssertTrue(kernel.build())
    XCTAssertFalse(kernel.state.pointee.locks.preventsSystemSleep())

    let result = kernel.call(7, TarwinCall.wakeLockAcquire, [0, 0x4000, 11, 0, 5, 77])
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 0)
    XCTAssertTrue(kernel.state.pointee.locks.preventsSystemSleep())
    let completion = kernel.state.pointee.host.completions[0]
    XCTAssertEqual(completion.port, 500)
    XCTAssertEqual(completion.key, 77)
    let lock = kernel.state.pointee.host.handles[7]![completion.result]!
    let holder = kernel.state.pointee.locks.holder(id: lock)!
    XCTAssertEqual(holder.process, 7)
    XCTAssertEqual(kernel.state.pointee.host.audited.map(\.id), [lock])

    // The default cap ends it without the process doing anything.
    kernel.state.pointee.host.now += 30 * second
    kernel.state.pointee.expireWakeLocks()
    XCTAssertFalse(kernel.state.pointee.locks.preventsSystemSleep())
    XCTAssertEqual(kernel.state.pointee.host.ended.map(\.id), [lock])
    XCTAssertEqual(kernel.state.pointee.host.ended.first?.state, .expired)
  }

  func testRefusalsReachTheCallerAsTheirWireErrorsAndLeaveNothing() {
    let kernel = Kernel()
    kernel.publish(percent: 80, thermal: .nominal, updated: 900)
    XCTAssertTrue(kernel.build())
    let invalidArgument = kernel.call(7, TarwinCall.powerRead, []).code
    let acquire = TarwinCall.wakeLockAcquire

    // Unentitled, even with a reason that would fault.
    let notEntitled = kernel.call(9, acquire, [0, 0x9000, 4, 0, 5, 1])
    XCTAssertNotEqual(notEntitled.status, 0)
    XCTAssertNotEqual(notEntitled.code, invalidArgument)
    // Entitled with a faulting reason: the argument is what is wrong.
    XCTAssertEqual(kernel.call(7, acquire, [0, 0x9000, 4, 0, 5, 1]).code, invalidArgument)
    // A handle that is not a port, and one that does not exist.
    let wrongType = kernel.call(7, acquire, [0, 0x4000, 11, 0, 6, 1])
    let invalidHandle = kernel.call(7, acquire, [0, 0x4000, 11, 0, 99, 1])
    XCTAssertNotEqual(wrongType.status, 0)
    XCTAssertNotEqual(invalidHandle.status, 0)
    XCTAssertNotEqual(wrongType.code, invalidHandle.code)
    // A port with no room for the completion.
    kernel.state.pointee.host.room[500] = 0
    let limit = kernel.call(7, acquire, [0, 0x4000, 11, 0, 5, 1])
    XCTAssertNotEqual(limit.status, 0)
    XCTAssertNotEqual(limit.code, notEntitled.code)

    XCTAssertEqual(kernel.state.pointee.locks.count, 0)
    XCTAssertTrue(kernel.state.pointee.host.completions.isEmpty)
    XCTAssertTrue(kernel.state.pointee.host.audited.isEmpty)
    XCTAssertEqual(kernel.state.pointee.host.room[500], 0)
  }

  func testScheduledWakeIsDeliveredOnceWhenDueAndNotBefore() {
    let kernel = Kernel()
    kernel.publish(percent: 80, thermal: .nominal, updated: 900)
    XCTAssertTrue(kernel.build())
    let schedule = TarwinCall.powerScheduleWake
    XCTAssertNotEqual(kernel.call(9, schedule, [5_000, 100, 5, 1]).status, 0)
    XCTAssertEqual(kernel.state.pointee.alarms.count, 0)

    XCTAssertEqual(kernel.call(7, schedule, [5_000, 100, 5, 42]).status, 0)
    XCTAssertEqual(kernel.state.pointee.host.room[500], 1)
    XCTAssertEqual(kernel.state.pointee.deliverWakes(limit: 8), 0)
    kernel.state.pointee.host.now = 5_000
    XCTAssertEqual(kernel.state.pointee.deliverWakes(limit: 8), 1)
    XCTAssertEqual(kernel.state.pointee.deliverWakes(limit: 8), 0)
    let woken = kernel.state.pointee.host.woken
    XCTAssertEqual(woken.count, 1)
    XCTAssertEqual(woken.first?.process, 7)
    XCTAssertEqual(woken.first?.port, 500)
    XCTAssertEqual(woken.first?.key, 42)
  }

  /// The bridge adds a pointer hop and one mapping to the backend: its cost
  /// per trap must not grow with the number of live locks.
  func testAcquireTrapCostDoesNotGrowWithLiveLocks() {
    func nanosecondsPerTrap(capacity: Int) -> Double {
      let slots = UnsafeMutableBufferPointer<WakeLockSlot>.allocate(capacity: capacity)
      let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: capacity)
      let alarmSlots = UnsafeMutableBufferPointer<WakeAlarmSlot>.allocate(capacity: 1)
      let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
      let state = UnsafeMutablePointer<PowerCallState<CountingHost>>.allocate(capacity: 1)
      defer {
        state.deinitialize(count: 1)
        state.deallocate()
        slots.deallocate()
        buckets.deallocate()
        alarmSlots.deallocate()
        page.deallocate()
      }
      slots.initialize(repeating: WakeLockSlot())
      buckets.initialize(repeating: -1)
      alarmSlots.initialize(repeating: WakeAlarmSlot())
      var writer = PowerPageWriter(initializing: page)!
      _ = writer.publish(
        PowerSample(
          percent: 50, state: 1, external: 0, thermal: .nominal, lowPower: false, timeToEmpty: 0,
          timeToFull: 0, drawMilliwatts: 0, cpuThrottle: 0, gpuThrottle: 0, updated: 1)!
      ) {}
      let unlimited = WakeLockKindPolicy(scope: .device(3), defaultTimeout: 0, maximumTimeout: 0)!
      let policy = WakeLockPolicy(
        cpu: WakeLockKindPolicy(scope: .system, defaultTimeout: second, maximumTimeout: 0)!,
        display: unlimited, audio: unlimited, network: unlimited)!
      state.initialize(
        to: PowerCallState(
          locks: WakeLocks(slots: slots, deviceBuckets: buckets)!,
          alarms: WakeAlarms(slots: alarmSlots)!, host: CountingHost(), policy: policy,
          page: UnsafeRawBufferPointer(page))!)
      var calls = PowerCalls(
        context: PowerCallBridge(state: state, process: 7, userRange: userRange)!)
      let words: [UInt64] = [3, 0x4000, 8, 0, 5, 1]
      // Fill all but the measured tail, then time acquisitions on a full table.
      let measured = 1_024
      for _ in 0..<(capacity - measured) {
        _ = words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.wakeLockAcquire, words: $0) }
      }
      let clock = ContinuousClock()
      let elapsed = clock.measure {
        for _ in 0..<measured {
          _ = words.withUnsafeBufferPointer {
            calls.invoke(number: TarwinCall.wakeLockAcquire, words: $0)
          }
        }
      }
      XCTAssertEqual(state.pointee.locks.count, capacity)
      let nanoseconds =
        Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
      return nanoseconds / Double(measured)
    }
    _ = nanosecondsPerTrap(capacity: 2_048)
    let small = nanosecondsPerTrap(capacity: 2_048)
    let large = nanosecondsPerTrap(capacity: 1 << 20)
    print("acquire trap: \(small) ns at 2,048 locks, \(large) ns at 1,048,576 locks")
    XCTAssertLessThan(large, small * 8 + 2_000)
  }
}

/// A host that says yes and keeps nothing, so the benchmark measures the
/// bridge, the backend and the lock table.
struct CountingHost: PowerCallHost, PowerCallUserMemory {
  var next: UInt64 = 0
  mutating func bootNow() -> UInt64 { 1 }
  mutating func holds(_ entitlement: PowerEntitlement, process: UInt64) -> Bool { true }
  mutating func isFrontMost(process: UInt64) -> Bool { true }
  mutating func hasAudioOutput(process: UInt64) -> Bool { true }
  mutating func resolvePort(process: UInt64, handle: UInt64) -> PowerPort { .port(1) }
  mutating func reserveCompletion(port: UInt64) -> Bool { true }
  mutating func cancelCompletion(port: UInt64) {}
  mutating func copyReason(
    process: UInt64, address: UInt64, into: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool {
    into.initialize(repeating: 0x61)
    return true
  }
  mutating func installWakeLock(process: UInt64, lock: UInt64) -> UInt64? {
    next += 1
    return next
  }
  mutating func complete(port: UInt64, key: UInt64, result: UInt64) {}
  mutating func audit(_ holder: WakeHolder) {}
  mutating func wakeLockEnded(_ holder: WakeHolder, state: WakeLockState) {}
  mutating func wake(_ alarm: WakeAlarm) {}
  mutating func writeBytes(process: UInt64, to: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    true
  }
}

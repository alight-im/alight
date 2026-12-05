import Foundation
import TarwinPower
import TarwinSched
import XCTest

/// A ledger over a run book, with the storage both need.
private final class RunLedger {
  let memory: UnsafeMutableRawBufferPointer
  let accounts: UnsafeMutableBufferPointer<EnergyAccountSlot>
  let counters: UnsafeMutableBufferPointer<EnergyCounterSlot>
  let runs: EnergyRunBook
  var ledger: EnergyLedger

  init(id: UInt64 = 31, accountCount: Int, cpuCount: Int) {
    let bytes = EnergyRunBook.byteCount(accountCount: accountCount, cpuCount: cpuCount)!
    memory = .allocate(byteCount: bytes, alignment: 64)
    accounts = .allocate(capacity: accountCount)
    accounts.initialize(repeating: .init())
    counters = .allocate(capacity: 1)
    counters.initialize(repeating: .init())
    runs = EnergyRunBook(id: id, memory: memory, accountCount: accountCount, cpuCount: cpuCount)!
    ledger = EnergyLedger(id: id, accounts: accounts, runs: runs, counters: counters)!
  }

  deinit {
    memory.deallocate()
    accounts.deallocate()
    counters.deallocate()
  }
}

/// The serialized ledger, which the run book has to agree with.
private final class SerialLedger {
  let accounts: UnsafeMutableBufferPointer<EnergyAccountSlot>
  let cpus: UnsafeMutableBufferPointer<EnergyCPUSlot>
  let counters: UnsafeMutableBufferPointer<EnergyCounterSlot>
  var ledger: EnergyLedger

  init(id: UInt64 = 31, accountCount: Int, cpuCount: Int) {
    accounts = .allocate(capacity: accountCount)
    accounts.initialize(repeating: .init())
    cpus = .allocate(capacity: cpuCount)
    cpus.initialize(repeating: .init())
    counters = .allocate(capacity: 1)
    counters.initialize(repeating: .init())
    ledger = EnergyLedger(id: id, accounts: accounts, cpus: cpus, counters: counters)!
  }

  deinit {
    accounts.deallocate()
    cpus.deallocate()
    counters.deallocate()
  }
}

private func model(_ cpu: Int, _ hz: UInt64) -> UInt32? {
  switch hz {
  case 100: return cpu & 1 == 0 ? 3 : 7
  case 200: return 1_234_567
  case 300: return 4_000_000_000
  default: return nil
  }
}

private struct Generator {
  var state: UInt64
  mutating func next(_ bound: UInt64) -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return (state >> 33) % bound
  }
}

final class EnergyRunBookTests: XCTestCase {
  /// The same dispatch history charged CPU by CPU and through the
  /// serialized ledger gives the same usage, at every instant at which
  /// all CPUs have settled and at the close.
  func testAgreesWithTheSerializedLedgerOnARandomHistory() throws {
    let cpuCount = 5
    let accountCount = 4
    let lanes = RunLedger(accountCount: accountCount, cpuCount: cpuCount)
    let serial = SerialLedger(accountCount: accountCount, cpuCount: cpuCount)
    var ours: [EnergyAccount] = []
    var theirs: [EnergyAccount] = []
    for slot in 0..<accountCount {
      ours.append(try XCTUnwrap(lanes.ledger.openProcess(at: slot)))
      theirs.append(try XCTUnwrap(serial.ledger.openProcess(at: slot)))
    }
    var random = Generator(state: 0x5eed)
    var now: UInt64 = 0
    let frequencies: [UInt64] = [100, 200, 300, 150]
    for step in 0..<6_000 {
      // Short and long intervals, so both the part below a microjoule and
      // whole seconds are exercised.
      now += random.next(4) == 0 ? random.next(5_000_000_000) : random.next(900)
      let cpu = Int(random.next(UInt64(cpuCount)))
      let pick = Int(random.next(UInt64(accountCount + 1)))
      let hz = pick == accountCount ? 0 : frequencies[Int(random.next(4))]
      XCTAssertTrue(
        lanes.runs.switchCPU(
          cpu, at: now, to: pick == accountCount ? nil : ours[pick], frequencyHz: hz,
          model: model))
      XCTAssertTrue(
        serial.ledger.switchCPU(
          cpu, at: now, to: pick == accountCount ? nil : theirs[pick], frequencyHz: hz,
          model: model))
      if step % 500 == 499 {
        for each in 0..<cpuCount { XCTAssertTrue(lanes.runs.settle(cpu: each, at: now)) }
        for slot in 0..<accountCount {
          XCTAssertEqual(
            lanes.ledger.sample(ours[slot], at: now), serial.ledger.sample(theirs[slot], at: now),
            "account \(slot) at step \(step)")
        }
      }
    }
    for cpu in 0..<cpuCount {
      XCTAssertTrue(lanes.runs.switchCPU(cpu, at: now, to: nil, frequencyHz: 0, model: model))
      XCTAssertTrue(serial.ledger.switchCPU(cpu, at: now, to: nil, frequencyHz: 0, model: model))
    }
    for slot in 0..<accountCount {
      let closed = try XCTUnwrap(lanes.ledger.close(ours[slot]))
      XCTAssertEqual(closed, serial.ledger.close(theirs[slot]))
      XCTAssertGreaterThan(closed.runtimeNs, 0)
    }
  }

  /// A frequency change in the middle of a run charges each part at its
  /// own rate, as two dispatches of the same process do in the ledger.
  func testFrequencyChangeSplitsARun() throws {
    let lanes = RunLedger(accountCount: 1, cpuCount: 1)
    let serial = SerialLedger(accountCount: 1, cpuCount: 1)
    let ours = try XCTUnwrap(lanes.ledger.openProcess(at: 0))
    let theirs = try XCTUnwrap(serial.ledger.openProcess(at: 0))
    XCTAssertTrue(lanes.runs.switchCPU(0, at: 10, to: ours, frequencyHz: 100, model: model))
    XCTAssertTrue(lanes.runs.frequencyChanged(cpu: 0, at: 2_000_000_010, frequencyHz: 200, model: model))
    XCTAssertTrue(lanes.runs.frequencyChanged(cpu: 0, at: 2_500_000_010, frequencyHz: 150, model: model))
    XCTAssertTrue(lanes.runs.switchCPU(0, at: 2_500_000_500, to: nil, frequencyHz: 0, model: model))
    XCTAssertTrue(serial.ledger.switchCPU(0, at: 10, to: theirs, frequencyHz: 100, model: model))
    XCTAssertTrue(serial.ledger.switchCPU(0, at: 2_000_000_010, to: theirs, frequencyHz: 200, model: model))
    XCTAssertTrue(serial.ledger.switchCPU(0, at: 2_500_000_010, to: theirs, frequencyHz: 150, model: model))
    XCTAssertTrue(serial.ledger.switchCPU(0, at: 2_500_000_500, to: nil, frequencyHz: 0, model: model))
    let closed = try XCTUnwrap(lanes.ledger.close(ours))
    XCTAssertEqual(closed, serial.ledger.close(theirs))
    XCTAssertEqual(closed.unmodelledNs, 490)
    // A running CPU cannot be at zero hertz, and an idle one has no rate.
    let again = try XCTUnwrap(lanes.ledger.openProcess(at: 0))
    XCTAssertTrue(lanes.runs.frequencyChanged(cpu: 0, at: 3_000_000_000, frequencyHz: 200, model: model))
    XCTAssertTrue(lanes.runs.switchCPU(0, at: 3_000_000_000, to: again, frequencyHz: 100, model: model))
    XCTAssertFalse(lanes.runs.frequencyChanged(cpu: 0, at: 3_000_000_100, frequencyHz: 0, model: model))
    XCTAssertTrue(lanes.runs.settle(cpu: 0, at: 3_000_000_100))
    XCTAssertEqual(lanes.ledger.sample(again, at: 0)?.runtimeNs, 100)
  }

  /// What a refused boundary leaves behind: nothing.
  func testRefusedBoundariesChangeNothing() throws {
    let lanes = RunLedger(accountCount: 2, cpuCount: 2)
    let first = try XCTUnwrap(lanes.ledger.openProcess(at: 0))
    let second = try XCTUnwrap(lanes.ledger.openProcess(at: 1))
    XCTAssertTrue(lanes.runs.switchCPU(0, at: 1_000, to: first, frequencyHz: 100, model: model))
    // Time before the CPU's last boundary, a wrong pairing, a CPU that
    // does not exist.
    XCTAssertFalse(lanes.runs.switchCPU(0, at: 999, to: second, frequencyHz: 100, model: model))
    XCTAssertFalse(lanes.runs.settle(cpu: 0, at: 999))
    XCTAssertFalse(lanes.runs.switchCPU(0, at: 2_000, to: second, frequencyHz: 0, model: model))
    XCTAssertFalse(lanes.runs.switchCPU(0, at: 2_000, to: nil, frequencyHz: 100, model: model))
    XCTAssertFalse(lanes.runs.switchCPU(2, at: 2_000, to: second, frequencyHz: 100, model: model))
    XCTAssertEqual(lanes.runs.boundProcessSlot(cpu: 0), 0)
    // The serialized entry of a ledger over a run book is not a second
    // way in.
    XCTAssertFalse(lanes.ledger.switchCPU(0, at: 2_000, to: second, frequencyHz: 100, model: model))
    XCTAssertTrue(lanes.runs.switchCPU(0, at: 3_000, to: nil, frequencyHz: 0, model: model))
    XCTAssertEqual(lanes.ledger.close(first)?.runtimeNs, 2_000)
    XCTAssertEqual(lanes.ledger.close(second)?.runtimeNs, 0)
  }

  /// An account stays open while a CPU runs for it, and a closed
  /// account's token charges nothing, also after its slot is reused.
  func testCloseWaitsForRunningCPUsAndOldTokensAreRefused() throws {
    let lanes = RunLedger(accountCount: 1, cpuCount: 2)
    let old = try XCTUnwrap(lanes.ledger.openProcess(at: 0))
    XCTAssertTrue(lanes.runs.switchCPU(0, at: 0, to: old, frequencyHz: 100, model: model))
    XCTAssertTrue(lanes.runs.switchCPU(1, at: 0, to: old, frequencyHz: 100, model: model))
    XCTAssertTrue(lanes.runs.switchCPU(0, at: 50, to: nil, frequencyHz: 0, model: model))
    XCTAssertNil(lanes.ledger.close(old))
    // The refused close left the account usable.
    XCTAssertTrue(lanes.runs.switchCPU(0, at: 60, to: old, frequencyHz: 100, model: model))
    XCTAssertTrue(lanes.runs.switchCPU(0, at: 70, to: nil, frequencyHz: 0, model: model))
    XCTAssertTrue(lanes.runs.switchCPU(1, at: 100, to: nil, frequencyHz: 0, model: model))
    XCTAssertEqual(lanes.ledger.close(old)?.runtimeNs, 160)
    XCTAssertFalse(lanes.runs.switchCPU(0, at: 200, to: old, frequencyHz: 100, model: model))
    let new = try XCTUnwrap(lanes.ledger.openProcess(at: 0))
    XCTAssertFalse(lanes.runs.switchCPU(0, at: 200, to: old, frequencyHz: 100, model: model))
    XCTAssertTrue(lanes.runs.switchCPU(0, at: 200, to: new, frequencyHz: 100, model: model))
    XCTAssertTrue(lanes.runs.switchCPU(0, at: 260, to: nil, frequencyHz: 0, model: model))
    XCTAssertEqual(lanes.ledger.close(new)?.runtimeNs, 60)
    // An account of another ledger is not one of this book's.
    let other = RunLedger(id: 32, accountCount: 1, cpuCount: 1)
    let foreign = try XCTUnwrap(other.ledger.openProcess(at: 0))
    XCTAssertFalse(lanes.runs.switchCPU(0, at: 300, to: foreign, frequencyHz: 100, model: model))
  }

  /// A ledger takes a run book only when it is its own and unused.
  func testALedgerNeedsItsOwnFreshBook() throws {
    let lanes = RunLedger(accountCount: 2, cpuCount: 1)
    let accounts = UnsafeMutableBufferPointer<EnergyAccountSlot>.allocate(capacity: 2)
    accounts.initialize(repeating: .init())
    let counters = UnsafeMutableBufferPointer<EnergyCounterSlot>.allocate(capacity: 1)
    counters.initialize(repeating: .init())
    defer {
      accounts.deallocate()
      counters.deallocate()
    }
    func accepted(_ id: UInt64, _ runs: EnergyRunBook) -> Bool {
      EnergyLedger(id: id, accounts: accounts, runs: runs, counters: counters) != nil
    }
    XCTAssertFalse(accepted(99, lanes.runs))
    XCTAssertNotNil(lanes.ledger.openProcess(at: 0))
    XCTAssertFalse(accepted(31, lanes.runs))
    let bytes = try XCTUnwrap(EnergyRunBook.byteCount(accountCount: 1, cpuCount: 1))
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes + 128, alignment: 64)
    defer { memory.deallocate() }
    let small = try XCTUnwrap(EnergyRunBook(id: 31, memory: memory, accountCount: 1, cpuCount: 1))
    XCTAssertFalse(accepted(31, small))
    let fits = try XCTUnwrap(EnergyRunBook(id: 31, memory: memory, accountCount: 2, cpuCount: 1))
    XCTAssertTrue(accepted(31, fits))
    XCTAssertNil(
      EnergyRunBook(
        id: 31, memory: UnsafeMutableRawBufferPointer(rebasing: memory[8...]), accountCount: 1,
        cpuCount: 1))
    XCTAssertNil(
      EnergyRunBook(
        id: 31, memory: UnsafeMutableRawBufferPointer(rebasing: memory[..<64]), accountCount: 1,
        cpuCount: 1))
    XCTAssertNil(EnergyRunBook(id: 0, memory: memory, accountCount: 1, cpuCount: 1))
  }

  /// CPUs switching at once between the same processes while the ledger
  /// samples: nothing is lost or counted twice, and no sample goes back.
  func testConcurrentCPUsAndSamplerLoseNothing() throws {
    let cpuCount = 4
    let accountCount = 3
    let switches = 40_000
    let lanes = RunLedger(accountCount: accountCount, cpuCount: cpuCount)
    var tokens: [EnergyAccount] = []
    for slot in 0..<accountCount { tokens.append(try XCTUnwrap(lanes.ledger.openProcess(at: slot))) }
    let runs = lanes.runs
    let accounts = tokens
    let failures = NSLock()
    nonisolated(unsafe) var failed = 0
    nonisolated(unsafe) var expectedRuntime = [[UInt64]](
      repeating: [UInt64](repeating: 0, count: accountCount), count: cpuCount)
    nonisolated(unsafe) var expectedFemto = [[UInt64]](
      repeating: [UInt64](repeating: 0, count: accountCount), count: cpuCount)
    let done = DispatchGroup()
    let finished = NSLock()
    nonisolated(unsafe) var running = cpuCount
    for cpu in 0..<cpuCount {
      done.enter()
      Thread.detachNewThread {
        var random = Generator(state: UInt64(cpu) &* 977 &+ 13)
        var now: UInt64 = 0
        var bad = 0
        var runtime = [UInt64](repeating: 0, count: accountCount)
        var femto = [UInt64](repeating: 0, count: accountCount)
        for _ in 0..<switches {
          let pick = Int(random.next(UInt64(accountCount)))
          if !runs.switchCPU(cpu, at: now, to: accounts[pick], frequencyHz: 200, model: model) {
            bad += 1
          }
          let length = 1 + random.next(3_000)
          now += length
          if random.next(8) == 0, !runs.settle(cpu: cpu, at: now - length / 2) { bad += 1 }
          runtime[pick] += length
          femto[pick] += length * 1_234_567
        }
        if !runs.switchCPU(cpu, at: now, to: nil, frequencyHz: 0, model: model) { bad += 1 }
        failures.lock()
        failed += bad
        expectedRuntime[cpu] = runtime
        expectedFemto[cpu] = femto
        failures.unlock()
        finished.lock()
        running -= 1
        finished.unlock()
        done.leave()
      }
    }
    var previous = [UInt64](repeating: 0, count: accountCount)
    var previousEnergy = [UInt64](repeating: 0, count: accountCount)
    var samples = 0
    while true {
      finished.lock()
      let left = running
      finished.unlock()
      for slot in 0..<accountCount {
        let usage = try XCTUnwrap(lanes.ledger.sample(tokens[slot], at: 0))
        XCTAssertGreaterThanOrEqual(usage.runtimeNs, previous[slot])
        XCTAssertGreaterThanOrEqual(usage.cpu.microjoules, previousEnergy[slot])
        previous[slot] = usage.runtimeNs
        previousEnergy[slot] = usage.cpu.microjoules
      }
      samples += 1
      if left == 0 { break }
    }
    done.wait()
    XCTAssertEqual(failed, 0)
    XCTAssertGreaterThan(samples, 1)
    for slot in 0..<accountCount {
      let closed = try XCTUnwrap(lanes.ledger.close(tokens[slot]))
      let runtime = expectedRuntime.reduce(0) { $0 + $1[slot] }
      let femto = expectedFemto.reduce(0) { $0 + $1[slot] }
      XCTAssertEqual(closed.runtimeNs, runtime)
      XCTAssertEqual(closed.unmodelledNs, 0)
      XCTAssertEqual(closed.cpu.microjoules, femto / 1_000_000_000)
      XCTAssertEqual(closed.cpu.fraction, femto % 1_000_000_000)
    }
  }

  /// The cost of a switch does not depend on how many CPUs and accounts
  /// the book was made for.
  func testSwitchCostDoesNotGrowWithCapacity() throws {
    func quietest(_ capacity: Int) throws -> UInt64 {
      let lanes = RunLedger(accountCount: capacity, cpuCount: capacity)
      let first = try XCTUnwrap(lanes.ledger.openProcess(at: 0))
      let last = try XCTUnwrap(lanes.ledger.openProcess(at: capacity - 1))
      let runs = lanes.runs
      let cpu = capacity - 1
      var best = UInt64.max
      var now: UInt64 = 0
      var failures = 0
      for _ in 0..<8 {
        let start = DispatchTime.now().uptimeNanoseconds
        for iteration in 0..<20_000 {
          now += 700
          if !runs.switchCPU(
            cpu, at: now, to: iteration & 1 == 0 ? first : last,
            frequencyHz: iteration & 2 == 0 ? 100 : 200, model: model)
          { failures += 1 }
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      }
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(
        (lanes.ledger.sample(first, at: 0)?.runtimeNs ?? 0)
          + (lanes.ledger.sample(last, at: 0)?.runtimeNs ?? 0), now - 700)
      return best
    }
    let small = try quietest(16)
    let large = try quietest(4_096)
    print(
      "energy run-book switch, quietest 20000: capacity16=\(small) ns, capacity4096=\(large) ns "
        + "(\(Double(large) / 20_000) ns per switch)")
    XCTAssertLessThanOrEqual(large, small * 3, "switch cost grew with capacity")
  }
}

// MARK: The scheduler machine

private struct RecordingMachine: SchedulerMachine {
  var ended: [UInt64] = []
  var began: [UInt64] = []
  var events = 0
  mutating func save(thread: UInt64) {}
  mutating func restore(thread: UInt64) {}
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) { ended.append(charging) }
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) { began.append(charging) }
  mutating func schedulerEvent(_ event: SchedulerEvent) { events += 1 }
}

private struct TableBinding: EnergyDispatchBinding {
  var now: UInt64 = 0
  var hz: UInt64 = 100
  var accounts: [UInt64: EnergyAccount] = [:]
  mutating func monotonicNow() -> UInt64 { now }
  mutating func energyAccount(thread: UInt64) -> EnergyAccount? { accounts[thread] }
  mutating func frequencyHz(cpu: Int) -> UInt64 { hz }
}

final class EnergyAccountingMachineTests: XCTestCase {
  private func withModels(_ body: (UnsafePointer<CPUEnergyModelSet>) throws -> Void) throws {
    let points = UnsafeMutableBufferPointer<CPUEnergyPoint>.allocate(capacity: 2)
    _ = points.initialize(
      fromContentsOf: [
        try XCTUnwrap(CPUEnergyPoint(frequencyHz: 100, powerMicrowatts: 2_000_000)),
        try XCTUnwrap(CPUEnergyPoint(frequencyHz: 200, powerMicrowatts: 6_000_000)),
      ])
    let ranges = UnsafeMutableBufferPointer<CPUEnergyRange>.allocate(capacity: 1)
    ranges.initialize(repeating: try XCTUnwrap(CPUEnergyRange(start: 0, count: 2)))
    let models = UnsafeMutablePointer<CPUEnergyModelSet>.allocate(capacity: 1)
    defer {
      models.deallocate()
      points.deallocate()
      ranges.deallocate()
    }
    guard
      let set = CPUEnergyModelSet(
        points: UnsafeBufferPointer(points), ranges: UnsafeBufferPointer(ranges))
    else { return XCTFail("model refused") }
    models.initialize(to: set)
    defer { models.deinitialize(count: 1) }
    try body(UnsafePointer(models))
  }

  /// Driven by the real run queue: a server working on its caller's
  /// scheduling context is charged to the caller's process, at the
  /// frequency the CPU had during each part of the run.
  func testDonatedServiceIsChargedToTheCallerThroughTheRunQueue() throws {
    try withModels { models in
      let lanes = RunLedger(accountCount: 2, cpuCount: 1)
      let caller = try XCTUnwrap(lanes.ledger.openProcess(at: 0))
      let server = try XCTUnwrap(lanes.ledger.openProcess(at: 1))
      var machine = EnergyAccountingMachine(
        machine: RecordingMachine(), binding: TableBinding(accounts: [1: caller, 2: server]),
        runs: lanes.runs, models: models, cpu: 0)
      var cpu = BootstrapCPU(now: 0, identity: 1)
      for thread in UInt64(1)...2 { XCTAssertTrue(cpu.create(id: thread, qos: SchedClass.normal)) }
      var running: UInt64 = 0
      var charging: UInt64 = 0
      func follow(at now: UInt64) {
        machine.binding.now = now
        guard cpu.running != running || cpu.charging != charging else { return }
        machine.endCPUAccounting(executing: running, charging: charging)
        running = cpu.running
        charging = cpu.charging
        machine.beginCPUAccounting(executing: running, charging: charging)
      }
      XCTAssertTrue(cpu.wake(2, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 2)
      follow(at: 0)
      let wait = try XCTUnwrap(cpu.waitForService(7, now: 1_000_000_000))
      XCTAssertTrue(cpu.wake(1, now: 1_000_000_000))
      XCTAssertEqual(cpu.select(now: 1_000_000_000), 1)
      follow(at: 1_000_000_000)
      let loan = try XCTUnwrap(cpu.call(7, waiting: wait, now: 2_000_000_000) { true })
      XCTAssertEqual(cpu.running, 2)
      XCTAssertEqual(cpu.charging, 1)
      follow(at: 2_000_000_000)
      // The cluster is sped up while the server works for the caller.
      machine.binding.now = 3_000_000_000
      machine.binding.hz = 200
      machine.frequencyChanged()
      XCTAssertTrue(cpu.reply(loan, now: 4_000_000_000) { true })
      follow(at: 4_000_000_000)
      machine.binding.now = 4_500_000_000
      machine.settleEnergy()
      XCTAssertFalse(machine.energyAccountingFailed)
      // The server ran one second for itself at 2 W; the caller ran one
      // second itself and one donated at 2 W, one donated at 6 W and half
      // a second itself at 6 W.
      let own = try XCTUnwrap(lanes.ledger.sample(server, at: 0))
      XCTAssertEqual(own.runtimeNs, 1_000_000_000)
      XCTAssertEqual(own.cpu.microjoules, 2_000_000)
      let charged = try XCTUnwrap(lanes.ledger.sample(caller, at: 0))
      XCTAssertEqual(charged.runtimeNs, 3_500_000_000)
      XCTAssertEqual(charged.cpu.microjoules, 13_000_000)
      XCTAssertEqual(charged.unmodelledNs, 0)
      // The machine underneath saw every boundary too.
      XCTAssertEqual(machine.machine.began, machine.machine.ended.dropFirst() + [1])
    }
  }

  /// A thread without a process is charged to nobody, a frequency the
  /// model does not have is unmodelled time, and time going backwards is
  /// reported rather than charged.
  func testKernelThreadsUnknownFrequenciesAndAClockThatGoesBack() throws {
    try withModels { models in
      let lanes = RunLedger(accountCount: 1, cpuCount: 1)
      let app = try XCTUnwrap(lanes.ledger.openProcess(at: 0))
      var machine = EnergyAccountingMachine(
        machine: RecordingMachine(), binding: TableBinding(accounts: [5: app]), runs: lanes.runs,
        models: models, cpu: 0)
      machine.beginCPUAccounting(executing: 9, charging: 9)
      XCTAssertNil(lanes.runs.boundProcessSlot(cpu: 0))
      machine.binding.now = 400
      machine.endCPUAccounting(executing: 9, charging: 9)
      machine.binding.hz = 150
      machine.beginCPUAccounting(executing: 5, charging: 5)
      XCTAssertEqual(lanes.runs.boundProcessSlot(cpu: 0), 0)
      machine.binding.now = 1_000
      machine.endCPUAccounting(executing: 5, charging: 5)
      // Idle on both sides of a switch is no run.
      machine.endCPUAccounting(executing: 0, charging: 0)
      machine.beginCPUAccounting(executing: 0, charging: 0)
      XCTAssertFalse(machine.energyAccountingFailed)
      machine.schedulerEvent(.wakeUp(cpu: 0, thread: 5, at: 1_000))
      XCTAssertEqual(machine.machine.events, 1)
      machine.binding.now = 900
      machine.beginCPUAccounting(executing: 5, charging: 5)
      XCTAssertTrue(machine.energyAccountingFailed)
      XCTAssertNil(lanes.runs.boundProcessSlot(cpu: 0))
      let usage = try XCTUnwrap(lanes.ledger.close(app))
      XCTAssertEqual(usage.runtimeNs, 600)
      XCTAssertEqual(usage.unmodelledNs, 600)
      XCTAssertEqual(usage.cpu.microjoules, 0)
    }
  }

  /// The actuator's observer form carries the accepted control point's
  /// frequency itself: the accounting boundary does not re-read a possibly
  /// stale binding value.
  func testAcceptedWriteFrequencyIsTheAccountingBoundaryEvidence() throws {
    try withModels { models in
      let lanes = RunLedger(accountCount: 1, cpuCount: 1)
      let app = try XCTUnwrap(lanes.ledger.openProcess(at: 0))
      var machine = EnergyAccountingMachine(
        machine: RecordingMachine(), binding: TableBinding(accounts: [5: app]), runs: lanes.runs,
        models: models, cpu: 0)

      machine.beginCPUAccounting(executing: 5, charging: 5)
      machine.binding.now = 1_000_000_000
      machine.frequencyWriteAccepted(cpu: 0, hz: 200)
      machine.binding.now = 2_000_000_000
      machine.endCPUAccounting(executing: 5, charging: 5)

      XCTAssertFalse(machine.energyAccountingFailed)
      let usage = try XCTUnwrap(lanes.ledger.close(app))
      XCTAssertEqual(usage.runtimeNs, 2_000_000_000)
      XCTAssertEqual(usage.cpu.microjoules, 8_000_000)
      XCTAssertEqual(usage.unmodelledNs, 0)
    }
  }
}

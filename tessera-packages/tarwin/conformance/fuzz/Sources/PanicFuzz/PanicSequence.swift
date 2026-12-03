import FuzzCore
import TarwinPanic

/// A machine for the panic sequence of section 30.1: some CPUs answer the
/// stop interrupt, some only the forced stop, some never or too late; the
/// clock may stand still or run backwards; and the panic path itself may
/// fail again, on the same CPU or on another one.
final class PanicMachine {
  enum Event: Equatable {
    case mask(UInt32)
    case capture(UInt32)
    case extendWatchdog(UInt32)
    case publish(UInt32, PanicCause)
    case requestStop(UInt32)
    case forceStop(UInt32, UInt32)
    case writeRecord(UInt32, PanicCause)
    case dump(UInt32)
    case reset(UInt32)
  }

  let state = PanicState()
  let area: PanicCaptureArea
  private let storage: UnsafeMutableRawBufferPointer
  let cpuCount: UInt32
  let owner: UInt32
  let image: KernelImageKind
  let budget: PanicStopBudget
  var online: UInt32
  let answers: UInt32
  let answersForced: UInt32
  let answersLate: UInt32
  let clockStep: Int64
  let recordOutcome: PanicRecordOutcome
  let dumpWrites: Bool
  let failSite: UInt8
  let failElsewhere: Bool
  let second: PanicCause

  var clock: UInt64 = 1 << 40
  var events: [Event] = []
  var relaxes: UInt64 = 0
  var failed = false
  var secondOutcome: PanicOutcome?
  var secondCPU: UInt32 = 0
  var unmaskedRuns = 0
  var statusAtRecord: [PanicCaptureStatus] = []

  init?(_ bytes: inout FuzzBytes, second: PanicCause) {
    cpuCount = 1 + UInt32(bytes.u8() % 6)
    owner = UInt32(bytes.u8()) % cpuCount
    online = UInt32(bytes.u8()) | 1 << owner
    answers = UInt32(bytes.u8())
    answersForced = UInt32(bytes.u8())
    answersLate = UInt32(bytes.u8())
    clockStep = Int64(Int8(bitPattern: bytes.u8())) * 100_000_000
    recordOutcome = [.unavailable, .ramOnly, .ramAndFirmware][Int(bytes.u8() % 3)]
    let flags = bytes.u8()
    image = flags & 1 == 0 ? .release : .debug
    dumpWrites = flags & 2 != 0
    failElsewhere = flags & 4 != 0
    failSite = bytes.u8() % 8
    self.second = second
    guard
      let budget = PanicStopBudget(
        interruptNanoseconds: 1_000_000_000, forcedNanoseconds: 1_000_000_000,
        pollLimit: 1 + UInt64(bytes.u8() % 6)),
      let needed = PanicCaptureArea.bytesRequired(
        cpuCount: cpuCount, registerCapacity: 16, frameCapacity: 4)
    else { return nil }
    self.budget = budget
    storage = UnsafeMutableRawBufferPointer.allocate(byteCount: needed, alignment: 8)
    guard
      let area = PanicCaptureArea(
        storage: storage, cpuCount: cpuCount, registerCapacity: 16, frameCapacity: 4)
    else {
      storage.deallocate()
      return nil
    }
    self.area = area
    secondCPU = (owner + 1) % cpuCount
    if failElsewhere && cpuCount > 1 { online |= 1 << secondCPU }
  }

  deinit { storage.deallocate() }

  func isOnline(_ cpu: UInt32) -> Bool { cpu < 32 && online >> cpu & 1 != 0 }
  var onlineOthers: UInt32 {
    var count: UInt32 = 0
    for cpu in 0..<cpuCount where cpu != owner && isOnline(cpu) { count += 1 }
    return count
  }

  /// Panic on `cpu` and note whether the sequence began by masking it.
  func panic(_ cause: PanicCause, cpu: UInt32) -> PanicOutcome {
    let start = events.count
    var platform = Platform(machine: self, cpu: cpu)
    let outcome = state.run(cause, cpu: cpu, image: image, area: area, budget: budget, platform: &platform)
    if start >= events.count || events[start] != .mask(cpu) { unmaskedRuns += 1 }
    return outcome
  }

  func stop(_ cpu: UInt32, _ source: PanicStopSource) -> Bool {
    var platform = Platform(machine: self, cpu: cpu)
    return state.handleStop(cpu: cpu, source: source, area: area, platform: &platform)
  }

  /// The panic path fails once more at the chosen step.
  func failAgain(at site: UInt8, cpu: UInt32) {
    guard site == failSite, cpu == owner, !failed else { return }
    failed = true
    if failElsewhere && cpuCount > 1 {
      secondOutcome = panic(second, cpu: secondCPU)
    } else {
      secondCPU = owner
      secondOutcome = panic(second, cpu: owner)
    }
  }

  func statuses() -> [PanicCaptureStatus] { (0..<cpuCount).map { area.status(cpu: $0) } }

  struct Platform: PanicPlatform {
    let machine: PanicMachine
    let cpu: UInt32

    mutating func maskInterrupts() { machine.events.append(.mask(cpu)) }
    mutating func monotonicNow() -> UInt64 {
      machine.clock = UInt64(bitPattern: Int64(bitPattern: machine.clock) &+ machine.clockStep)
      return machine.clock
    }
    mutating func relax() { machine.relaxes += 1 }
    func isOnline(_ cpu: UInt32) -> Bool { machine.isOnline(cpu) }
    mutating func capture(cpu: UInt32, into area: borrowing PanicCaptureArea) {
      machine.events.append(.capture(cpu))
      _ = area.putRegisterByte(cpu: cpu, offset: 0, UInt8(truncatingIfNeeded: cpu))
      _ = area.appendFrame(cpu: cpu, 0x4000 + UInt64(cpu))
      machine.failAgain(at: 1, cpu: self.cpu)
    }
    mutating func extendWatchdog() {
      machine.events.append(.extendWatchdog(cpu))
      machine.failAgain(at: 7, cpu: cpu)
    }
    mutating func publish(_ cause: PanicCause, time: UInt64) {
      machine.events.append(.publish(cpu, cause))
      machine.failAgain(at: 2, cpu: cpu)
    }
    mutating func requestStop(excluding cpu: UInt32) {
      machine.events.append(.requestStop(self.cpu))
      for other in 0..<machine.cpuCount
      where other != cpu && machine.isOnline(other) && machine.answers >> other & 1 != 0 {
        _ = machine.stop(other, .interrupt)
      }
      machine.failAgain(at: 3, cpu: self.cpu)
    }
    mutating func forceStop(_ cpu: UInt32) {
      machine.events.append(.forceStop(self.cpu, cpu))
      if cpu < machine.cpuCount && machine.answersForced >> cpu & 1 != 0 {
        _ = machine.stop(cpu, .nonMaskable)
      }
    }
    mutating func writeRecord(_ cause: PanicCause, from area: borrowing PanicCaptureArea)
      -> PanicRecordOutcome
    {
      machine.events.append(.writeRecord(cpu, cause))
      if machine.statusAtRecord.isEmpty { machine.statusAtRecord = machine.statuses() }
      // CPUs that answer only now are too late for the record.
      for other in 0..<machine.cpuCount
      where other != machine.owner && machine.isOnline(other) && machine.answersLate >> other & 1 != 0 {
        _ = machine.stop(other, .nonMaskable)
      }
      machine.failAgain(at: 4, cpu: cpu)
      return machine.recordOutcome
    }
    mutating func writeKernelDump() -> Bool {
      machine.events.append(.dump(cpu))
      machine.failAgain(at: 5, cpu: cpu)
      return machine.dumpWrites
    }
    mutating func reset() {
      machine.events.append(.reset(cpu))
      machine.failAgain(at: 6, cpu: cpu)
    }
  }
}

extension PanicFuzz {
  static func sequence(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let first = PanicCause.assertion(cpu: 0, pc: 0x1111, site: 0x2222)
    let second = PanicCause.kernelFault(cpu: 1, pc: 0x3333, address: 0x4444, syndrome: 0x5555)
    guard let machine = PanicMachine(&bytes, second: second) else {
      return FuzzEvaluation(outcome: "sequence:no-machine")
    }
    var evaluation = FuzzEvaluation(outcome: "sequence")
    // A stop request with no panic behind it is ignored.
    let early = machine.stop((machine.owner + 1) % machine.cpuCount, .interrupt)
    evaluation.require(!early && !machine.state.isPanicking && machine.events.isEmpty, "stop-honored-without-panic")

    let outcome = machine.panic(first, cpu: machine.owner)
    let events = machine.events
    evaluation.edge("sequence:role:\(roleName(outcome.role)):site:\(machine.failed ? machine.failSite : 0)")
    if let other = machine.secondOutcome { evaluation.edge("sequence:second:\(roleName(other.role))") }
    evaluation.edge("sequence:others:\(min(machine.onlineOthers, 2)):stopped:\(min(outcome.stoppedCPUs, 2)):lost:\(min(outcome.unresponsiveCPUs, 2))")
    evaluation.edge("sequence:clock:\(machine.clockStep.signum()):record:\(machine.recordOutcome)")

    evaluation.require(machine.unmaskedRuns == 0, "panic-ran-unmasked")
    evaluation.require(machine.state.isPanicking && machine.state.owningCPU == machine.owner, "panic-not-owned")
    let records = events.indices.filter { if case .writeRecord = events[$0] { true } else { false } }
    let resets = events.indices.filter { if case .reset = events[$0] { true } else { false } }
    let requests = events.indices.filter { if case .requestStop = events[$0] { true } else { false } }
    evaluation.require(records.count == 1, "record-not-written-once")
    evaluation.require(!resets.isEmpty, "machine-not-reset")
    if let record = records.first {
      evaluation.require(events[record] == .writeRecord(machine.owner, first), "record-names-later-cause")
      evaluation.require(resets.allSatisfy { $0 > record }, "reset-before-record")
      if machine.onlineOthers > 0 {
        evaluation.require(requests.contains { $0 < record }, "record-before-others-stopped")
      }
    }
    // Only the CPU that owns the panic drives the machine down.
    for event in events {
      switch event {
      case .requestStop(let cpu), .writeRecord(let cpu, _), .dump(let cpu), .reset(let cpu),
        .extendWatchdog(let cpu), .publish(let cpu, _):
        evaluation.require(cpu == machine.owner, "sequence-run-by-parked-cpu")
      case .forceStop(let cpu, let target):
        evaluation.require(cpu == machine.owner, "sequence-run-by-parked-cpu")
        evaluation.require(
          target != machine.owner && target < machine.cpuCount && machine.isOnline(target),
          "forced-stop-of-wrong-cpu")
      default: break
      }
      if case .dump = event, machine.image == .release { evaluation.fail("dump-on-release-image") }
    }
    evaluation.require(
      events.filter { if case .extendWatchdog = $0 { true } else { false } }.count <= 1,
      "watchdog-serviced-twice")
    evaluation.require(machine.relaxes <= 6 * machine.budget.pollLimit, "panic-wait-unbounded")

    // What the record said about each CPU is what stays said.
    let final = machine.statuses()
    if !machine.statusAtRecord.isEmpty {
      for cpu in 0..<Int(machine.cpuCount) where cpu != Int(machine.owner) {
        evaluation.require(final[cpu] == machine.statusAtRecord[cpu], "late-cpu-changed-record")
      }
      if case .captured = machine.statusAtRecord[Int(machine.owner)] {
        evaluation.edge("sequence:record-holds-panicking-cpu")
      } else {
        evaluation.edge("sequence:record-lacks-panicking-cpu:\(machine.failSite)")
      }
      var captured: UInt32 = 0
      var lost: UInt32 = 0
      for cpu in 0..<machine.cpuCount where cpu != machine.owner {
        switch machine.statusAtRecord[Int(cpu)] {
        case .captured: captured += 1
        case .unresponsive:
          lost += 1
          evaluation.require(machine.isOnline(cpu), "cpu-accounting-differs")
        case .offline: evaluation.require(!machine.isOnline(cpu), "cpu-accounting-differs")
        }
      }
      let recorder = outcome.record != nil ? outcome : machine.secondOutcome
      if let recorder, recorder.record != nil {
        evaluation.require(
          recorder.stoppedCPUs == captured && recorder.unresponsiveCPUs == lost
            && recorder.record == machine.recordOutcome, "cpu-accounting-differs")
      }
    }
    if let other = machine.secondOutcome {
      if machine.secondCPU == machine.owner {
        if case .nested = other.role {} else { evaluation.fail("second-panic-role-differs") }
        evaluation.require(other.cause == first, "record-names-later-cause")
      } else {
        evaluation.require(other.role == .parked(owner: machine.owner), "second-panic-role-differs")
      }
    } else {
      evaluation.require(outcome.role == .owner && outcome.resetRequested, "machine-not-reset")
    }
    return evaluation
  }

  private static func roleName(_ role: PanicRole) -> String {
    switch role {
    case .owner: return "owner"
    case .nested(let stage): return "nested-\(stage.rawValue)"
    case .parked: return "parked"
    }
  }
}

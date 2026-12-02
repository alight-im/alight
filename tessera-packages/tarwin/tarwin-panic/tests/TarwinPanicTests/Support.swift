import KCore
import XCTest

@testable import TarwinPanic

/// A simulated machine for the panic sequence: per-CPU behaviour, a clock
/// that advances on every read, and a journal of what the platform was asked.
final class Machine {
  let state: UnsafeMutablePointer<PanicState>
  let areaPointer: UnsafeMutablePointer<PanicCaptureArea>
  private let storage: UnsafeMutableRawBufferPointer
  let cpuCount: UInt32

  var offline = Set<UInt32>()
  /// CPUs that ignore the maskable stop interrupt.
  var masked = Set<UInt32>()
  /// CPUs that ignore the NMI as well.
  var dead = Set<UInt32>()
  var clock: UInt64 = 1_000
  var tick: UInt64 = 1_000_000
  var clockRunning = true
  var journal: [String] = []
  var recordOutcome = PanicRecordOutcome.ramAndFirmware
  var recordedStatuses: [PanicCaptureStatus] = []
  var recordedCause: PanicCause?
  var published: [PanicCause] = []
  var forced: [UInt32] = []
  var relaxes = 0
  /// Raised from inside the named platform call, on the calling CPU.
  var nestedIn: String?
  /// Fail in the same call once more when the nested pass repeats it.
  var nestTwice = false
  var nestedOutcome: PanicOutcome?
  var image = KernelImageKind.release
  var budget = PanicStopBudget.standard

  init(cpus: UInt32, registers: UInt32 = 32, frames: UInt32 = 8) {
    cpuCount = cpus
    let bytes = PanicCaptureArea.bytesRequired(
      cpuCount: cpus, registerCapacity: registers, frameCapacity: frames)!
    storage = .allocate(byteCount: bytes, alignment: 8)
    state = .allocate(capacity: 1)
    state.initialize(to: PanicState())
    areaPointer = .allocate(capacity: 1)
    areaPointer.initialize(
      to: PanicCaptureArea(
        storage: storage, cpuCount: cpus, registerCapacity: registers, frameCapacity: frames)!)
  }

  deinit {
    areaPointer.deinitialize(count: 1)
    areaPointer.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
    storage.deallocate()
  }

  func panic(_ cause: PanicCause, on cpu: UInt32) -> PanicOutcome {
    var platform = Platform(machine: self, cpu: cpu)
    return state.pointee.run(
      cause, cpu: cpu, image: image, area: areaPointer.pointee, budget: budget,
      platform: &platform)
  }

  func stop(_ cpu: UInt32, _ source: PanicStopSource) -> Bool {
    var platform = Platform(machine: self, cpu: cpu)
    return state.pointee.handleStop(
      cpu: cpu, source: source, area: areaPointer.pointee, platform: &platform)
  }

  fileprivate func nest(_ call: String, cpu: UInt32) {
    guard nestedIn == call else { return }
    if nestTwice { nestTwice = false } else { nestedIn = nil }
    nestedOutcome = panic(.assertion(cpu: cpu, pc: 0xbad, site: 99), on: cpu)
  }
}

struct Platform: PanicPlatform {
  let machine: Machine
  let cpu: UInt32

  mutating func maskInterrupts() { machine.journal.append("mask \(cpu)") }
  mutating func monotonicNow() -> UInt64 {
    if machine.clockRunning { machine.clock += machine.tick }
    return machine.clock
  }
  mutating func relax() { machine.relaxes += 1 }
  func isOnline(_ cpu: UInt32) -> Bool { !machine.offline.contains(cpu) }
  mutating func capture(cpu: UInt32, into area: borrowing PanicCaptureArea) {
    machine.journal.append("capture \(cpu)")
    for offset in 0..<8 as Range<UInt32> {
      _ = area.putRegisterByte(cpu: cpu, offset: offset, UInt8(truncatingIfNeeded: cpu &+ offset))
    }
    _ = area.appendFrame(cpu: cpu, 0x1000 + UInt64(cpu))
    _ = area.appendFrame(cpu: cpu, 0x2000 + UInt64(cpu))
    machine.nest("capture", cpu: cpu)
  }
  mutating func extendWatchdog() { machine.journal.append("watchdog") }
  mutating func publish(_ cause: PanicCause, time: UInt64) {
    machine.journal.append("publish")
    machine.published.append(cause)
  }
  mutating func requestStop(excluding cpu: UInt32) {
    machine.journal.append("stop-all")
    machine.nest("stop-all", cpu: cpu)
    for other in 0..<machine.cpuCount
    where other != cpu && !machine.offline.contains(other) && !machine.masked.contains(other)
      && !machine.dead.contains(other)
    {
      _ = machine.stop(other, .interrupt)
    }
  }
  mutating func forceStop(_ cpu: UInt32) {
    machine.forced.append(cpu)
    if !machine.dead.contains(cpu) { _ = machine.stop(cpu, .nonMaskable) }
  }
  mutating func writeRecord(_ cause: PanicCause, from area: borrowing PanicCaptureArea)
    -> PanicRecordOutcome
  {
    machine.journal.append("record")
    machine.recordedCause = cause
    machine.recordedStatuses = (0..<machine.cpuCount).map { area.status(cpu: $0) }
    machine.nest("record", cpu: cpu)
    return machine.recordOutcome
  }
  mutating func writeKernelDump() -> Bool {
    machine.journal.append("dump")
    machine.nest("dump", cpu: cpu)
    return true
  }
  mutating func reset() {
    machine.journal.append("reset")
    machine.nest("reset", cpu: cpu)
  }
}

extension Array where Element == String {
  /// The journal without per-CPU entries, for asserting the sequence.
  var steps: [String] { filter { !$0.hasPrefix("mask") && !$0.hasPrefix("capture") } }
}

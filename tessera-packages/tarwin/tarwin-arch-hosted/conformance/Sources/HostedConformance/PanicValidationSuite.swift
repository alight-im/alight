import TarwinArchHostedMachine
import TarwinArchHostedPanic
import TarwinPanic

// Supplemental hosted panic evidence. Section 30's orchestration belongs to
// tarwin-panic, while interrupt masking, watchdog countdown, stop delivery
// and warm reset belong to the machine. This case binds the production
// halves rather than scripting their order in the case itself.

private final class HostedPanicConformanceHooks: HostedPanicPlatformHooks {
  var events: [String] = []
  var recordOutcome = PanicRecordOutcome.ramOnly
  var dumpResult = true

  func capturePanic(cpu: UInt32, into area: borrowing PanicCaptureArea) {
    events.append("capture")
    _ = area.putRegisterByte(cpu: cpu, offset: 0, UInt8(truncatingIfNeeded: cpu + 1))
    _ = area.appendFrame(cpu: cpu, 0xffff_8000_0000_1000 &+ UInt64(cpu))
  }

  func publishPanic(_ cause: PanicCause, time: UInt64) {
    events.append("publish")
  }

  func writePanicRecord(
    _ cause: PanicCause, from area: borrowing PanicCaptureArea
  ) -> PanicRecordOutcome {
    events.append("record")
    return recordOutcome
  }

  func writePanicKernelDump() -> Bool {
    events.append("dump")
    return dumpResult
  }
}

private struct HostedPanicObservation {
  var watchdogService = false
  var panicSequence = false
  var captureAndReset = false
}

private func hostedWatchdogSequence(_ machine: HostedMachine) -> Bool {
  guard var servicer = WatchdogServicer(
    hardware: HostedWatchdog(machine: machine), policy: .standard)
  else { return false }
  guard servicer.arm(now: 0, dispatches: 0), machine.watchdogArmed else { return false }
  let serviced = servicer.service(now: 5_000_000_000, dispatches: 1, panicActive: false) == .serviced
  let noProgress = servicer.service(now: 10_000_000_000, dispatches: 1, panicActive: false)
    == .noSchedulingProgress
  let suspended = servicer.suspend() && !machine.watchdogArmed
  machine.advanceCounter(by: 60_000_000_000)
  let didNotExpire = machine.watchdogResetCount == 0
  let resumed = servicer.resume(now: 20_000_000_000, dispatches: 2) && machine.watchdogArmed
  return serviced && noProgress && suspended && didNotExpire && resumed
}

private func hostedPanicSequence(_ machine: HostedMachine) -> (sequence: Bool, capture: Bool)? {
  guard let bytes = PanicCaptureArea.bytesRequired(
    cpuCount: 1, registerCapacity: 16, frameCapacity: 4)
  else { return nil }
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
  defer { storage.deallocate() }
  guard let area = PanicCaptureArea(
    storage: storage, cpuCount: 1, registerCapacity: 16, frameCapacity: 4)
  else { return nil }
  let state = PanicState()
  let hooks = HostedPanicConformanceHooks()
  var outcomeRoleOwner = false
  var outcomeRecord = false
  var outcomeDump = false
  var ran = false
  machine.run(cpu: 0) {
    var platform = HostedPanicPlatform(machine: machine, hooks: hooks)
    let outcome = state.run(
      .assertion(cpu: 0, pc: 0x2000, site: 9), cpu: 0, image: .debug,
      area: area, platform: &platform)
    outcomeRoleOwner = outcome.role == .owner
    outcomeRecord = outcome.record == .ramOnly
    outcomeDump = outcome.dumpWritten && outcome.resetRequested
    ran = true
  }
  let capture = area.status(cpu: 0) == .captured(.panicking)
    && area.registerByte(cpu: 0, offset: 0) == 1
    && area.frameCount(cpu: 0) == 1
  return (
    ran && outcomeRoleOwner && outcomeRecord && outcomeDump
      && hooks.events == ["capture", "publish", "record", "dump"],
    capture && machine.isReset
  )
}

private func hostedPanicValidationSequence(
  _ machine: HostedMachine
) -> HostedPanicObservation? {
  let watchdog = hostedWatchdogSequence(machine)
  guard let panic = hostedPanicSequence(machine) else { return nil }
  return HostedPanicObservation(
    watchdogService: watchdog, panicSequence: panic.sequence,
    captureAndReset: panic.capture)
}

func makeHostedPanicPlatformCase() -> HostedCase {
  HostedCase(
    key: "hosted.trace.panic-platform", suite: HostedSuiteName.trace,
    title: "production watchdog and panic orchestration over hosted reset hardware",
    reservedBytes: 4096
  ) { context in
    guard let observed = hostedPanicValidationSequence(context.machine) else {
      return .notVerified("the hosted panic composition could not be constructed")
    }
    let verdict = { $0 ? "completed-passed" : "completed-failed" }
    let rows = [
      "panic-platform\tproduction-watchdog-service\t" + verdict(observed.watchdogService),
      "panic-platform\tproduction-panic-order\t" + verdict(observed.panicSequence),
      "panic-platform\tcapture-and-warm-reset\t" + verdict(observed.captureAndReset),
    ]
    let holds = observed.watchdogService && observed.panicSequence && observed.captureAndReset
    let row = "trace-behavior\tpanic-platform-production-chain\t" + verdict(holds)
    return holds
      ? .passed(
        "production panic orchestration drove the hosted watchdog capture record and reset edges",
        rows: rows + [row])
      : .failed(
        "the hosted panic boundary violated watchdog, capture or reset behavior",
        rows: rows + [row])
  }
}

import TarwinArchHostedMachine
import TarwinArchHostedTime
import TarwinTime

// Supplemental hosted time evidence. Section 17.1's clock-page and timer
// rows are already native-algorithm conformance; this case proves that the
// boot counter calibration itself is wired to the hosted machine's real
// ACPI table bytes, event-timer registers and counter report. The row keeps
// the `hosted.` prefix because the evidence is hosted development evidence,
// never target acceptance.

private func timeValidationVerdict(_ holds: Bool) -> String {
  holds ? "completed-passed" : "completed-failed"
}

private struct HostedTimeCalibrationObservation {
  var corroboratedChain = false
  var unreachableRegisterFallback = false
}

/// Build the machine's firmware time topology, run tarwin-time's production
/// boot calibration through the hosted ACPI tables and event-timer register
/// mapping, then remove that mapping and prove that the exact firmware
/// report is the only evidence the second calibration can use. Time passes
/// only through the event timer's documented register-read cost on the
/// case's manual machine counter.
private func hostedTimeCalibrationSequence(
  _ context: HostedCaseContext
) -> HostedTimeCalibrationObservation? {
  let machine = context.machine
  let tablesAt: UInt64 = 0x8100_0000
  let blockAt: UInt64 = 0xFED0_0000
  guard machine.installTimeHardware(
    HostedTimeHardware(advertisedCounterFrequency: 1_000_000_000)),
    let memory = HostedFirmwareRange(base: 0x8000_0000, byteCount: 0x1000_0000),
    let reserved = HostedFirmwareRange(base: tablesAt, byteCount: 0x1_0000),
    let hardware = HostedEventTimerHardware(
      periodFemtoseconds: 100_000_000, wide: true, errorPartsPerBillion: 0,
      readTicks: 500, runningAtBoot: false)
  else { return nil }

  let timer = HostedEventTimer(machine: machine, hardware: hardware)
  guard let placed = HostedACPIEventTimer(timer: timer, base: blockAt) else { return nil }
  let board = HostedFirmwareDescription(memory: [memory], reserved: [reserved])
  guard let tables = machine.acpiTables(board, at: tablesAt, eventTimer: placed),
    var bus = HostedPlatformTimerBus(machine: machine, eventTimer: placed)
  else { return nil }

  let policy = CalibrationPolicy(minimumNS: 2_000_000)
  guard let first = context.onCPU(0, {
    machine.calibrateBootCounter(tables: tables, bus: &bus, policy: policy)
  }) else { return nil }

  var observed = HostedTimeCalibrationObservation()
  if case .success(let calibration) = first {
    observed.corroboratedChain = calibration.reference == .eventTimer
      && calibration.counter.frequency == 1_000_000_000
      && calibration.counter.evidence == .corroborated
      && timer.isRunning
  }

  // Once the register block cannot be reached, production calibration must
  // not invent a reference: an exact firmware report is reported evidence,
  // not corroboration, and the calibration remains usable for what it is.
  guard bus.unmap(),
    let second = context.onCPU(0, {
      machine.calibrateBootCounter(tables: tables, bus: &bus, policy: policy)
    })
  else { return observed }
  if case .success(let calibration) = second {
    observed.unreachableRegisterFallback = calibration.reference == nil
      && calibration.counter.frequency == 1_000_000_000
      && calibration.counter.evidence == .reported
  }
  return observed
}

func makeHostedTimeCalibrationCase() -> HostedCase {
  HostedCase(
    key: "hosted.time.reference-calibration", suite: "time",
    title: "production boot counter calibration through hosted ACPI and timer registers",
    cpuCount: 1
  ) { context in
    guard let observed = hostedTimeCalibrationSequence(context) else {
      return .notVerified("the hosted firmware time topology could not be constructed")
    }
    let rows = [
      "time-reference\tacpi-event-timer-production-calibration\t"
        + timeValidationVerdict(observed.corroboratedChain),
      "time-reference\tunreachable-register-exact-report-fallback\t"
        + timeValidationVerdict(observed.unreachableRegisterFallback),
    ]
    let holds = observed.corroboratedChain && observed.unreachableRegisterFallback
      && context.machine.frameFaultCount == 0
    let row = "time-behavior\treference-calibration-production-chain\t"
      + timeValidationVerdict(holds)
    return holds
      ? .passed(
        "production boot calibration used the hosted ACPI timer and degraded exactly",
        rows: rows + [row])
      : .failed(
        "the hosted reference-timer calibration chain did not hold", rows: rows + [row])
  }
}

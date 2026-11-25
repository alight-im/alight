import TarwinArchHostedMachine
import TarwinTime

// Section 17.1 on a hosted machine whose firmware is ACPI: tarwin-time finds
// the second reference in the tables the hosted firmware wrote and reads it
// through the registers of the hosted event timer.

/// The tables as the physical memory firmware left them in.
extension HostedACPITables: @retroactive FirmwareTableMemory {}

/// The counter, the event timer's registers by physical address and no I/O
/// ports, as a boot CPU reaches them.
extension HostedPlatformTimerBus: @retroactive PlatformTimerBus {}

extension HostedMachine {
  /// What firmware reports for the counter: its own frequency, or nothing
  /// on a machine installed with none.
  public var counterFrequencyReport: CounterFrequencyReport {
    advertisedCounterFrequency.map { .exact($0) } ?? .none
  }

  /// The boot calibration of section 17.1 over firmware's tables: the
  /// reference timers are the ones `tables` names, read through `bus`.
  /// Called on the boot CPU. With no tables the machine has no ACPI and so
  /// no reference here, and only an exact report stands.
  ///
  /// On a manual counter time passes only as the hardware says a read
  /// takes it (`HostedEventTimerHardware.readTicks`); the policy's
  /// `maximumReads` bounds a calibration over a block whose reads take none.
  public func calibrateBootCounter(
    tables: HostedACPITables?, bus: inout HostedPlatformTimerBus,
    policy: CalibrationPolicy = CalibrationPolicy()
  ) -> Result<PlatformCalibration, CalibrationFailure> {
    guard var memory = tables else {
      return calibrateCounter(
        report: counterFrequencyReport, timers: AcpiReferenceTimers(), policy: policy, bus: &bus)
    }
    return calibrateCounter(
      report: counterFrequencyReport, acpiRootPointer: memory.rootPointer, memory: &memory,
      policy: policy, bus: &bus)
  }
}

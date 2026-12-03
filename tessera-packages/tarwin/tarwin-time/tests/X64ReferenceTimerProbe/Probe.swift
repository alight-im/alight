// Section 17.1's boot calibration on a real machine model: the reference
// timers are found in the ACPI tables QEMU's firmware built, and the
// time-stamp counter is calibrated against the event timer's registers and
// the power-management timer's port, with nothing about either hard-wired.
import TarwinTime

@_extern(c, "probe_ticks")
private func ticks() -> UInt64
@_extern(c, "probe_cpuid")
private func cpuid(_ leaf: UInt32, _ subleaf: UInt32, _ register: UInt32) -> UInt32
@_extern(c, "probe_in32")
private func in32(_ port: UInt32) -> UInt32
@_extern(c, "probe_out8")
private func out8(_ port: UInt32, _ value: UInt32)
@_extern(c, "probe_read8")
private func read8(_ address: UInt64) -> UInt32
@_extern(c, "probe_read32")
private func read32(_ address: UInt64) -> UInt32
@_extern(c, "probe_write32")
private func write32(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_relax")
private func spinHint()

/// The identity-mapped first 4 GiB.
private let mapped: UInt64 = 1 << 32

private struct Physical: FirmwareTableMemory {
  mutating func byte(at physical: UInt64) -> UInt8? {
    physical < mapped ? UInt8(truncatingIfNeeded: read8(physical)) : nil
  }
}

private struct Machine: PlatformTimerBus {
  mutating func readCounter() -> UInt64? { ticks() }
  mutating func port32(_ port: UInt64) -> UInt32? {
    port <= 0xffff ? in32(UInt32(port)) : nil
  }
  mutating func register32(_ physical: UInt64) -> UInt32? {
    physical <= mapped - 4 ? read32(physical) : nil
  }
  mutating func setRegister32(_ physical: UInt64, _ value: UInt32) -> Bool {
    guard physical <= mapped - 4 else { return false }
    write32(physical, value)
    return true
  }
  mutating func relax() { spinHint() }
}

private func say(_ text: StaticString) {
  var index = 0
  while index < text.utf8CodeUnitCount {
    out8(0x3f8, UInt32(unsafe text.utf8Start[index]))
    index += 1
  }
}

private func say(_ value: UInt64) {
  var divisor: UInt64 = 10_000_000_000_000_000_000
  var started = false
  while divisor != 0 {
    let digit = value / divisor % 10
    if digit != 0 || started || divisor == 1 {
      started = true
      out8(0x3f8, 48 + UInt32(digit))
    }
    divisor /= 10
  }
}

/// The root pointer the start information block of the PVH entry carries,
/// else the one firmware left in the BIOS area, which is where a machine
/// without UEFI states it.
private func rootPointer(_ startInfo: UInt64) -> UInt64 {
  if startInfo != 0, startInfo < mapped - 40, read32(startInfo) == 0x336e_c578 {
    let stated = UInt64(read32(startInfo + 32)) | UInt64(read32(startInfo + 36)) << 32
    if stated != 0 { return stated }
  }
  var address: UInt64 = 0xe_0000
  while address < 0x10_0000 {
    if read32(address) == 0x2044_5352, read32(address + 4) == 0x2052_5450 { return address }
    address += 16
  }
  return 0
}

private func measured(
  _ timers: AcpiReferenceTimers, _ machine: inout Machine
) -> (hz: UInt64, uncertainty: UInt64, reference: PlatformReferenceTimer)? {
  guard
    case .success(let found) = calibrateCounter(report: .none, timers: timers, bus: &machine),
    case .measured(let uncertainty) = found.counter.evidence, let reference = found.reference
  else { return nil }
  return (found.counter.frequency, uncertainty, reference)
}

private func distance(_ a: UInt64, _ b: UInt64) -> UInt64 { a > b ? a - b : b - a }

/// The exit value: 0x10 for a pass, else 0x40 + the step that failed.
@_cdecl("reference_probe")
public func probe(_ startInfo: UInt64) -> UInt32 {
  var memory = Physical()
  var machine = Machine()
  let root = rootPointer(startInfo)
  guard root != 0 else { return 0x41 }
  guard case .success(let timers) = findAcpiReferenceTimers(rootPointer: root, memory: &memory)
  else { return 0x42 }
  guard let power = timers.powerTimer else { return 0x43 }
  #if NO_EVENT_TIMER
    guard timers.eventTimer == nil else { return 0x44 }
    say("X64-ACPI-POWER-TIMER-ONLY\n")
  #else
    guard timers.eventTimer != nil else { return 0x44 }
    say("X64-ACPI-EVENT-AND-POWER-TIMER\n")
  #endif

  // A counter nothing states is measured against the reference the machine
  // prefers, and against the power-management timer alone; the two
  // measurements are of one counter.
  guard let first = measured(timers, &machine) else { return 0x45 }
  #if NO_EVENT_TIMER
    guard first.reference == .powerTimer else { return 0x46 }
  #else
    guard first.reference == .eventTimer else { return 0x46 }
  #endif
  guard let second = measured(AcpiReferenceTimers(powerTimer: power), &machine),
    second.reference == .powerTimer
  else { return 0x47 }
  guard distance(first.hz, second.hz) <= first.uncertainty + second.uncertainty
  else { return 0x48 }
  say("X64-COUNTER-MEASURED ")
  say(first.hz)
  say(" ")
  say(first.uncertainty)
  say("\nX64-TWO-MEASUREMENTS-AGREE\n")

  // What the processor itself states is corroborated; where it states
  // nothing exact, the measurement stands in as the statement under test.
  let highest = cpuid(0, 0, 0)
  let hypervisor = cpuid(1, 0, 2) & (1 << 31) != 0 && cpuid(0x4000_0000, 0, 0) >= 0x4000_0010
  let report = x64CounterFrequencyReport(
    ratio: highest >= 0x15
      ? (cpuid(0x15, 0, 0), cpuid(0x15, 0, 1), cpuid(0x15, 0, 2)) : (0, 0, 0),
    hypervisorKHz: hypervisor ? cpuid(0x4000_0010, 0, 0) : 0,
    baseMHz: highest >= 0x16 ? cpuid(0x16, 0, 0) : 0)
  var stated = first.hz
  if case .exact(let hz) = report {
    stated = hz
    say("X64-PROCESSOR-STATES ")
    say(hz)
    say("\n")
  }
  guard
    case .success(let agreed) = calibrateCounter(
      report: .exact(stated), acpiRootPointer: root, memory: &memory, bus: &machine),
    agreed.counter.evidence == .corroborated, agreed.counter.frequency == stated
  else { return 0x49 }
  say("X64-STATED-FREQUENCY-CORROBORATED\n")

  // One percent off is refused against either timer.
  let wrong = stated + stated / 100
  guard
    calibrateCounter(report: .exact(wrong), timers: timers, bus: &machine)
      == .failure(.notCorroborated),
    calibrateCounter(
      report: .exact(wrong), timers: AcpiReferenceTimers(powerTimer: power), bus: &machine)
      == .failure(.notCorroborated)
  else { return 0x4a }
  say("X64-WRONG-FREQUENCY-REFUSED\n")
  return 0x10
}

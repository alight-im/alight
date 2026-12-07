// The second reference of section 17.1 on a machine whose firmware is ACPI:
// where the tables say the power-management timer and the high precision
// event timer are, how each is read, and the boot calibration over them.
// Nothing here touches hardware itself: a port gives the bytes of firmware's
// tables and the reads of ports and registers.

/// Physical memory that holds firmware's tables, as the boot CPU reads it.
public protocol FirmwareTableMemory: ~Copyable {
  /// The byte at a physical address; nil where nothing can be read.
  @_semantics("tarwin.context.any")
  mutating func byte(at physical: UInt64) -> UInt8?
}

/// The reference timers firmware's tables name.
public struct AcpiReferenceTimers: Equatable, Sendable {
  /// Where a timer's count is read.
  public enum Register: Equatable, Sendable {
    /// A 32-bit read of an I/O port.
    case port(UInt64)
    /// A 32-bit read of a register at a physical address.
    case memory(UInt64)
  }

  public struct PowerTimer: Equatable, Sendable {
    public let register: Register
    public let description: ReferenceTimerDescription

    @_semantics("tarwin.context.any")
    public init(register: Register, description: ReferenceTimerDescription) {
      self.register = register
      self.description = description
    }
  }

  /// The power-management timer of the fixed description table.
  public var powerTimer: PowerTimer?
  /// Physical address of the event timer block's registers.
  public var eventTimer: UInt64?

  @_semantics("tarwin.context.any")
  public init(powerTimer: PowerTimer? = nil, eventTimer: UInt64? = nil) {
    self.powerTimer = powerTimer
    self.eventTimer = eventTimer
  }
}

/// Why firmware's tables name no timer at all.
public enum AcpiTableFailure: Error, Equatable, Sendable {
  /// A byte of the root pointer or the root table could not be read.
  case unreadable
  /// The root pointer or the root table is not what its signature, length
  /// and checksum say it is.
  case malformed
}

/// The most tables a root table may list here. A machine has some tens.
let acpiRootEntryLimit: UInt64 = 1024
/// The most bytes of a table that names a timer. The fixed description
/// table of ACPI 6.5 is 276 bytes and the event timer's is 56.
let acpiTimerTableLimit: UInt64 = 4096

@_semantics("tarwin.context.any")
func firmwareWord<Memory: FirmwareTableMemory & ~Copyable>(
  _ memory: inout Memory, _ physical: UInt64, bytes: UInt64
) -> UInt64? {
  guard physical <= .max - bytes else { return nil }
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < bytes {
    guard let byte = memory.byte(at: physical + index) else { return nil }
    value |= UInt64(byte) << (index * 8)
    index += 1
  }
  return value
}

/// Whether the `length` bytes at `physical` sum to zero; nil when one of
/// them cannot be read.
@_semantics("tarwin.context.any")
func firmwareSumIsZero<Memory: FirmwareTableMemory & ~Copyable>(
  _ memory: inout Memory, _ physical: UInt64, length: UInt64
) -> Bool? {
  guard physical <= .max - length else { return nil }
  var sum: UInt8 = 0
  var index: UInt64 = 0
  while index < length {
    guard let byte = memory.byte(at: physical + index) else { return nil }
    sum &+= byte
    index += 1
  }
  return sum == 0
}

/// The four bytes of a table signature as one little-endian word.
@_semantics("tarwin.context.any")
func acpiSignature(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> UInt64 {
  UInt64(a) | UInt64(b) << 8 | UInt64(c) << 16 | UInt64(d) << 24
}

/// Length of the table at `physical` when it carries `signature`, is at
/// least `minimum` and at most the timer table limit long and sums to zero.
@_semantics("tarwin.context.any")
func acpiTimerTable<Memory: FirmwareTableMemory & ~Copyable>(
  _ memory: inout Memory, _ physical: UInt64, minimum: UInt64
) -> UInt64? {
  guard let length = firmwareWord(&memory, physical + 4, bytes: 4), length >= minimum,
    length <= acpiTimerTableLimit,
    firmwareSumIsZero(&memory, physical, length: length) == true
  else { return nil }
  return length
}

/// The power-management timer a fixed description table at `physical`
/// names: the extended block where it is stated, else the port block; none
/// on hardware-reduced platforms, for a block that is not four bytes, or
/// for an address space other than memory and ports.
@_semantics("tarwin.context.any")
func acpiPowerTimer<Memory: FirmwareTableMemory & ~Copyable>(
  _ memory: inout Memory, _ physical: UInt64
) -> AcpiReferenceTimers.PowerTimer? {
  // The flags end at byte 116.
  guard let length = acpiTimerTable(&memory, physical, minimum: 116),
    let flags = firmwareWord(&memory, physical + 112, bytes: 4),
    flags & (1 << 20) == 0,
    let blockBytes = firmwareWord(&memory, physical + 91, bytes: 1), blockBytes == 4
  else { return nil }
  let description = ReferenceTimerDescription.acpiPowerTimer(fixedFlags: UInt32(flags))
  if length >= 220, let address = firmwareWord(&memory, physical + 212, bytes: 8), address != 0 {
    guard let space = firmwareWord(&memory, physical + 208, bytes: 1) else { return nil }
    switch space {
    case 0:
      guard address <= .max - 4 else { return nil }
      return .init(register: .memory(address), description: description)
    case 1:
      guard address <= 0xffff - 3 else { return nil }
      return .init(register: .port(address), description: description)
    default: return nil
    }
  }
  guard let port = firmwareWord(&memory, physical + 76, bytes: 4), port != 0, port <= 0xffff - 3
  else { return nil }
  return .init(register: .port(port), description: description)
}

/// The register block an event timer table at `physical` names, when it is
/// in memory.
@_semantics("tarwin.context.any")
func acpiEventTimer<Memory: FirmwareTableMemory & ~Copyable>(
  _ memory: inout Memory, _ physical: UInt64
) -> UInt64? {
  guard acpiTimerTable(&memory, physical, minimum: 56) != nil,
    let space = firmwareWord(&memory, physical + 40, bytes: 1), space == 0,
    let address = firmwareWord(&memory, physical + 44, bytes: 8), address != 0,
    address <= .max - EventTimerBlock.registerBytes
  else { return nil }
  return address
}

/// Finds the reference timers of an ACPI machine from its root pointer.
///
/// The root pointer and the root table must be whole: a machine whose root
/// cannot be trusted names nothing. Of the tables the root lists only the
/// signature is read, and only the first fixed description table and the
/// first event timer table are read further; one of those that is cut
/// short, fails its checksum or describes no timer leaves that timer
/// absent. The work is bounded by the root's entry limit and the two
/// tables' size limit, whatever else firmware describes.
@_semantics("tarwin.context.any")
public func findAcpiReferenceTimers<Memory: FirmwareTableMemory & ~Copyable>(
  rootPointer: UInt64, memory: inout Memory
) -> Result<AcpiReferenceTimers, AcpiTableFailure> {
  guard rootPointer != 0, rootPointer <= .max - 4096 else { return .failure(.malformed) }
  // "RSD PTR ", checked over its first twenty bytes.
  guard let signature = firmwareWord(&memory, rootPointer, bytes: 8),
    let sound = firmwareSumIsZero(&memory, rootPointer, length: 20),
    let revision = firmwareWord(&memory, rootPointer + 15, bytes: 1)
  else { return .failure(.unreadable) }
  guard signature == 0x2052_5450_2044_5352, sound else { return .failure(.malformed) }

  var root: UInt64 = 0
  var entryBytes: UInt64 = 4
  if revision >= 2 {
    guard let length = firmwareWord(&memory, rootPointer + 20, bytes: 4),
      let extended = firmwareWord(&memory, rootPointer + 24, bytes: 8)
    else { return .failure(.unreadable) }
    guard length >= 36, length <= 4096 else { return .failure(.malformed) }
    guard let whole = firmwareSumIsZero(&memory, rootPointer, length: length) else {
      return .failure(.unreadable)
    }
    guard whole else { return .failure(.malformed) }
    if extended != 0 {
      root = extended
      entryBytes = 8
    }
  }
  if root == 0 {
    guard let narrow = firmwareWord(&memory, rootPointer + 16, bytes: 4) else {
      return .failure(.unreadable)
    }
    root = narrow
  }
  guard root != 0, root <= .max - (36 + 8 * acpiRootEntryLimit) else {
    return .failure(.malformed)
  }

  guard let rootSignature = firmwareWord(&memory, root, bytes: 4),
    let rootLength = firmwareWord(&memory, root + 4, bytes: 4)
  else { return .failure(.unreadable) }
  let expected =
    entryBytes == 8 ? acpiSignature(0x58, 0x53, 0x44, 0x54) : acpiSignature(0x52, 0x53, 0x44, 0x54)
  guard rootSignature == expected, rootLength >= 36,
    (rootLength - 36) % entryBytes == 0, (rootLength - 36) / entryBytes <= acpiRootEntryLimit
  else { return .failure(.malformed) }
  guard let rootSound = firmwareSumIsZero(&memory, root, length: rootLength) else {
    return .failure(.unreadable)
  }
  guard rootSound else { return .failure(.malformed) }

  let fixed = acpiSignature(0x46, 0x41, 0x43, 0x50)  // FACP
  let event = acpiSignature(0x48, 0x50, 0x45, 0x54)  // HPET
  var timers = AcpiReferenceTimers()
  var sawFixed = false
  var sawEvent = false
  var offset: UInt64 = 36
  while offset < rootLength, !(sawFixed && sawEvent) {
    guard let table = firmwareWord(&memory, root + offset, bytes: entryBytes) else {
      return .failure(.unreadable)
    }
    offset += entryBytes
    // An entry of zero or one whose signature cannot be read names no
    // table this needs.
    guard table != 0, table <= .max - acpiTimerTableLimit,
      let name = firmwareWord(&memory, table, bytes: 4)
    else { continue }
    if name == fixed, !sawFixed {
      sawFixed = true
      timers.powerTimer = acpiPowerTimer(&memory, table)
    } else if name == event, !sawEvent {
      sawEvent = true
      timers.eventTimer = acpiEventTimer(&memory, table)
    }
  }
  return .success(timers)
}

/// The ports, registers and counter a boot calibration reads on such a
/// machine, on the boot CPU. A register is named by its physical address;
/// the conformer has it mapped.
public protocol PlatformTimerBus {
  /// The architectural counter; nil when it cannot be read here.
  @_semantics("tarwin.context.any")
  mutating func readCounter() -> UInt64?
  /// A 32-bit read of an I/O port; nil where the machine has no ports.
  @_semantics("tarwin.context.any")
  mutating func port32(_ port: UInt64) -> UInt32?
  /// A 32-bit read of a device register; nil when it is not reachable.
  @_semantics("tarwin.context.any")
  mutating func register32(_ physical: UInt64) -> UInt32?
  /// A 32-bit write of a device register; false when it is not reachable.
  @_semantics("tarwin.context.any")
  mutating func setRegister32(_ physical: UInt64, _ value: UInt32) -> Bool
  /// The processor's spin-wait hint, between two reads of a reference. No
  /// time need pass: before the calibration there is no clock to wait by,
  /// so a wait is counted on the reference itself.
  @_semantics("tarwin.context.any")
  mutating func relax()
}

/// A high precision event timer's main counter, read with 32-bit accesses,
/// which every implementation of the block accepts.
public struct EventTimerBlock: Equatable, Sendable {
  /// Bytes of the register block.
  @_semantics("tarwin.context.any")
  public static var registerBytes: UInt64 { 1024 }

  public let base: UInt64
  public let description: ReferenceTimerDescription

  /// Reads the block's capabilities and sets the main counter running when
  /// firmware left it halted (general configuration bit 0, which changes
  /// nothing else). Nil for a block that cannot be read, states no
  /// revision or no valid period, or whose counter will not run.
  @_semantics("tarwin.context.any")
  public static func start<Bus: PlatformTimerBus>(base: UInt64, bus: inout Bus) -> Self? {
    guard base <= .max - registerBytes, let low = bus.register32(base),
      let high = bus.register32(base + 4), low & 0xff != 0,
      let description = ReferenceTimerDescription.eventTimer(
        capabilities: UInt64(high) << 32 | UInt64(low)),
      let configuration = bus.register32(base + 0x10)
    else { return nil }
    if configuration & 1 == 0 {
      guard bus.setRegister32(base + 0x10, configuration | 1),
        let running = bus.register32(base + 0x10), running & 1 != 0
      else { return nil }
    }
    return Self(base: base, description: description)
  }

  /// The main counter. A 64-bit counter is read high, low, high until the
  /// high half is the same on both sides of the low one; nil when it is
  /// not after four tries, or a register cannot be read.
  @_semantics("tarwin.context.any")
  public func count<Bus: PlatformTimerBus>(bus: inout Bus) -> UInt64? {
    guard description.bits == 64 else {
      guard let low = bus.register32(base + 0xf0) else { return nil }
      return UInt64(low)
    }
    guard var high = bus.register32(base + 0xf4) else { return nil }
    var tries = 0
    while tries < 4 {
      tries += 1
      guard let low = bus.register32(base + 0xf0), let again = bus.register32(base + 0xf4)
      else { return nil }
      if again == high { return UInt64(high) << 32 | UInt64(low) }
      high = again
    }
    return nil
  }
}

/// The reference a calibration was made against.
public enum PlatformReferenceTimer: Equatable, Sendable {
  case eventTimer
  case powerTimer
}

/// A calibration and the reference behind it; nil for a machine with none.
public struct PlatformCalibration: Equatable, Sendable {
  public let counter: CalibratedCounter
  public let reference: PlatformReferenceTimer?

  @_semantics("tarwin.context.any")
  public init(counter: CalibratedCounter, reference: PlatformReferenceTimer?) {
    self.counter = counter
    self.reference = reference
  }
}

/// Polls of the reference one wait may make, and polls in a row that may
/// find it unchanged. The fastest reference read is some tens of
/// nanoseconds and the slowest reference counts every 279 ns, so the first
/// outlasts any wait a calibration asks for and the second is reached only
/// by a timer that stands still.
let platformWaitPollLimit: UInt64 = 1 << 24
let platformWaitStillLimit: UInt64 = 1 << 16

/// A bus and the one reference a calibration reads through it.
struct PlatformReferenceReader<Bus: PlatformTimerBus>: CalibrationHardware {
  var bus: Bus
  let eventTimer: EventTimerBlock?
  let powerTimer: AcpiReferenceTimers.Register
  let description: ReferenceTimerDescription?

  @_semantics("tarwin.context.any")
  mutating func readCounter() -> UInt64? { bus.readCounter() }

  @_semantics("tarwin.context.any")
  mutating func readReference() -> UInt64? {
    if let eventTimer { return eventTimer.count(bus: &bus) }
    switch powerTimer {
    case .port(let port):
      guard let count = bus.port32(port) else { return nil }
      return UInt64(count)
    case .memory(let physical):
      guard let count = bus.register32(physical) else { return nil }
      return UInt64(count)
    }
  }

  @_semantics("tarwin.context.any")
  mutating func wait(nanoseconds: UInt64) {
    // The counter's frequency is what is being found, so the time is
    // counted on the reference. A reference that cannot be read, stands
    // still, or is still short after every poll allowed ends the wait
    // early; the comparison that asked then shows nothing.
    guard let description, let first = readReference(),
      var follower = ReferenceCounter(
        frequency: description.frequency, bits: description.bits, first: first)
    else { return }
    var polls: UInt64 = 0
    var still: UInt64 = 0
    var elapsed: UInt64 = 0
    while elapsed < nanoseconds, polls < platformWaitPollLimit,
      still < platformWaitStillLimit
    {
      polls += 1
      bus.relax()
      guard let count = readReference(), let ns = follower.advance(to: count) else { return }
      still = ns == elapsed ? still + 1 : 0
      elapsed = ns
    }
  }
}

/// The boot calibration of section 17.1 against the reference timers
/// firmware names.
///
/// The event timer is the reference where its block starts, because it
/// resolves a tenth of a microsecond or better and is read without leaving
/// the processor's own bus; else the power-management timer; a machine with
/// neither is calibrated with no second reference. One reference is
/// compared: when it contradicts the report the calibration fails, and the
/// other is not asked for a second opinion.
@_semantics("tarwin.context.any")
public func calibrateCounter<Bus: PlatformTimerBus>(
  report: CounterFrequencyReport, timers: AcpiReferenceTimers,
  policy: CalibrationPolicy = CalibrationPolicy(), bus: inout Bus
) -> Result<PlatformCalibration, CalibrationFailure> {
  var block: EventTimerBlock? = nil
  if let base = timers.eventTimer { block = EventTimerBlock.start(base: base, bus: &bus) }
  let description: ReferenceTimerDescription?
  let used: PlatformReferenceTimer?
  if let block {
    description = block.description
    used = .eventTimer
  } else if let power = timers.powerTimer {
    description = power.description
    used = .powerTimer
  } else {
    description = nil
    used = nil
  }
  var reader = PlatformReferenceReader(
    bus: bus, eventTimer: block, powerTimer: timers.powerTimer?.register ?? .port(0),
    description: description)
  let result = calibrateCounter(
    report: report, reference: description, policy: policy, hardware: &reader)
  bus = reader.bus
  switch result {
  case .success(let counter):
    return .success(PlatformCalibration(counter: counter, reference: used))
  case .failure(let failure): return .failure(failure)
  }
}

/// The same from the root pointer the boot information block carries; zero
/// for a machine without ACPI, which has no reference here. A root that
/// cannot be read or trusted fails the calibration: nothing may guess that
/// such a machine has no second reference.
@_semantics("tarwin.context.any")
public func calibrateCounter<Memory: FirmwareTableMemory & ~Copyable, Bus: PlatformTimerBus>(
  report: CounterFrequencyReport, acpiRootPointer: UInt64, memory: inout Memory,
  policy: CalibrationPolicy = CalibrationPolicy(), bus: inout Bus
) -> Result<PlatformCalibration, CalibrationFailure> {
  var timers = AcpiReferenceTimers()
  if acpiRootPointer != 0 {
    switch findAcpiReferenceTimers(rootPointer: acpiRootPointer, memory: &memory) {
    case .success(let found): timers = found
    case .failure: return .failure(.referenceUnreadable)
    }
  }
  return calibrateCounter(report: report, timers: timers, policy: policy, bus: &bus)
}

/// The complete x64 boot frequency composition of section 17.1: decode the
/// current CPU's CPUID frequency evidence by the architectural leaf-presence
/// rules, find the machine's second reference in ACPI firmware tables and
/// corroborate or measure the time-stamp counter through the platform timer
/// bus.
///
/// This is the package boundary an x64 kernel composition uses so the three
/// halves cannot drift apart. CPUID decoding decides what the processor
/// states; ACPI discovery decides what reference firmware states; calibration
/// decides whether those statements are evidence of the counter. In
/// particular, a nominal base-frequency report is never promoted to an exact
/// frequency: with no usable reference it remains `noFrequency`, and with one
/// the counter is measured and then checked against the nominal tolerance.
/// A nonzero `acpiRootPointer` whose tables are unreadable or malformed fails
/// closed rather than silently reducing the machine to CPUID-only evidence.
///
/// Execute on the boot CPU before publishing the clock, with migration
/// excluded if the result will be attributed to that CPU. CPUID evidence is
/// per-execution-CPU input; cross-CPU synchronization remains the separate
/// counter-exchange and machine-epoch admission proof.
@_semantics("tarwin.context.any")
public func calibrateX64Counter<Memory: FirmwareTableMemory & ~Copyable, Bus: PlatformTimerBus>(
  cpuid: (UInt32) -> X64CpuidLeaf,
  acpiRootPointer: UInt64,
  memory: inout Memory,
  policy: CalibrationPolicy = CalibrationPolicy(),
  bus: inout Bus
) -> Result<PlatformCalibration, CalibrationFailure> {
  calibrateCounter(
    report: x64CounterFrequencyReport(cpuid: cpuid),
    acpiRootPointer: acpiRootPointer,
    memory: &memory,
    policy: policy,
    bus: &bus)
}

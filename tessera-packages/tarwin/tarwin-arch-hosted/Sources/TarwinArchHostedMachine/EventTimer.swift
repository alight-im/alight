import KCore

// The second reference of section 17.1 as a UEFI machine has it: a high
// precision event timer, a block of registers with its own oscillator that
// firmware names in a table (`acpiTables(_:at:configurationSpaces:eventTimer:)`).
// `HostedReferenceTimer` is such a reference with the reading already done;
// this is the one a kernel has to find and read itself: capabilities that
// state the period, a main counter firmware may have left halted, and a
// 64-bit count read in two halves that can tear between them.
//
// The block is the IA-PC HPET register layout. Its comparators hold what is
// written to them and can raise nothing: no interrupt route is offered
// (neither a controller input nor a message), which the capabilities say.
// The machine's deadlines are the per-CPU comparators (section 17.2); the
// event timer is here to be read.

/// What an event timer block is, as its capabilities state it.
public struct HostedEventTimerHardware: Equatable, Sendable {
  /// The period of one count, in femtoseconds, as the capabilities state it.
  public let periodFemtoseconds: UInt32
  /// A 64-bit main counter; otherwise 32 bits.
  public let wide: Bool
  /// How many comparators the block has.
  public let comparators: Int
  /// How far the oscillator is from the machine's time, in parts per
  /// billion: positive when it counts fast.
  public let errorPartsPerBillion: Int64
  /// Counter ticks one read of the main counter takes.
  public let readTicks: UInt64
  /// Whether firmware leaves the main counter running. A halted counter
  /// stands at zero until the kernel enables it.
  public let runningAtBoot: Bool
  public let vendor: UInt16

  /// Nil for no period or one above 100 ns (the longest the block may
  /// state), no comparator or more than the 24 the block has registers
  /// for, an error of a billion parts or more, or a read longer than a
  /// second.
  public init?(
    periodFemtoseconds: UInt32 = 69_841_279, wide: Bool = true, comparators: Int = 3,
    errorPartsPerBillion: Int64 = 0, readTicks: UInt64 = 0, runningAtBoot: Bool = false,
    vendor: UInt16 = 0x5457
  ) {
    guard periodFemtoseconds != 0, periodFemtoseconds <= 100_000_000,
      (1...24).contains(comparators),
      errorPartsPerBillion > -1_000_000_000, errorPartsPerBillion < 1_000_000_000,
      readTicks <= 1_000_000_000
    else { return nil }
    self.periodFemtoseconds = periodFemtoseconds
    self.wide = wide
    self.comparators = comparators
    self.errorPartsPerBillion = errorPartsPerBillion
    self.readTicks = readTicks
    self.runningAtBoot = runningAtBoot
    self.vendor = vendor
  }

  /// The general capabilities register: revision 1, the comparators, the
  /// counter's width, no legacy replacement route, the vendor, the period.
  public var capabilities: UInt64 {
    UInt64(periodFemtoseconds) << 32 | UInt64(vendor) << 16 | (wide ? 1 << 13 : 0)
      | UInt64(comparators - 1) << 8 | 1
  }

  /// Counts the oscillator makes over `ticks` of the machine counter.
  func counts(over ticks: UInt64) -> UInt64 {
    // Femtoseconds elapsed, scaled by the oscillator's error, over the
    // period: at most 2^64 * 2^20 * 2^31, which 128 bits hold.
    let scaled = UInt128(ticks) * 1_000_000 * UInt128(1_000_000_000 + errorPartsPerBillion)
    return UInt64(truncatingIfNeeded: scaled / (UInt128(periodFemtoseconds) * 1_000_000_000))
  }
}

/// A high precision event timer of one machine: a `HostedDeviceRegisters`
/// device of `registerBytes`. Registers are read and written four or eight
/// bytes at a time, as the block requires; any other width reads zero,
/// stores nothing and is counted. On a machine that is over the block is
/// gone: loads read all ones and stores are lost.
///
/// | Offset | Register |
/// |---|---|
/// | 0x000 | capabilities (read-only) |
/// | 0x010 | configuration: bit 0 runs the main counter |
/// | 0x020 | interrupt status: always zero |
/// | 0x0F0 | main counter; written only while halted |
/// | 0x100 + 0x20 n | comparator n's configuration |
/// | 0x108 + 0x20 n | comparator n's value |
public final class HostedEventTimer: HostedDeviceRegisters, @unchecked Sendable {
  public static var registerBytes: UInt64 { 1024 }

  public let machine: HostedMachine
  public let hardware: HostedEventTimerHardware
  private let lock = HostMonitor()
  private var running: Bool
  /// The count when the counter last started or stopped, and the machine
  /// counter then.
  private var base: UInt64 = 0
  private var since: UInt64
  private var comparatorConfiguration: [UInt64]
  private var comparatorValue: [UInt64]
  private let invalid = KernelAtomicUInt64(0)
  private let ignored = KernelAtomicUInt64(0)

  public init(machine: HostedMachine, hardware: HostedEventTimerHardware) {
    self.machine = machine
    self.hardware = hardware
    running = hardware.runningAtBoot
    since = machine.counter()
    comparatorConfiguration = [UInt64](repeating: 0, count: hardware.comparators)
    comparatorValue = [UInt64](repeating: 0, count: hardware.comparators)
  }

  private var mask: UInt64 { hardware.wide ? .max : 0xFFFF_FFFF }

  /// The caller holds the lock.
  private func count(at now: UInt64) -> UInt64 {
    guard running else { return base }
    return (base &+ hardware.counts(over: now > since ? now - since : 0)) & mask
  }

  /// The main counter now, read at no cost: the viewer's read, not a CPU's.
  public var count: UInt64 {
    let now = machine.counter()
    return lock.withLock { count(at: now) }
  }

  /// Whether the main counter runs.
  public var isRunning: Bool { lock.withLock { running } }

  /// Accesses of a width the block does not take.
  public var invalidAccessCount: UInt64 { invalid.loadAcquire() }

  /// Stores that changed nothing because the register cannot be written
  /// then: the main counter while it runs.
  public var ignoredStoreCount: UInt64 { ignored.loadAcquire() }

  /// The value comparator `index` holds; nil for a comparator the block
  /// lacks.
  public func comparator(_ index: Int) -> UInt64? {
    lock.withLock { index >= 0 && index < comparatorValue.count ? comparatorValue[index] : nil }
  }

  /// Takes the time a read of the main counter takes, on the machine
  /// counter. False when the machine ended meanwhile.
  private func spendRead() -> Bool {
    let ticks = hardware.readTicks
    guard ticks != 0 else { return true }
    if machine.manual { return machine.advanceCounter(by: ticks) }
    let (end, overflow) = machine.counter().addingReportingOverflow(ticks)
    guard !overflow else { return false }
    while machine.counter() < end {
      guard machine.resetState.loadSeqCst() == 0 else { return false }
      hostedSpinPause()
    }
    return true
  }

  /// The 64-bit register at `offset`, a multiple of eight. The caller
  /// holds the lock.
  private func register(_ offset: UInt64, at now: UInt64) -> UInt64 {
    switch offset {
    case 0x000: return hardware.capabilities
    case 0x010: return running ? 1 : 0
    case 0x0F0: return count(at: now)
    case 0x100..<0x100 + 0x20 * UInt64(hardware.comparators):
      let index = Int((offset - 0x100) / 0x20)
      switch (offset - 0x100) % 0x20 {
      // Bit 5 says the comparator is as wide as the counter. The high
      // half, the controller inputs it can be routed to, is empty; so are
      // the periodic and message capabilities.
      case 0x00: return comparatorConfiguration[index] | (hardware.wide ? 1 << 5 : 0)
      case 0x08: return comparatorValue[index]
      default: return 0
      }
    default: return 0
    }
  }

  /// Stores the bits of `value` under `bits` into the register at `offset`.
  /// The caller holds the lock.
  private func setRegister(_ offset: UInt64, _ value: UInt64, bits: UInt64, at now: UInt64) {
    switch offset {
    case 0x010:
      guard bits & 1 != 0 else { return }
      let run = value & 1 != 0
      guard run != running else { return }
      base = count(at: now)
      since = now
      running = run
    case 0x0F0:
      guard !running else {
        _ = ignored.wrappingAddRelease(1)
        return
      }
      base = (base & ~bits | value & bits) & mask
    case 0x100..<0x100 + 0x20 * UInt64(hardware.comparators):
      let index = Int((offset - 0x100) / 0x20)
      switch (offset - 0x100) % 0x20 {
      case 0x00:
        // Level or edge, enabled, and on a wide block the 32-bit mode. The
        // route field keeps nothing: no route is offered.
        let writable: UInt64 = (0x2 | 0x4 | (hardware.wide ? 0x100 : 0)) & bits
        comparatorConfiguration[index] = comparatorConfiguration[index] & ~writable | value & writable
        if comparatorConfiguration[index] & 0x100 != 0 { comparatorValue[index] &= 0xFFFF_FFFF }
      case 0x08:
        let narrow = !hardware.wide || comparatorConfiguration[index] & 0x100 != 0
        comparatorValue[index] =
          (comparatorValue[index] & ~bits | value & bits) & (narrow ? 0xFFFF_FFFF : .max)
      default: break
      }
    default: break
    }
  }

  public func load(offset: UInt64, width: Int) -> UInt64 {
    let ones: UInt64 = width >= 8 ? .max : UInt64(1) << UInt64(width * 8) - 1
    guard machine.resetState.loadSeqCst() == 0 else { return ones }
    guard width == 4 || width == 8 else {
      _ = invalid.wrappingAddRelease(1)
      return 0
    }
    let aligned = offset & ~7
    if aligned == 0x0F0, !spendRead() { return ones }
    let now = machine.counter()
    let whole = lock.withLock { register(aligned, at: now) }
    return width == 8 ? whole : whole >> ((offset & 4) * 8) & 0xFFFF_FFFF
  }

  public func store(offset: UInt64, width: Int, value: UInt64) {
    guard machine.resetState.loadSeqCst() == 0 else { return }
    guard width == 4 || width == 8 else {
      _ = invalid.wrappingAddRelease(1)
      return
    }
    let shift = (offset & 4) * 8
    let bits: UInt64 = width == 8 ? .max : 0xFFFF_FFFF << shift
    let now = machine.counter()
    lock.withLock { setRegister(offset & ~7, value << shift, bits: bits, at: now) }
  }
}

/// An event timer where the board has it: the block's registers at
/// physical address `base`, which is what the firmware table names.
public struct HostedACPIEventTimer: Sendable {
  public let timer: HostedEventTimer
  public let base: UInt64

  /// Nil for a base that is not a multiple of a 4 KiB page, which the
  /// table promises the block has to itself.
  public init?(timer: HostedEventTimer, base: UInt64) {
    guard base & 0xFFF == 0 else { return nil }
    self.timer = timer
    self.base = base
  }

  var decoded: HostedFirmwareRange? {
    HostedFirmwareRange(base: base, byteCount: HostedEventTimer.registerBytes)
  }
}

extension HostedACPITables {
  /// The byte firmware left at a physical address; nil outside the tables
  /// (tarwin-time's `FirmwareTableMemory`, matched member for member).
  public func byte(at physical: UInt64) -> UInt8? {
    guard physical >= address, physical - address < UInt64(bytes.count) else { return nil }
    return bytes[Int(physical - address)]
  }
}

/// What a boot calibration reads on the boot CPU of a machine whose
/// firmware is ACPI (tarwin-time's `PlatformTimerBus`, matched member for
/// member): the counter as the calling CPU reads it, and the registers of
/// the event timer by their physical addresses. The hosted machine has no
/// I/O ports.
public struct HostedPlatformTimerBus: Sendable {
  public let machine: HostedMachine
  private let base: UInt64
  private let mapping: HostedDeviceMapping?

  /// Maps the event timer's block, when the board has one. Nil when the
  /// machine has no mapping left for it.
  public init?(machine: HostedMachine, eventTimer: HostedACPIEventTimer? = nil) {
    self.machine = machine
    base = eventTimer?.base ?? 0
    if let eventTimer {
      guard
        let mapping = machine.mapDeviceMemory(
          eventTimer.timer, byteCount: HostedEventTimer.registerBytes)
      else { return nil }
      self.mapping = mapping
    } else {
      mapping = nil
    }
  }

  /// Removes the mapping, when the calibration is done with the bus.
  @discardableResult
  public func unmap() -> Bool { mapping.map { machine.unmapDeviceMemory($0) } ?? true }

  private func address(_ physical: UInt64) -> UInt64? {
    guard let mapping, physical & 3 == 0, physical >= base,
      physical - base <= HostedEventTimer.registerBytes - 4
    else { return nil }
    return mapping.base + (physical - base)
  }

  public mutating func readCounter() -> UInt64? { machine.readCounter() }

  public mutating func port32(_ port: UInt64) -> UInt32? { nil }

  public mutating func register32(_ physical: UInt64) -> UInt32? {
    guard machine.currentCPU != nil, machine.resetState.loadSeqCst() == 0,
      let address = address(physical), let value = machine.mmioLoad(address, width: 4)
    else { return nil }
    return UInt32(truncatingIfNeeded: value)
  }

  public mutating func setRegister32(_ physical: UInt64, _ value: UInt32) -> Bool {
    guard machine.currentCPU != nil, machine.resetState.loadSeqCst() == 0,
      let address = address(physical)
    else { return false }
    return machine.mmioStore(UInt64(value), to: address, width: 4)
  }

  public mutating func relax() { hostedSpinPause() }
}

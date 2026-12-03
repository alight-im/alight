// EFI_MP_SERVICES_PROTOCOL (UEFI Platform Initialization specification,
// volume 2, section 13.4), as far as tarboot needs it: on x64 every
// processor has to report its own CPUID evidence before admission
// (Tarwin.md section 5.1), and while boot services are up firmware owns the
// application processors, so firmware runs the probe on each of them
// (decision BO-069).

/// Firmware's multiprocessor service. Valid only while boot services are up.
public struct FirmwareProcessorService {
  typealias Count =
    @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt>)
    -> UInt
  typealias Info = @convention(c) (UnsafeRawPointer, UInt, UnsafeMutableRawPointer) -> UInt
  typealias StartOne =
    @convention(c) (
      UnsafeRawPointer, UnsafeRawPointer, UInt, UnsafeRawPointer?, UInt,
      UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
    ) -> UInt
  typealias Current = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<UInt>) -> UInt

  private let table: UnsafeRawPointer
  private let count: Count
  private let info: Info
  private let startOne: StartOne
  private let current: Current

  /// `table` is the protocol interface firmware returned for
  /// EFI_MP_SERVICES_PROTOCOL: trusted, firmware-mapped storage.
  @unsafe public init?(table: UnsafeRawPointer) {
    guard UInt(bitPattern: table) & 7 == 0,
      let count = table.load(fromByteOffset: 0, as: Count?.self),
      let info = table.load(fromByteOffset: 8, as: Info?.self),
      let startOne = table.load(fromByteOffset: 24, as: StartOne?.self),
      let current = table.load(fromByteOffset: 48, as: Current?.self)
    else { return nil }
    self.table = table
    self.count = count
    self.info = info
    self.startOne = startOne
    self.current = current
  }

  /// How many processors firmware knows. Nil unless every one of them is
  /// enabled: a processor firmware will not run cannot report its features,
  /// and Tarwin admits a machine only on evidence from all of them.
  public func processorCount() -> UInt? {
    var total: UInt = 0
    var enabled: UInt = 0
    guard count(table, &total, &enabled) == 0, total > 0, enabled == total else { return nil }
    return total
  }

  /// Firmware's number for the processor making this call.
  public func currentProcessor() -> UInt? {
    var number = UInt.max
    guard current(table, &number) == 0, number != .max else { return nil }
    return number
  }

  /// The hardware identifier (local APIC ID) of processor `number`; nil when
  /// firmware does not know it or reports it disabled or unhealthy.
  public func hardwareID(of number: UInt) -> UInt64? {
    // EFI_PROCESSOR_INFORMATION: identifier, status flags, location and
    // extended location, 48 bytes.
    var record = InlineArray<8, UInt64>(repeating: 0)
    let status = withUnsafeMutableBytes(of: &record) { info(table, number, $0.baseAddress!) }
    // Status flags: bit 1 enabled, bit 2 healthy.
    guard status == 0, record[1] & 0b110 == 0b110 else { return nil }
    return record[0]
  }

  /// Run `procedure(argument)` on processor `number` and wait for it to
  /// return, at most `timeoutMicroseconds`. `procedure` is the address of
  /// a function with the firmware calling convention that takes one
  /// pointer; it runs with interrupts off on that processor's firmware
  /// stack and may call no firmware service. False when firmware refused,
  /// the processor is the caller, or the procedure did not finish in time.
  @unsafe public func run(
    on number: UInt, procedure: UnsafeRawPointer, argument: UnsafeMutableRawPointer,
    timeoutMicroseconds: UInt
  ) -> Bool {
    guard timeoutMicroseconds > 0 else { return false }
    return startOne(table, procedure, number, nil, timeoutMicroseconds, argument, nil) == 0
  }
}

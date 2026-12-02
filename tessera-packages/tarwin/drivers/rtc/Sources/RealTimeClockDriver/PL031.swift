// Arm PrimeCell Real Time Clock (PL031, DDI 0224): a free-running 32-bit
// one-second counter with one match register. Matched by the device-tree
// compatible string `arm,pl031` (and `arm,primecell` identification).

import TarwinDeviceKit

public enum PL031Layout: RegisterLayout {
  public static let byteCount: UInt64 = 0x1000
  static func rw(_ offset: UInt64) -> RegisterDefinition {
    RegisterDefinition(offset: offset, width: .u32, access: .readWrite, ordering: .ordered)!
  }
  static func ro(_ offset: UInt64) -> RegisterDefinition {
    RegisterDefinition(offset: offset, width: .u32, access: .readOnly, ordering: .acquire)!
  }
  static let data = ro(0x000)
  static let match = rw(0x004)
  static let load = rw(0x008)
  static let control = rw(0x00c)
  static let interruptMask = rw(0x010)
  static let rawStatus = ro(0x014)
  static let maskedStatus = ro(0x018)
  static let interruptClear = RegisterDefinition(
    offset: 0x01c, width: .u32, access: .writeOnly, ordering: .release)!
  static func identification(_ index: UInt64) -> RegisterDefinition { ro(0xfe0 + index * 4) }
}

public struct PL031Clock: RealTimeClock {
  public static let deviceTreeCompatible = "arm,pl031"

  private let registers: Registers<PL031Layout>

  public let limits = RealTimeClockLimits(
    resolutionNanoseconds: 1_000_000_000, earliestSeconds: 0,
    latestSeconds: Int64(UInt32.max), alarmHorizonSeconds: nil)

  /// Probes the PrimeCell identification registers and starts the counter.
  /// Anything that does not identify as a PL031 is declined: the register
  /// block was described by firmware, which is evidence, not proof.
  public init?(backend: any MmioRegisterBackend) {
    guard let registers = Registers<PL031Layout>(backend: backend) else { return nil }
    var identity: UInt64 = 0
    for index in 0..<8 as Range<UInt64> {
      guard case .success(let byte) = registers.read32(PL031Layout.identification(index)),
        byte <= 0xff
      else { return nil }
      identity |= UInt64(byte) << (index * 8)
    }
    // Part number 0x031, designer 0x41 (Arm); PrimeCell component 0xB105F00D.
    guard identity & 0xf_ffff == 0x4_1031, identity >> 32 == 0xb105_f00d else { return nil }
    self.registers = registers
    // RTCCR bit 0 starts the counter; it cannot be cleared again except by
    // reset, so this is idempotent across driver restarts.
    guard case .success = registers.write32(PL031Layout.control, 1) else { return nil }
  }

  public mutating func now() -> Result<WallClockTime, DriverError> {
    registers.read32(PL031Layout.data).map { WallClockTime(seconds: Int64($0))! }
  }

  public mutating func set(_ time: WallClockTime) -> Result<Void, DriverError> {
    guard (limits.earliestSeconds...limits.latestSeconds).contains(time.seconds) else {
      return .failure(ClockRefusal.outOfRange)
    }
    // The match register compares against the counter, so an armed alarm
    // keeps its absolute meaning across the load.
    return registers.write32(PL031Layout.load, UInt32(time.seconds))
  }

  public mutating func setAlarm(atSeconds seconds: Int64) -> Result<Void, DriverError> {
    let registers = self.registers
    return attempt { () throws(DriverError) in
      guard (0...Int64(UInt32.max)).contains(seconds) else { throw ClockRefusal.outOfRange }
      guard seconds > Int64(try registers.read32(PL031Layout.data).get()) else {
        throw ClockRefusal.notFuture
      }
      try registers.write32(PL031Layout.interruptMask, 0).get()
      try registers.write32(PL031Layout.match, UInt32(seconds)).get()
      try registers.write32(PL031Layout.interruptClear, 1).get()
      try registers.write32(PL031Layout.interruptMask, 1).get()
      // The comparison is equality: a counter that stepped past the match
      // value while it was being written would never fire. Detect that and
      // refuse instead of leaving a wake armed that cannot happen.
      let after = Int64(try registers.read32(PL031Layout.data).get())
      if after > seconds, try registers.read32(PL031Layout.rawStatus).get() & 1 == 0 {
        try registers.write32(PL031Layout.interruptMask, 0).get()
        throw ClockRefusal.notFuture
      }
    }
  }

  public mutating func cancelAlarm() -> Result<Void, DriverError> {
    let registers = self.registers
    return attempt { () throws(DriverError) in
      try registers.write32(PL031Layout.interruptMask, 0).get()
      try registers.write32(PL031Layout.interruptClear, 1).get()
    }
  }

  public mutating func serviceInterrupt() -> Result<Bool, DriverError> {
    let registers = self.registers
    return attempt { () throws(DriverError) in
      guard try registers.read32(PL031Layout.maskedStatus).get() & 1 != 0 else { return false }
      try registers.write32(PL031Layout.interruptMask, 0).get()
      try registers.write32(PL031Layout.interruptClear, 1).get()
      return true
    }
  }
}

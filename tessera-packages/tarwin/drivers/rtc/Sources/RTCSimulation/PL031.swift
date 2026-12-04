import RealTimeClockDriver
import TarwinDeviceKit

/// A register-level model of the ARM PrimeCell PL031 real-time clock
/// (DeviceKit.md section 20.3), written from DDI 0224 and checked against
/// QEMU's model. Time is virtual: tests advance it explicitly, so interrupt
/// ordering is deterministic and does not depend on the host's wall clock.
public final class SimulatedPL031: MmioRegisterBackend, @unchecked Sendable {
  public let byteCount: UInt64 = 0x1000
  /// What the driver did that the device does not define. An access still
  /// answers as hardware does; findings are for the test that judges it.
  public private(set) var findings: [String] = []
  /// Register accesses made so far, for leak and cost checks.
  public private(set) var accesses = 0

  private var nanoseconds: UInt64 = 0
  /// Difference between the counter and whole seconds of virtual time.
  private var tickOffset: Int64
  private var match: UInt32 = 0
  private var loadValue: UInt32 = 0
  private var interruptMask: UInt32 = 0
  private var rawStatus: UInt32 = 0
  /// Whether the latest match/load write has an alarm transition still
  /// outstanding. Like QEMU's timer, the comparison is an event: clearing
  /// the status does not make the same second fire again.
  private var alarmRunning = false

  public init(startSeconds: UInt32) {
    tickOffset = Int64(startSeconds)
  }

  private var counter: UInt32 {
    UInt32(truncatingIfNeeded: tickOffset &+ Int64(nanoseconds / 1_000_000_000))
  }

  public var interruptAsserted: Bool { rawStatus & interruptMask & 1 != 0 }

  private func fireIfMatchReached(from before: UInt32, to _: UInt32, elapsedSeconds: UInt64) {
    // PL031 compares equality. The subtraction is deliberately wrapping,
    // as the hardware's modulo-2^32 counter is.
    guard alarmRunning else { return }
    if elapsedSeconds >= UInt64(UInt32.max) {
      alarmRunning = false
      rawStatus |= 1
      return
    }
    let elapsed = UInt32(truncatingIfNeeded: elapsedSeconds)
    let untilMatch = match &- before
    if untilMatch <= elapsed {
      alarmRunning = false
      rawStatus |= 1
    }
  }

  /// Programs the one outstanding match transition after a match or load
  /// write, exactly as the device's timer is reprogrammed by either one.
  private func programAlarm() {
    if match == counter {
      alarmRunning = false
      rawStatus |= 1
    } else {
      alarmRunning = true
    }
  }

  private func note(_ text: String) {
    if !findings.contains(text) { findings.append(text) }
  }

  /// Advances virtual time. The counter starts a second at each exact
  /// one-second boundary; an alarm whose instant was crossed fired then,
  /// whether or not its interrupt was masked.
  public func advance(nanoseconds delta: UInt64) {
    let before = counter
    let beforeWhole = nanoseconds / 1_000_000_000
    nanoseconds = nanoseconds &+ delta
    let elapsedWhole = (nanoseconds / 1_000_000_000) &- beforeWhole
    fireIfMatchReached(from: before, to: counter, elapsedSeconds: elapsedWhole)
  }
  public func advance(seconds: UInt64) { advance(nanoseconds: seconds &* 1_000_000_000) }

  public func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    accesses &+= 1
    guard width == .u32, offset % 4 == 0, offset < byteCount else {
      note("misaligned or wrong-width PL031 read at \(offset)")
      return .success(0)
    }
    switch offset {
    case 0x00: return .success(UInt64(counter))
    case 0x04: return .success(UInt64(match))
    case 0x08: return .success(UInt64(loadValue))
    case 0x0c:
      // The control's run bit is permanently set once out of reset.
      return .success(1)
    case 0x10: return .success(UInt64(interruptMask))
    case 0x14: return .success(UInt64(rawStatus))
    case 0x18: return .success(UInt64(rawStatus & interruptMask))
    case 0x1c:
      note("read of write-only PL031 interrupt-clear")
      return .success(0)
    case 0xfe0...0xfff:
      // Peripheral ID 031/Arm and PrimeCell component ID, one byte per word.
      let bytes: [UInt8] = [0x31, 0x10, 0x14, 0x00, 0x0d, 0xf0, 0x05, 0xb1]
      return .success(UInt64(bytes[Int((offset - 0xfe0) / 4)]))
    default:
      note("read of reserved PL031 register at \(offset)")
      return .success(0)
    }
  }

  public func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    accesses &+= 1
    guard width == .u32, offset % 4 == 0, offset < byteCount else {
      note("misaligned or wrong-width PL031 write at \(offset)")
      return .success(())
    }
    let word = UInt32(truncatingIfNeeded: value)
    switch offset {
    case 0x04:
      match = word
      programAlarm()
    case 0x08:
      let before = counter
      loadValue = word
      tickOffset &+= Int64(Int32(bitPattern: word &- before))
      programAlarm()
    case 0x0c:
      // The run bit cannot be cleared except by reset; writes are ignored.
      break
    case 0x10:
      interruptMask = word & 1
    case 0x1c:
      rawStatus &= ~(word & 1)
    case 0x00, 0x14, 0x18:
      note("write to read-only PL031 register at \(offset)")
    default:
      note("write of reserved PL031 register at \(offset)")
    }
    return .success(())
  }
}

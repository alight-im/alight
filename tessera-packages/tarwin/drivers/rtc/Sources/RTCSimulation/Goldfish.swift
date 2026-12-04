import RealTimeClockDriver
import TarwinDeviceKit

/// A register-level model of the Goldfish real-time clock (DeviceKit.md
/// section 20.3), written from the Goldfish virtual-hardware document and
/// checked against QEMU. Its clock advances only when the test says so.
public final class SimulatedGoldfishRTC: MmioRegisterBackend, @unchecked Sendable {
  public let byteCount: UInt64 = 0x20
  /// What the driver did that the device does not define.
  public private(set) var findings: [String] = []
  /// Register accesses made so far, for cost checks.
  public private(set) var accesses = 0

  private var nanoseconds: UInt64 = 0
  /// Difference between the device's nanosecond count and virtual time.
  private var tickOffset: UInt64
  private var latchedTimeHigh: UInt32 = 0
  private var alarmNext: UInt64 = 0
  private var alarmRunning = false
  private var interruptEnabled: UInt32 = 0
  private var interruptPending = false

  public init(startNanoseconds: UInt64) { tickOffset = startNanoseconds }

  private var count: UInt64 { tickOffset &+ nanoseconds }
  public var interruptAsserted: Bool { interruptPending && interruptEnabled != 0 }

  private func note(_ text: String) {
    if !findings.contains(text) { findings.append(text) }
  }

  private func interruptIfAlarmDue(from before: UInt64, to after: UInt64) {
    guard alarmRunning else { return }
    // The practical range never wraps a 64-bit nanosecond count; modular
    // subtraction is still the hardware-accurate comparison near the wrap.
    if alarmNext &- before <= after &- before {
      alarmRunning = false
      interruptPending = true
    }
  }

  private func armAlarm() {
    if alarmNext <= count {
      alarmRunning = false
      interruptPending = true
    } else {
      alarmRunning = true
    }
  }

  public func advance(nanoseconds delta: UInt64) {
    let before = count
    nanoseconds = nanoseconds &+ delta
    interruptIfAlarmDue(from: before, to: count)
  }
  public func advance(seconds: UInt64) { advance(nanoseconds: seconds &* 1_000_000_000) }

  private func replaceTime(lowHalf: Bool, value: UInt32) {
    let current = count
    let replacement: UInt64
    if lowHalf {
      replacement = (current & 0xffff_ffff_0000_0000) | UInt64(value)
    } else {
      replacement = (current & 0x0000_0000_ffff_ffff) | (UInt64(value) << 32)
    }
    tickOffset = tickOffset &+ replacement &- current
  }

  public func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    accesses &+= 1
    guard width == .u32, offset % 4 == 0, offset < byteCount else {
      note("misaligned or wrong-width Goldfish RTC read at \(offset)")
      return .success(0)
    }
    switch offset {
    case 0x00:
      let now = count
      latchedTimeHigh = UInt32(truncatingIfNeeded: now >> 32)
      return .success(UInt64(UInt32(truncatingIfNeeded: now)))
    case 0x04: return .success(UInt64(latchedTimeHigh))
    case 0x08: return .success(UInt64(UInt32(truncatingIfNeeded: alarmNext)))
    case 0x0c: return .success(UInt64(UInt32(truncatingIfNeeded: alarmNext >> 32)))
    case 0x10: return .success(UInt64(interruptEnabled))
    case 0x18: return .success(alarmRunning ? 1 : 0)
    case 0x14, 0x1c:
      note("read of write-only Goldfish RTC register at \(offset)")
      return .success(0)
    default:
      note("read of reserved Goldfish RTC register at \(offset)")
      return .success(0)
    }
  }

  public func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    accesses &+= 1
    guard width == .u32, offset % 4 == 0, offset < byteCount else {
      note("misaligned or wrong-width Goldfish RTC write at \(offset)")
      return .success(())
    }
    let word = UInt32(truncatingIfNeeded: value)
    switch offset {
    case 0x00: replaceTime(lowHalf: true, value: word)
    case 0x04: replaceTime(lowHalf: false, value: word)
    case 0x08:
      alarmNext = (alarmNext & 0xffff_ffff_0000_0000) | UInt64(word)
      armAlarm()
    case 0x0c:
      alarmNext = (alarmNext & 0x0000_0000_ffff_ffff) | (UInt64(word) << 32)
    case 0x10: interruptEnabled = word & 1
    case 0x14: alarmRunning = false
    case 0x1c: interruptPending = false
    default:
      note("write of reserved Goldfish RTC register at \(offset)")
    }
    return .success(())
  }
}

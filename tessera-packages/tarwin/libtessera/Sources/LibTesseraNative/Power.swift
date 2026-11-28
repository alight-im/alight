import LibTesseraTarwin
import Synchronization
import TarwinABI

// LibTessera.md section 18.

public struct PowerInfo: Equatable, Sendable {
  public static let noBattery: UInt32 = 0xFFFF_FFFF
  public var batteryPercent, batteryState, externalPower, thermalLevel: UInt32
  public var lowPowerMode: Bool
  public var timeToEmpty, timeToFull: UInt64
  public var powerDrawMilliwatts, cpuThrottlePercent, gpuThrottlePercent: UInt32
  public var updated: UInt64
  public static let byteCount = 64

  /// Nil when a field is outside its defined range: such a record is a
  /// torn or hostile page, never data.
  public init?(wire b: UnsafeRawBufferPointer) {
    guard b.count >= Self.byteCount else { return nil }
    batteryPercent = Wire.u32(b, 0)
    batteryState = Wire.u32(b, 4)
    externalPower = Wire.u32(b, 8)
    thermalLevel = Wire.u32(b, 12)
    let low = Wire.u8(b, 16)
    lowPowerMode = low != 0
    timeToEmpty = Wire.u64(b, 24)
    timeToFull = Wire.u64(b, 32)
    powerDrawMilliwatts = Wire.u32(b, 40)
    cpuThrottlePercent = Wire.u32(b, 44)
    gpuThrottlePercent = Wire.u32(b, 48)
    updated = Wire.u64(b, 56)
    guard batteryPercent <= 100 || batteryPercent == Self.noBattery, batteryState <= 4,
      externalPower <= 4, thermalLevel <= 3, low <= 1, cpuThrottlePercent <= 100,
      gpuThrottlePercent <= 100
    else { return nil }
  }
}

public enum WakeLockKind: UInt32, Sendable { case cpu, display, audio, network }

fileprivate enum PowerPageReadOutcome {
  case value(PowerInfo)
  case inconsistent
  case invalid
}

/// The power page the Power service publishes: the 64-byte `PowerInfo`
/// then a sequence word, odd while the writer is inside an update.
public struct PowerPage {
  private let page: UnsafeRawPointer
  static let sequenceOffset = 64
  static let attempts = 8

  /// `page` is the mapped, 8-byte-aligned shared page.
  public init?(page: UnsafeRawBufferPointer) {
    guard let base = page.baseAddress, page.count >= Self.sequenceOffset + 8,
      UInt(bitPattern: base) % 8 == 0
    else { return nil }
    self.page = base
  }

  /// A consistent snapshot with no system call; nil when the page is not
  /// published yet, the writer kept it busy for every attempt or the record
  /// is out of range.
  public func read() -> PowerInfo? {
    guard case .value(let info) = readOutcome() else { return nil }
    return info
  }

  fileprivate func readOutcome() -> PowerPageReadOutcome {
    let sequence = (page + Self.sequenceOffset).assumingMemoryBound(to: Atomic<UInt64>.self)
    for _ in 0..<Self.attempts {
      let before = sequence.pointee.load(ordering: .sequentiallyConsistent)
      // Zero is the writer's initial state, not a publication of a zeroed
      // power record; odd is a publication in progress.
      if before == 0 || before & 1 != 0 { continue }
      var copy: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
        (0, 0, 0, 0, 0, 0, 0, 0)
      withUnsafeMutableBytes(of: &copy) { $0.copyMemory(from: UnsafeRawBufferPointer(start: page, count: 64)) }
      guard sequence.pointee.load(ordering: .sequentiallyConsistent) == before else { continue }
      guard let info = withUnsafeBytes(of: &copy, { PowerInfo(wire: $0) })
      else {
        return .invalid
      }
      return .value(info)
    }
    return .inconsistent
  }
}

extension LibTessera {
  /// `Power.read` through the kernel.
  public mutating func powerRead() throws(TesseraError) -> PowerInfo {
    try withRecord(PowerInfo.byteCount) { (bytes) throws(TesseraError) in
      _ = try call(TarwinCall.powerRead, address(bytes.baseAddress))
      guard let info = PowerInfo(wire: UnsafeRawBufferPointer(bytes)) else {
        throw TesseraError(.badState)
      }
      return info
    }
  }

  /// `Power.read` from the shared page, with no kernel entry. A page that
  /// stays under update longer than the bounded read is `ShouldWait`; a
  /// consistent but impossible record is the publisher's `BadState`.
  public mutating func powerRead(page: PowerPage) throws(TesseraError) -> PowerInfo {
    switch page.readOutcome() {
    case .value(let info): return info
    case .inconsistent: throw TesseraError(.shouldWait)
    case .invalid: throw TesseraError(.badState)
    }
  }

  /// result0 of the completion is the WakeLock handle; closing releases.
  /// A zero timeout selects the system default.
  public mutating func wakeLockAcquire(
    kind: WakeLockKind, reason: UnsafeRawBufferPointer, timeout: UInt64, port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard reason.count <= 64 else { throw TesseraError(.nameTooLong) }
    guard wireValidUTF8(reason) else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.wakeLockAcquire, UInt64(kind.rawValue), address(reason.baseAddress),
      UInt64(reason.count), timeout, port.raw, key)
  }

  /// Asks to be resumed or relaunched at `deadline` (Boottime) ± tolerance.
  public mutating func powerScheduleWake(
    deadline: UInt64, tolerance: UInt64, port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try call(TarwinCall.powerScheduleWake, deadline, tolerance, port.raw, key)
  }
}

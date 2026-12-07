import LibTesseraTarwin
import Synchronization
import TarwinABI

// LibTessera.md section 18.

/// The machine's visible thermal band (LibTessera.md sections 12 and 18).
/// Its wire numbering is the one Tarwin's thermal policy publishes: nominal
/// through critical as zero through three.
public enum ThermalLevel: UInt32, Sendable {
  case nominal, fair, serious, critical
}

public struct PowerInfo: Equatable, Sendable {
  public static let noBattery: UInt32 = 0xFFFF_FFFF
  public var batteryPercent, batteryState, externalPower: UInt32
  public var thermalLevel: ThermalLevel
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
    guard let decodedThermalLevel = ThermalLevel(rawValue: Wire.u32(b, 12)) else { return nil }
    thermalLevel = decodedThermalLevel
    let low = Wire.u8(b, 16)
    lowPowerMode = low != 0
    timeToEmpty = Wire.u64(b, 24)
    timeToFull = Wire.u64(b, 32)
    powerDrawMilliwatts = Wire.u32(b, 40)
    cpuThrottlePercent = Wire.u32(b, 44)
    gpuThrottlePercent = Wire.u32(b, 48)
    updated = Wire.u64(b, 56)
    guard batteryPercent <= 100 || batteryPercent == Self.noBattery, batteryState <= 4,
      externalPower <= 4, low <= 1, cpuThrottlePercent <= 100,
      gpuThrottlePercent <= 100
    else { return nil }
  }
}

public enum WakeLockKind: UInt32, Sendable { case cpu, display, audio, network }

/// Version 1 of a WakeLock's fixed `Object.info` record (PW-084). The
/// reason is inline storage: decoding the record never allocates, and the
/// significant bytes are bounded by the same 64-byte audit contract as
/// `wakeLockAcquire`.
public struct WakeLockInfo: Equatable, Sendable {
  public enum State: UInt32, Sendable { case active, expired, revoked }
  public static let maximumReasonBytes = 64
  public static let byteCount = 96
  public static let topic = ObjectType.wakeLock.rawValue

  public var state: State
  public var kind: WakeLockKind
  /// The kernel object identifier of the process that acquired the lock.
  public var processId: UInt64
  /// The Boot-clock deadline, or zero for a lock without one.
  public var deadline: UInt64
  public private(set) var reasonCount: Int
  private var reasonStorage: InlineArray<64, UInt8>

  /// Decode one canonical wire record. Unknown version-1 states or kinds or
  /// an overlong reason are the record producer's `BadState`, never data to
  /// be partially interpreted. Bytes after the significant reason are unused
  /// record capacity and are deliberately not part of the value.
  public init(wire bytes: UnsafeRawBufferPointer) throws(TesseraError) {
    guard bytes.count >= Self.byteCount else { throw TesseraError(.invalidArgument) }
    guard let state = State(rawValue: Wire.u32(bytes, 0)),
      let kind = WakeLockKind(rawValue: Wire.u32(bytes, 4))
    else { throw TesseraError(.badState) }
    let reasonWord = Wire.u64(bytes, 24)
    guard reasonWord <= UInt64(Self.maximumReasonBytes) else { throw TesseraError(.badState) }
    let count = Int(reasonWord)
    self.state = state
    self.kind = kind
    processId = Wire.u64(bytes, 8)
    deadline = Wire.u64(bytes, 16)
    reasonCount = count
    reasonStorage = InlineArray<64, UInt8>(repeating: 0)
    for index in 0..<count { reasonStorage[index] = bytes[32 + index] }
  }

  /// One significant reason byte.
  public func reasonByte(at index: Int) -> UInt8 {
    precondition(index >= 0 && index < reasonCount)
    return reasonStorage[index]
  }

  /// Run `body` with the significant reason bytes. The buffer is valid only
  /// inside the closure; it is inline storage copied within this value, not
  /// a reference to the kernel's or another record's memory.
  public func withReasonBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
    var copy = reasonStorage
    return try withUnsafeBytes(of: &copy) { raw in
      try body(UnsafeRawBufferPointer(rebasing: raw[..<reasonCount]))
    }
  }

  public static func == (_ left: WakeLockInfo, _ right: WakeLockInfo) -> Bool {
    guard left.state == right.state, left.kind == right.kind,
      left.processId == right.processId, left.deadline == right.deadline,
      left.reasonCount == right.reasonCount
    else { return false }
    for index in 0..<left.reasonCount {
      if left.reasonStorage[index] != right.reasonStorage[index] { return false }
    }
    return true
  }
}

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

  /// The lock's fixed version-1 `Object.info` record, typed as
  /// `WakeLockInfo`. Expiry and revocation are live object state, so the
  /// query enters the kernel rather than reading the acquisition completion;
  /// the handle must carry Inspect. The complete canonical record is decoded
  /// or no value is produced.
  public mutating func wakeLockInfo(_ lock: Handle) throws(TesseraError) -> WakeLockInfo {
    try objectRecord(lock, topic: WakeLockInfo.topic, byteCount: WakeLockInfo.byteCount) {
      (bytes) throws(TesseraError) in
      try WakeLockInfo(wire: bytes)
    }
  }

  /// Asks to be resumed or relaunched at `deadline` (Boottime) ± tolerance.
  public mutating func powerScheduleWake(
    deadline: UInt64, tolerance: UInt64, port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try call(TarwinCall.powerScheduleWake, deadline, tolerance, port.raw, key)
  }
}

// §§11.4/28.4 user crash reports. The train-private container uses the same
// commit-last discipline as panic records but is a separate format. A report is
// never partially committed: either the crash service receives a complete
// identity, fault, register and backtrace record (with an explicit truncation
// bit for frames that did not fit) or the bytes remain invalid.
public enum CrashReportLayout {
  public static let header: UInt64 = 12
  public static let maxBytes: UInt64 = 262_144
  public static let committed: UInt8 = 0xc3
  public static let version: UInt8 = 3
}

/// Architecture-neutral cause class of a user crash report. Ordinary
/// synchronous exceptions use `.exception`; an uncorrectable memory error
/// that ends user mappings uses `.memoryError` and carries the retired
/// physical page in the report's memory-error section.
public enum CrashReportCause: UInt8, Equatable, Sendable {
  case exception = 0
  case memoryError = 1
}

/// The validated shape of one committed crash report.
///
/// A value of this type exists only after the complete container has passed
/// canonical validation: commit marker, version, CRC, required TLV order,
/// cross-field identity lengths, register and frame payload shapes, frame
/// truncation agreement and the absence of trailing bytes. The offsets name
/// payload bytes inside the report, not their five-byte TLV headers. Nothing
/// in the value is a projection of untrusted bytes that were merely assumed
/// to be well formed.
///
/// The validation deliberately carries positions rather than copying payload
/// bytes. Kernel and service consumers can therefore inspect a report in
/// fixed memory, a mapped object or a streaming byte-range reader without an
/// allocation or a second private parser.
public struct CrashReportValidation: Equatable, Sendable {
  /// Total committed byte count, including the twelve-byte container header.
  public let length: UInt64
  /// Process KOID the crashing thread belonged to.
  public let process: UInt64
  /// KOID of the crashing thread.
  public let thread: UInt64
  /// The complete 32-bit LibTessera crash reason/runtime code.
  public let runtimeCode: UInt32
  /// Architecture-neutral cause class of the crash.
  public let cause: CrashReportCause
  /// Faulting address reported by the exception path.
  public let faultAddress: UInt64
  /// Physical base of the page retired for a `.memoryError` crash, or zero
  /// for every other cause. The canonical format rejects the contradictory
  /// combinations rather than letting a zero page masquerade as memory-error
  /// evidence or a nonzero page attach to an ordinary exception.
  public let retiredMemoryPage: UInt64
  /// Signing-source byte of the crashed image, as defined by LibTessera.
  public let signingSource: UInt8
  /// Whether the process was running in developer mode.
  public let developerMode: Bool
  /// Whether the capacity forced the frame chain to be truncated.
  public let truncated: Bool
  /// Payload offset of the application identifier.
  public let applicationOffset: UInt64
  /// Byte count of the application identifier.
  public let applicationBytes: UInt64
  /// Payload offset of the developer-team identifier, or zero length when
  /// the process had none.
  public let teamOffset: UInt64
  /// Byte count of the developer-team identifier.
  public let teamBytes: UInt64
  /// Payload offset of the architecture register bytes.
  public let registerOffset: UInt64
  /// Byte count of the architecture register payload.
  public let registerBytes: UInt64
  /// Offset of the first stored eight-byte little-endian frame PC.
  public let frameOffset: UInt64
  /// Number of frames the exception walker found before truncation.
  public let frameCount: UInt64
  /// Number of complete frame PCs stored in the report.
  public let storedFrameCount: UInt64
}

/// Read one application-identifier byte from a validated report. Nil means
/// the offset is outside the identifier; callers therefore cannot confuse
/// padding or the following section with identity evidence.
public func crashReportApplicationByte(
  _ validation: CrashReportValidation, _ offset: UInt64, _ get: (UInt64) -> UInt8
) -> UInt8? {
  guard offset < validation.applicationBytes else { return nil }
  return get(validation.applicationOffset + offset)
}

/// Read one developer-team identifier byte from a validated report. Nil
/// means the offset is outside the identifier; a zero-length team correctly
/// produces nil at every offset.
public func crashReportTeamByte(
  _ validation: CrashReportValidation, _ offset: UInt64, _ get: (UInt64) -> UInt8
) -> UInt8? {
  guard offset < validation.teamBytes else { return nil }
  return get(validation.teamOffset + offset)
}

/// Read one byte of the captured architecture register set. The byte order
/// and register layout are the architecture composition's; this container
/// preserves them unchanged.
public func crashReportRegisterByte(
  _ validation: CrashReportValidation, _ offset: UInt64, _ get: (UInt64) -> UInt8
) -> UInt8? {
  guard offset < validation.registerBytes else { return nil }
  return get(validation.registerOffset + offset)
}

/// Read one stored frame PC. `index` is zero-based in capture order: the
/// first frame is the frame closest to the fault. Nil means the frame was
/// not stored, whether because the index is beyond the chain or because the
/// report's explicit truncation bit records that capacity ended the chain.
public func crashReportFrame(
  _ validation: CrashReportValidation, _ index: UInt64, _ get: (UInt64) -> UInt8
) -> UInt64? {
  guard index < validation.storedFrameCount else { return nil }
  return crashInteger(get, validation.frameOffset + index * 8, 8)
}

func littleEndian(_ value: UInt64, _ index: UInt64, _ bytes: UInt64) -> UInt8 {
  if index >= bytes { return 0 }
  return UInt8((value >> (index * 8)) & 255)
}

func crashInteger(_ get: (UInt64) -> UInt8, _ at: UInt64, _ bytes: UInt64) -> UInt64 {
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < bytes {
    value |= UInt64(get(at + index)) << (index * 8)
    index += 1
  }
  return value
}

func crashTLVLength(_ length: UInt64, _ at: UInt64, _ get: (UInt64) -> UInt8) -> UInt64? {
  if at > length || length - at < 5 { return nil }
  let declared = crashInteger(get, at + 1, 4)
  return declared <= length - at - 5 ? declared : nil
}

public struct CrashReportWriter {
  public let capacity: UInt64
  public internal(set) var cursor: UInt64 = 0
  public internal(set) var crc: UInt32 = 0xffff_ffff
  public internal(set) var sealed: Bool = false

  public init(capacity: UInt64) { self.capacity = capacity }

  public mutating func begin(_ put: (UInt64, UInt8) -> Void, _ persist: () -> Void) -> Bool {
    let limit = min(capacity, CrashReportLayout.maxBytes)
    if limit < CrashReportLayout.header { return false }
    put(0, 0)
    persist()
    put(1, CrashReportLayout.version)
    put(2, 0)
    put(3, 0)
    cursor = CrashReportLayout.header
    crc = 0xffff_ffff
    sealed = false
    return true
  }

  private mutating func byte(_ data: UInt8, _ put: (UInt64, UInt8) -> Void) {
    put(cursor, data)
    crc = crcByte(crc, data)
    cursor += 1
  }

  public mutating func section(
    _ kind: UInt8, _ length: UInt64, _ get: (UInt64) -> UInt8,
    _ put: (UInt64, UInt8) -> Void
  ) -> Bool {
    let limit = min(capacity, CrashReportLayout.maxBytes)
    if sealed || cursor < CrashReportLayout.header || cursor > limit || limit - cursor < 5
      || length > limit - cursor - 5 || kind == 0
    {
      return false
    }
    byte(kind, put)
    var i: UInt64 = 0
    while i < 4 {
      byte(littleEndian(length, i, 4), put)
      i += 1
    }
    i = 0
    while i < length {
      byte(get(i), put)
      i += 1
    }
    return true
  }

  public mutating func commit(_ put: (UInt64, UInt8) -> Void, _ persist: () -> Void) -> Bool {
    if cursor <= CrashReportLayout.header || sealed { return false }
    let digest = UInt64(crc ^ 0xffff_ffff)
    var i: UInt64 = 0
    while i < 4 {
      put(4 + i, littleEndian(cursor, i, 4))
      put(8 + i, littleEndian(digest, i, 4))
      i += 1
    }
    persist()
    put(0, CrashReportLayout.committed)
    persist()
    sealed = true
    return true
  }
}

public protocol CrashSnapshot {
  var process: UInt64 { get }
  var thread: UInt64 { get }
  var runtimeCode: UInt32 { get }
  /// Cause class of the crash. Ordinary exception paths use `.exception`;
  /// the §18.5 uncorrectable user-memory-error path uses `.memoryError`.
  var crashCause: CrashReportCause { get }
  var faultAddress: UInt64 { get }
  /// Physical base of the retired page when `crashCause` is `.memoryError`.
  /// It must be zero for `.exception` and nonzero for `.memoryError`; the
  /// capture input is invalid otherwise because either shape would lose the
  /// cause/page relationship §18.5 requires.
  var retiredMemoryPage: UInt64 { get }
  var signingSource: UInt8 { get }
  var developerMode: UInt8 { get }
  var applicationIdentifierBytes: UInt16 { get }
  var developerTeamBytes: UInt16 { get }
  func applicationIdentifierByte(_ offset: UInt16) -> UInt8
  func developerTeamByte(_ offset: UInt16) -> UInt8
  var registerBytes: UInt32 { get }
  func registerByte(_ offset: UInt32) -> UInt8
  var frameCount: UInt16 { get }
  func frame(_ index: UInt16) -> UInt64
}

// Header payload: the 32-bit LibTessera fault reason/runtime code, signing
// source, developer mode, truncation flag, crash-cause class, process, thread,
// fault address and the two identity lengths. Every integer is little endian.
// TLVs: 1 header, 2 application identifier, 3 team, 4 register bytes, 5 frame
// count plus stored PCs and, only for a memory-error crash, 6 retired physical
// page. The fixed header remains 40 bytes so existing section offsets are not
// cause-dependent.
public func captureCrashReport(
  _ snapshot: some CrashSnapshot, capacity: UInt64,
  put: (UInt64, UInt8) -> Void, persist: () -> Void
) -> Bool {
  let limit = min(capacity, CrashReportLayout.maxBytes)
  guard let facts = crashSnapshotFacts(snapshot) else { return false }
  let application = facts.application
  let team = facts.team
  let registers = facts.registers
  let frames = facts.frames
  let memoryErrorBytes: UInt64 = snapshot.crashCause == .memoryError ? 5 + 8 : 0
  let fixed = CrashReportLayout.header + 5 + 40 + 5 + application + 5 + team + 5 + registers
    + 5 + 4 + memoryErrorBytes
  if fixed > limit { return false }
  let storedFrames = min(frames, (limit - fixed) / 8)
  let truncated = storedFrames != frames

  var writer = CrashReportWriter(capacity: limit)
  if !writer.begin(put, persist) { return false }
  let headerLength: UInt64 = 40
  if !writer.section(
    1, headerLength,
    { i in
      if i < 4 { return littleEndian(UInt64(snapshot.runtimeCode), i, 4) }
      if i == 4 { return snapshot.signingSource }
      if i == 5 { return snapshot.developerMode }
      if i == 6 { return truncated ? 1 : 0 }
      if i == 7 { return snapshot.crashCause.rawValue }
      if i < 16 { return littleEndian(snapshot.process, i - 8, 8) }
      if i < 24 { return littleEndian(snapshot.thread, i - 16, 8) }
      if i < 32 { return littleEndian(snapshot.faultAddress, i - 24, 8) }
      if i < 34 { return littleEndian(UInt64(snapshot.applicationIdentifierBytes), i - 32, 2) }
      if i < 36 { return littleEndian(UInt64(snapshot.developerTeamBytes), i - 34, 2) }
      return 0
    }, put)
  {
    return false
  }
  if !writer.section(2, application, { snapshot.applicationIdentifierByte(UInt16($0)) }, put)
    || !writer.section(3, team, { snapshot.developerTeamByte(UInt16($0)) }, put)
    || !writer.section(4, registers, { snapshot.registerByte(UInt32($0)) }, put)
  {
    return false
  }
  let framePayload = 4 + storedFrames * 8
  if !writer.section(
    5, framePayload,
    { i in
      if i < 2 { return littleEndian(frames, i, 2) }
      if i < 4 { return littleEndian(storedFrames, i - 2, 2) }
      let at = i - 4
      return littleEndian(UInt64(snapshot.frame(UInt16(at / 8))), at % 8, 8)
    }, put)
  {
    return false
  }
  if snapshot.crashCause == .memoryError,
    !writer.section(
      6, 8, { littleEndian(snapshot.retiredMemoryPage, $0, 8) }, put)
  {
    return false
  }
  return writer.commit(put, persist)
}

/// Validate one committed crash report and return its exact decoded shape.
///
/// `capacity` is the byte range the caller may read and `get` reads one byte
/// in that range. Validation is deliberately whole-report: commit marker,
/// container version, length, CRC, required TLV order, fixed-header identity
/// lengths, register payload and frame counts, truncation agreement and the
/// absence of trailing bytes must all agree before any field is returned. A
/// malformed report yields nil rather than a partial process, register or
/// backtrace fact. The byte accessor is never asked outside the committed
/// length declared by the header.
///
/// This is the only crash-report parser a consumer needs. Archival,
/// rendering and service hand-off code must derive fields through the
/// returned validation and its accessors rather than reimplementing offsets
/// beside the format owner.
public func validateCrashReport(
  _ capacity: UInt64, _ get: (UInt64) -> UInt8
) -> CrashReportValidation? {
  if capacity < CrashReportLayout.header || get(0) != CrashReportLayout.committed
    || get(1) != CrashReportLayout.version
    || get(2) != 0 || get(3) != 0
  {
    return nil
  }
  var length: UInt64 = 0
  var expected: UInt64 = 0
  var i: UInt64 = 0
  while i < 4 {
    length |= UInt64(get(4 + i)) << (i * 8)
    expected |= UInt64(get(8 + i)) << (i * 8)
    i += 1
  }
  if length <= CrashReportLayout.header || length > capacity
    || length > CrashReportLayout.maxBytes
  {
    return nil
  }
  var crc: UInt32 = 0xffff_ffff
  i = CrashReportLayout.header
  while i < length {
    crc = crcByte(crc, get(i))
    i += 1
  }
  if UInt64(crc ^ 0xffff_ffff) != expected { return nil }
  // Canonical reports are not merely a set of TLVs: every required section is
  // in capture order, with the identity lengths in the fixed header defining
  // the following section lengths exactly.
  i = CrashReportLayout.header
  guard let fixedLength = crashTLVLength(length, i, get),
    get(i) == 1 && fixedLength == 40
  else { return nil }
  let fixed = i + 5
  let developerMode = get(fixed + 5)
  let truncated = get(fixed + 6)
  guard let cause = CrashReportCause(rawValue: get(fixed + 7)),
    developerMode <= 1, truncated <= 1,
    crashInteger(get, fixed + 36, 4) == 0
  else { return nil }
  let process = crashInteger(get, fixed + 8, 8)
  let thread = crashInteger(get, fixed + 16, 8)
  let application = crashInteger(get, fixed + 32, 2)
  let team = crashInteger(get, fixed + 34, 2)
  if process == 0 || thread == 0 || application == 0 || application > 128 || team > 128 {
    return nil
  }
  i += 45

  guard let applicationLength = crashTLVLength(length, i, get),
    get(i) == 2 && applicationLength == application
  else { return nil }
  let applicationOffset = i + 5
  i += 5 + applicationLength
  guard let teamLength = crashTLVLength(length, i, get),
    get(i) == 3 && teamLength == team
  else { return nil }
  let teamOffset = i + 5
  i += 5 + teamLength
  guard let registerLength = crashTLVLength(length, i, get),
    get(i) == 4 && registerLength != 0 && registerLength <= 4096
  else { return nil }
  let registerOffset = i + 5
  i += 5 + registerLength

  guard let frameLength = crashTLVLength(length, i, get),
    get(i) == 5 && frameLength >= 4 && (frameLength - 4) % 8 == 0
  else { return nil }
  let framePayload = i + 5
  let frames = crashInteger(get, framePayload, 2)
  let storedFrames = crashInteger(get, framePayload + 2, 2)
  if frames > 256 || storedFrames > frames || storedFrames != (frameLength - 4) / 8
    || (truncated == 0) != (storedFrames == frames)
  {
    return nil
  }
  i += 5 + frameLength
  var retiredMemoryPage: UInt64 = 0
  if cause == .memoryError {
    guard let memoryErrorLength = crashTLVLength(length, i, get),
      get(i) == 6 && memoryErrorLength == 8
    else { return nil }
    retiredMemoryPage = crashInteger(get, i + 5, 8)
    guard retiredMemoryPage != 0 else { return nil }
    i += 5 + memoryErrorLength
  }
  guard i == length else { return nil }
  return CrashReportValidation(
    length: length, process: process, thread: thread,
    runtimeCode: UInt32(truncatingIfNeeded: crashInteger(get, fixed, 4)),
    cause: cause,
    faultAddress: crashInteger(get, fixed + 24, 8), retiredMemoryPage: retiredMemoryPage,
    signingSource: get(fixed + 4),
    developerMode: developerMode == 1, truncated: truncated == 1,
    applicationOffset: applicationOffset, applicationBytes: applicationLength,
    teamOffset: teamOffset, teamBytes: teamLength,
    registerOffset: registerOffset, registerBytes: registerLength,
    frameOffset: framePayload + 4, frameCount: frames, storedFrameCount: storedFrames)
}

/// Validate a crash report and return only its committed byte count. This is
/// the compatibility projection of `validateCrashReport` for consumers that
/// need to split concatenated evidence before decoding it; new consumers use
/// the structured validation directly.
public func crashReportSize(_ capacity: UInt64, _ get: (UInt64) -> UInt8) -> UInt64 {
  validateCrashReport(capacity, get)?.length ?? 0
}

// §§11.4/28.4 user crash reports. The train-private container uses the same
// commit-last discipline as panic records but is a separate format. A report is
// never partially committed: either the crash service receives a complete
// identity, fault, register and backtrace record (with an explicit truncation
// bit for frames that did not fit) or the bytes remain invalid.
public enum CrashReportLayout {
  public static let header: UInt64 = 12
  public static let maxBytes: UInt64 = 262_144
  public static let committed: UInt8 = 0xc3
  public static let version: UInt8 = 2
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
  var faultAddress: UInt64 { get }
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
// source, developer mode, truncation flag, process, thread, fault address and
// the two identity lengths. Every integer is little endian. TLVs: 1 header,
// 2 application identifier, 3 team, 4 register bytes, 5 frame count plus stored
// PCs. The fixed header is 40 bytes.
public func captureCrashReport(
  _ snapshot: some CrashSnapshot, capacity: UInt64,
  put: (UInt64, UInt8) -> Void, persist: () -> Void
) -> Bool {
  let limit = min(capacity, CrashReportLayout.maxBytes)
  let application = UInt64(snapshot.applicationIdentifierBytes)
  let team = UInt64(snapshot.developerTeamBytes)
  let registers = UInt64(snapshot.registerBytes)
  let frames = UInt64(snapshot.frameCount)
  if snapshot.process == 0 || snapshot.thread == 0 || snapshot.developerMode > 1
    || application == 0 || application > 128
    || team > 128 || registers == 0 || registers > 4096 || frames > 256
  {
    return false
  }
  let fixed = CrashReportLayout.header + 5 + 40 + 5 + application + 5 + team + 5 + registers
    + 5 + 4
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
      if i < 8 { return 0 }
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
  return writer.commit(put, persist)
}

public func crashReportSize(_ capacity: UInt64, _ get: (UInt64) -> UInt8) -> UInt64 {
  if capacity < CrashReportLayout.header || get(0) != CrashReportLayout.committed
    || get(1) != CrashReportLayout.version
    || get(2) != 0 || get(3) != 0
  {
    return 0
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
    return 0
  }
  var crc: UInt32 = 0xffff_ffff
  i = CrashReportLayout.header
  while i < length {
    crc = crcByte(crc, get(i))
    i += 1
  }
  if UInt64(crc ^ 0xffff_ffff) != expected { return 0 }
  // Canonical reports are not merely a set of TLVs: every required section is
  // in capture order, with the identity lengths in the fixed header defining
  // the following section lengths exactly.
  i = CrashReportLayout.header
  guard let fixedLength = crashTLVLength(length, i, get),
    get(i) == 1 && fixedLength == 40
  else { return 0 }
  let fixed = i + 5
  let developerMode = get(fixed + 5)
  let truncated = get(fixed + 6)
  if developerMode > 1 || truncated > 1 || get(fixed + 7) != 0
    || crashInteger(get, fixed + 36, 4) != 0
  {
    return 0
  }
  let process = crashInteger(get, fixed + 8, 8)
  let thread = crashInteger(get, fixed + 16, 8)
  let application = crashInteger(get, fixed + 32, 2)
  let team = crashInteger(get, fixed + 34, 2)
  if process == 0 || thread == 0 || application == 0 || application > 128 || team > 128 {
    return 0
  }
  i += 45

  guard let applicationLength = crashTLVLength(length, i, get),
    get(i) == 2 && applicationLength == application
  else { return 0 }
  i += 5 + applicationLength
  guard let teamLength = crashTLVLength(length, i, get),
    get(i) == 3 && teamLength == team
  else { return 0 }
  i += 5 + teamLength
  guard let registerLength = crashTLVLength(length, i, get),
    get(i) == 4 && registerLength != 0 && registerLength <= 4096
  else { return 0 }
  i += 5 + registerLength

  guard let frameLength = crashTLVLength(length, i, get),
    get(i) == 5 && frameLength >= 4 && (frameLength - 4) % 8 == 0
  else { return 0 }
  let framePayload = i + 5
  let frames = crashInteger(get, framePayload, 2)
  let storedFrames = crashInteger(get, framePayload + 2, 2)
  if frames > 256 || storedFrames > frames || storedFrames != (frameLength - 4) / 8
    || (truncated == 0) != (storedFrames == frames)
  {
    return 0
  }
  i += 5 + frameLength
  return i == length ? length : 0
}

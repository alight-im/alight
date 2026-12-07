import TarwinObject

/// Interface version stamped on Tarwin's kernel exception event messages.
/// It is the channel wire-format contract date (YYYYMM), not a number a
/// deployment may tune independently of decoders.
public let exceptionWireInterfaceVersion: UInt32 = 202612

/// FNV-1a ordinal of the qualified event name `TarwinException/offer`, the
/// same derivation channel wire format v1 uses for service ordinals.
// Invariant: the string is compile-time constant UTF-8 and the arithmetic is
// deliberately wrapping, so no input or host state can change the result.
public func exceptionWireOrdinal() -> UInt64 {
  let service = StaticString("TarwinException/offer")
  var hash: UInt64 = 0xcbf2_9ce4_8422_2325
  var index = 0
  while index < service.utf8CodeUnitCount {
    let byte = unsafe service.utf8Start[index]
    hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
    index += 1
  }
  return hash
}

/// One u64 vector inside a decoded exception event. The bytes may begin at any
/// machine alignment because channel payload alignment is a property of the
/// receiver's buffer, not part of wire format v1; every word is therefore
/// decoded with an unaligned little-endian load. The bytes borrow the channel
/// message and are valid only while it is.
@safe
public struct ExceptionWireVector {
  public let bytes: UnsafeRawBufferPointer
  public let count: Int

  /// The vector word at `index`, or nil outside the vector.
  // Invariant: the bounds proof keeps the eight-byte load inside `bytes`.
  public func word(at index: Int) -> UInt64? {
    guard index >= 0, index < count else { return nil }
    return unsafe UInt64(
      littleEndian: bytes.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self))
  }
}

/// The decoded form of one kernel exception event. Its vectors borrow the
/// channel message bytes; they are valid only while those bytes are.
@safe
public struct ExceptionWireMessage {
  public let cause: ExceptionCause
  public let exchange: UInt64
  public let lane: ExceptionDestination
  public let threadKoid: UInt64
  public let processKoid: UInt64
  public let faultingAddress: UInt64
  public let registers: ExceptionWireVector
  public let backtrace: ExceptionWireVector
}

func exceptionCauseCode(_ cause: ExceptionCause) -> UInt32 {
  switch cause {
  case .pageNotMapped: 1
  case .permission: 2
  case .alignment: 3
  case .undefinedInstruction: 4
  case .breakpoint: 5
  case .tirTrap: 6
  case .forwardEdgeIntegrity: 7
  case .returnAddressIntegrity: 8
  case .stackProtector: 9
  case .stackOverflowGuard: 10
  case .tagCheck: 11
  case .pointerAuthentication: 12
  case .controlFlow: 13
  case .shadowStack: 14
  }
}

func exceptionCause(code: UInt32, tirCode: UInt32) -> ExceptionCause? {
  switch code {
  case 1: tirCode == 0 ? .pageNotMapped : nil
  case 2: tirCode == 0 ? .permission : nil
  case 3: tirCode == 0 ? .alignment : nil
  case 4: tirCode == 0 ? .undefinedInstruction : nil
  case 5: tirCode == 0 ? .breakpoint : nil
  case 6: tirCode != 0 ? .tirTrap(code: UInt16(tirCode)) : nil
  case 7: tirCode == 12 ? .forwardEdgeIntegrity : nil
  case 8: tirCode == 13 ? .returnAddressIntegrity : nil
  case 9: tirCode == 14 ? .stackProtector : nil
  case 10: tirCode == 21 ? .stackOverflowGuard : nil
  case 11: tirCode == 32 ? .tagCheck : nil
  case 12: tirCode == 0 ? .pointerAuthentication : nil
  case 13: tirCode == 0 ? .controlFlow : nil
  case 14: tirCode == 13 ? .shadowStack : nil
  default: nil
  }
}

private func laneParts(_ lane: ExceptionDestination) -> (UInt32, UInt64) {
  switch lane {
  case .thread(let koid): (1, koid)
  case .process(let koid): (2, koid)
  case .job(let koid): (3, koid)
  case .systemCrashHandler: (4, 0)
  }
}

private func exceptionLane(kind: UInt32, subject: UInt64) -> ExceptionDestination? {
  switch (kind, subject != 0) {
  case (1, true): .thread(threadKoid: subject)
  case (2, true): .process(processKoid: subject)
  case (3, true): .job(jobKoid: subject)
  case (4, false): .systemCrashHandler
  default: nil
  }
}

@inline(__always)
func put32(_ value: UInt32, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
  unsafe bytes.baseAddress?.storeBytes(
    of: value.littleEndian, toByteOffset: offset, as: UInt32.self)
}

@inline(__always)
func put64(_ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
  unsafe bytes.baseAddress?.storeBytes(
    of: value.littleEndian, toByteOffset: offset, as: UInt64.self)
}

@inline(__always)
func load32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  unsafe UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
}

@inline(__always)
func load64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  unsafe UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
}

/// Exact serialized length of an exception event with these vector lengths,
/// or nil when it cannot fit the §16.1 maximum channel message. The 88 bytes
/// before vector elements are the 24-byte channel header, four scalar payload
/// slots, four scalar payload words and the two vector count words; vectors of
/// u64 need no further padding in wire format v1.
public func exceptionWireByteCount(registers: Int, backtrace: Int) -> Int? {
  let (registerBytes, registerOverflow) = registers.multipliedReportingOverflow(by: 8)
  let (backtraceBytes, backtraceOverflow) = backtrace.multipliedReportingOverflow(by: 8)
  let (vectors, vectorOverflow) = registerBytes.addingReportingOverflow(backtraceBytes)
  let (total, totalOverflow) = vectors.addingReportingOverflow(88)
  guard !registerOverflow, !backtraceOverflow, !vectorOverflow, !totalOverflow,
    total <= 65_536
  else { return nil }
  return total
}

/// Encode `message` as the kernel's canonical exception event on
/// `lane` (Tarwin §11.4). `exchange` is carried in the channel transaction
/// word; it is the same never-reused serial the handler passes to
/// `Debug.answerException`, so duplicating it in the body would create a
/// second spelling that could disagree with the first. `out` receives exactly
/// the returned byte count. Nil means zero exchange, a zero or subjectless
/// lane koid, a malformed TIR trap code, or insufficient output storage.
///
/// The body is channel wire format v1: four u32 scalar slots (cause, lane,
/// TIR runtime code, reserved zero), then thread/process/fault/lane-subject
/// words and vectors of register and frame-pointer return PCs. A TIR code of
/// zero means absent. The encoding performs one bounded pass and allocates
/// nothing.
// Invariant: every store is preceded by the total-size guard, and each offset
// is a constant or derived from counts that were included in that guard. The
// input message owns or pins its register/backtrace storage for the call.
public func encodeExceptionMessage(
  _ message: borrowing ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
  into out: UnsafeMutableRawBufferPointer
) -> Int? {
  guard exchange != 0, message.threadKoid != 0, message.processKoid != 0,
    !(unsafe message.registers).isEmpty,
    let count = exceptionWireByteCount(
      registers: (unsafe message.registers).count, backtrace: (unsafe message.backtrace).count),
    out.count >= count, unsafe out.baseAddress != nil
  else { return nil }
  let (laneKind, laneSubject) = laneParts(lane)
  let tirCode = UInt32(message.tirRuntimeCode ?? 0)
  if case .tirTrap(let code) = message.cause, code == 0 { return nil }
  guard laneKind != 4 ? laneSubject != 0 : laneSubject == 0 else { return nil }

  unsafe put64(exchange, into: out, at: 0)
  unsafe put64(exceptionWireOrdinal(), into: out, at: 8)
  unsafe put32(1 << 2, into: out, at: 16)
  unsafe put32(exceptionWireInterfaceVersion, into: out, at: 20)
  unsafe put32(exceptionCauseCode(message.cause), into: out, at: 24)
  unsafe put32(laneKind, into: out, at: 28)
  unsafe put32(tirCode, into: out, at: 32)
  unsafe put32(0, into: out, at: 36)
  unsafe put64(message.threadKoid, into: out, at: 40)
  unsafe put64(message.processKoid, into: out, at: 48)
  unsafe put64(message.faultingAddress, into: out, at: 56)
  unsafe put64(laneSubject, into: out, at: 64)
  unsafe put64(UInt64(message.registers.count), into: out, at: 72)
  var offset = 80
  var registerIndex = 0
  while registerIndex < (unsafe message.registers).count {
    unsafe put64(message.registers[registerIndex], into: out, at: offset)
    registerIndex += 1
    offset += 8
  }
  unsafe put64(UInt64(message.backtrace.count), into: out, at: offset)
  offset += 8
  var frameIndex = 0
  while frameIndex < (unsafe message.backtrace).count {
    unsafe put64(message.backtrace[frameIndex], into: out, at: offset)
    frameIndex += 1
    offset += 8
  }
  return offset
}

/// Decode and validate one canonical kernel exception event. Validation is
/// exact rather than forgiving: header ordinal, event flag and interface
/// version must match, the reserved scalar must be zero, cause and TIR-code
/// combinations must be the one spelling of a known `ExceptionCause`, vector
/// counts must end exactly at the message end, and lane subjects must agree
/// with the lane kind. No bytes outside `bytes` are read.
///
/// The result borrows `bytes` for its register and backtrace vectors. It is a
/// transport representation only: before routing, copy the vectors into the
/// faulting thread's pinned exception storage or otherwise prove they remain
/// pinned for the exchange's lifetime.
// Invariant: `offset` never advances past `bytes.count` because every read is
// behind an explicit bounds guard. Vector base pointers are formed only after
// both their byte range and the backing buffer were proved.
public func decodeExceptionMessage(
  bytes: UnsafeRawBufferPointer
) -> ExceptionWireMessage? {
  guard bytes.count >= 80, bytes.count <= 65_536, unsafe bytes.baseAddress != nil,
    unsafe load64(bytes, at: 0) != 0,
    unsafe load64(bytes, at: 8) == exceptionWireOrdinal(),
    unsafe load32(bytes, at: 16) == 1 << 2,
    unsafe load32(bytes, at: 20) == exceptionWireInterfaceVersion,
    unsafe load32(bytes, at: 36) == 0
  else { return nil }
  let tirCode = unsafe load32(bytes, at: 32)
  guard tirCode <= UInt32(UInt16.max),
    let cause = exceptionCause(code: unsafe load32(bytes, at: 24), tirCode: tirCode),
    let lane = exceptionLane(kind: unsafe load32(bytes, at: 28), subject: unsafe load64(bytes, at: 64))
  else { return nil }

  let registerCount64 = unsafe load64(bytes, at: 72)
  guard registerCount64 <= UInt64((bytes.count - 80) / 8), registerCount64 != 0
  else { return nil }
  let registerCount = Int(registerCount64)
  let registerEnd = 80 + registerCount * 8
  guard registerEnd + 8 <= bytes.count else { return nil }
  let backtraceCount64 = unsafe load64(bytes, at: registerEnd)
  guard backtraceCount64 <= UInt64((bytes.count - registerEnd - 8) / 8) else { return nil }
  let backtraceCount = Int(backtraceCount64)
  let backtraceStart = registerEnd + 8
  let end = backtraceStart + backtraceCount * 8
  guard end == bytes.count else { return nil }

  let base = bytes.baseAddress!
  return unsafe ExceptionWireMessage(
    cause: cause, exchange: unsafe load64(bytes, at: 0), lane: lane,
    threadKoid: unsafe load64(bytes, at: 40), processKoid: unsafe load64(bytes, at: 48),
    faultingAddress: unsafe load64(bytes, at: 56),
    registers: ExceptionWireVector(
      bytes: unsafe UnsafeRawBufferPointer(start: base + 80, count: registerCount * 8),
      count: registerCount),
    backtrace: ExceptionWireVector(
      bytes: unsafe UnsafeRawBufferPointer(start: base + backtraceStart, count: backtraceCount * 8),
      count: backtraceCount))
}

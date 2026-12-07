/// Canonical version-one wire encoding of one complete section-11.4 exception
/// message. The routing walk lends pinned trap storage to exception lanes
/// inside the kernel, but a lane is a channel endpoint whose owner lives in
/// another process: the bytes that cross that channel are a contract, not an
/// implementation detail. This codec owns that contract. It composes the
/// canonical register-snapshot record rather than restating a second register
/// order, so the message can never disagree with the diagnostic register
/// authority a crash consumer already parses.
///
/// The message is fixed-cost kernel evidence. Its largest complete encoding
/// is bounded by construction: a 32-byte header, one exact register snapshot
/// of at most 40 words and at most ``maximumFrameCount`` frame-pointer
/// backtrace frames, 896 bytes in total on every ISA. Version-one readers
/// validate reserved bytes, kind domain, runtime-code consistency and exact
/// total length before accepting any field, because only a later wire version
/// may give those bits meaning and a prefix of exception evidence is not an
/// exception message.
///
/// Byte layout, all little-endian with no implicit padding:
///
/// | Offset | Size | Field |
/// | --- | --- | --- |
/// | 0 | u32 | magic `"TEXM"` |
/// | 4 | u32 | version, exactly 1 |
/// | 8 | u32 | fault kind, the ``SynchronousFaultKind`` wire domain |
/// | 12 | u32 | TIR runtime code, zero when the kind carries none |
/// | 16 | u64 | faulting address |
/// | 24 | u32 | backtrace frame count |
/// | 28 | u32 | reserved zero |
/// | 32 | variable | one exact ``ExceptionRegisterSnapshotWire`` record |
/// | … | u64 each | backtrace frames, interrupted program counter first |
public enum ExceptionMessageWire {
  public static let magic: UInt32 = 0x5445_584D // "TEXM"
  public static let version: UInt32 = 1
  public static let headerByteCount = 32

  /// Largest backtrace a version-one message may carry. Capture remains
  /// caller-bounded at the frame-pointer walk; this bound is the wire
  /// contract that keeps one message fixed-cost for the kernel and exact for
  /// the receiving lane: 64 frames is 512 bytes, deep enough that a
  /// truncation terminator of the capture itself is the evidence a consumer
  /// needs rather than a longer prefix.
  public static let maximumFrameCount = 64

  /// Largest complete version-one message on any Tarwin ISA.
  public static let maximumByteCount = headerByteCount
    + ExceptionRegisterSnapshotWire.byteCount(for: .aarch64)
    + maximumFrameCount * 8

  /// Wire numbers of the synchronous fault kinds. The domain is closed and
  /// stable: new kinds append rather than renumber because crash consumers
  /// persist these values in reports.
  public static func kindNumber(of kind: SynchronousFaultKind) -> UInt32 {
    switch kind {
    case .unmappedPage: 1
    case .permission: 2
    case .alignment: 3
    case .undefinedInstruction: 4
    case .breakpoint: 5
    case .tirTrap: 6
    case .pointerAuthentication: 7
    case .controlFlow: 8
    case .forwardEdgeIntegrity: 9
    case .returnAddressIntegrity: 10
    case .stackProtector: 11
    case .stackOverflowGuard: 12
    case .tagCheck: 13
    case .shadowStack: 14
    }
  }

  /// Whether `code` is exactly the runtime-code evidence `kind` carries on
  /// the wire. Kinds with a fixed TIR runtime code restate it exactly; a TIR
  /// trap carries its nonzero trap-table code; every other kind carries zero.
  public static func runtimeCodeEvidence(_ kind: SynchronousFaultKind, code: UInt32) -> Bool {
    switch kind {
    case .tirTrap(let trapCode):
      code != 0 && code == UInt32(trapCode)
    case .forwardEdgeIntegrity, .returnAddressIntegrity, .stackProtector,
      .stackOverflowGuard, .tagCheck, .shadowStack:
      code != 0 && kind.runtimeCode == code
    case .unmappedPage, .permission, .alignment, .undefinedInstruction, .breakpoint,
      .pointerAuthentication, .controlFlow:
      code == 0
    }
  }

  private static func loadUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
      | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
  }

  private static func loadUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 {
      value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
    }
    return value
  }

  private static func storeUInt32(_ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int) {
    output[offset] = UInt8(truncatingIfNeeded: value)
    output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func storeUInt64(_ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int) {
    for index in 0..<8 {
      output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
  }

  /// Exact byte count of one message whose snapshot belongs to `isa` and
  /// whose backtrace holds `frameCount` frames.
  public static func byteCount(for isa: TaskISA, frameCount: Int) -> Int {
    headerByteCount + ExceptionRegisterSnapshotWire.byteCount(for: isa) + frameCount * 8
  }

  /// Write one complete canonical message. Validation is total before byte
  /// one is written: the output must hold the whole message, the frame count
  /// must fit the wire bound, the runtime code must be exactly the evidence
  /// the kind carries and the snapshot must be canonical for its ISA. A
  /// refused write leaves the output untouched because a partially written
  /// exception message must never be mistaken for deliverable evidence.
  @discardableResult
  public static func write(
    kind: SynchronousFaultKind,
    faultingAddress: UInt64,
    snapshot: ExceptionRegisterSnapshot,
    backtrace: UnsafeBufferPointer<UInt64>,
    into output: UnsafeMutableRawBufferPointer
  ) -> ExceptionMessageWireWriteOutcome {
    guard backtrace.count <= maximumFrameCount else {
      return .refused(.tooManyFrames(count: backtrace.count, maximum: maximumFrameCount))
    }
    let runtimeCode = kind.runtimeCode ?? 0
    guard runtimeCodeEvidence(kind, code: runtimeCode) else {
      return .refused(.inconsistentRuntimeCode)
    }
    let required = byteCount(for: snapshot.isa, frameCount: backtrace.count)
    guard output.count >= required else {
      return .refused(.outputTooSmall(required: required, actual: output.count))
    }
    storeUInt32(magic, into: output, at: 0)
    storeUInt32(version, into: output, at: 4)
    storeUInt32(kindNumber(of: kind), into: output, at: 8)
    storeUInt32(runtimeCode, into: output, at: 12)
    storeUInt64(faultingAddress, into: output, at: 16)
    storeUInt32(UInt32(backtrace.count), into: output, at: 24)
    storeUInt32(0, into: output, at: 28)
    let snapshotRegion = UnsafeMutableRawBufferPointer(
      rebasing: output[headerByteCount..<output.count])
    guard case .written(let snapshotBytes) = ExceptionRegisterSnapshotWire.write(
      snapshot, into: snapshotRegion)
    else {
      return .refused(.invalidSnapshot)
    }
    for index in 0..<backtrace.count {
      storeUInt64(backtrace[index], into: output, at: headerByteCount + snapshotBytes + index * 8)
    }
    return .written(byteCount: required)
  }

  /// Parse one complete canonical message into owned fixed storage. Every
  /// structural fact is validated before the value exists: magic, version,
  /// reserved bytes, kind domain, exact runtime-code evidence for the kind,
  /// the embedded snapshot's own canonical validation and an exact total
  /// length consistent with both the snapshot header and the frame count.
  /// Overflow in any length arithmetic is malformed input, never a wrapped
  /// accept.
  public static func parse(
    _ bytes: UnsafeRawBufferPointer
  ) -> ExceptionMessageWireAssessment {
    guard bytes.count >= headerByteCount else { return .refused(.shortInput) }
    guard loadUInt32(bytes, at: 0) == magic else { return .refused(.badMagic) }
    let wireVersion = loadUInt32(bytes, at: 4)
    guard wireVersion == version else { return .refused(.unsupportedVersion(wireVersion)) }
    guard loadUInt32(bytes, at: 28) == 0 else { return .refused(.nonzeroReserved) }
    let kindNumber = loadUInt32(bytes, at: 8)
    let kind: SynchronousFaultKind
    let runtimeCode = loadUInt32(bytes, at: 12)
    switch kindNumber {
    case 1: kind = .unmappedPage
    case 2: kind = .permission
    case 3: kind = .alignment
    case 4: kind = .undefinedInstruction
    case 5: kind = .breakpoint
    case 6:
      guard runtimeCode != 0, runtimeCode <= UInt32(UInt16.max) else {
        return .refused(.inconsistentRuntimeCode)
      }
      kind = .tirTrap(code: UInt16(runtimeCode))
    case 7: kind = .pointerAuthentication
    case 8: kind = .controlFlow
    case 9: kind = .forwardEdgeIntegrity
    case 10: kind = .returnAddressIntegrity
    case 11: kind = .stackProtector
    case 12: kind = .stackOverflowGuard
    case 13: kind = .tagCheck
    case 14: kind = .shadowStack
    default: return .refused(.unknownKind(kindNumber))
    }
    guard runtimeCodeEvidence(kind, code: runtimeCode) else {
      return .refused(.inconsistentRuntimeCode)
    }
    let frameCount = loadUInt32(bytes, at: 24)
    guard frameCount <= UInt32(maximumFrameCount) else {
      return .refused(.tooManyFrames(count: Int(frameCount), maximum: maximumFrameCount))
    }
    // The embedded snapshot record is the only authority on its own length:
    // read its fixed header first, then prove the message ends exactly after
    // the snapshot and the frames it declares.
    guard bytes.count >= headerByteCount + ExceptionRegisterSnapshotWire.headerByteCount else {
      return .refused(.shortInput)
    }
    let snapshotHeader = UnsafeRawBufferPointer(
      rebasing: bytes[headerByteCount..<bytes.count])
    guard loadUInt32(snapshotHeader, at: 0) == ExceptionRegisterSnapshotWire.magic else {
      return .refused(.invalidSnapshot)
    }
    guard let isa = TaskISA(rawValue: snapshotHeader[8]) else {
      return .refused(.invalidSnapshot)
    }
    let snapshotBytes = ExceptionRegisterSnapshotWire.byteCount(for: isa)
    let framesBytes = Int(frameCount) * 8
    guard headerByteCount <= Int.max - snapshotBytes,
      headerByteCount + snapshotBytes <= Int.max - framesBytes
    else { return .refused(.inexactByteCount(expected: 0, actual: bytes.count)) }
    let expectedBytes = headerByteCount + snapshotBytes + framesBytes
    guard bytes.count == expectedBytes else {
      return .refused(.inexactByteCount(expected: expectedBytes, actual: bytes.count))
    }
    let snapshotRegion = UnsafeRawBufferPointer(
      rebasing: bytes[headerByteCount..<(headerByteCount + snapshotBytes)])
    guard case .valid(let snapshot) = ExceptionRegisterSnapshotWire.parse(snapshotRegion) else {
      return .refused(.invalidSnapshot)
    }
    var frames = InlineArray<64, UInt64>(repeating: 0)
    for index in 0..<Int(frameCount) {
      frames[index] = loadUInt64(bytes, at: headerByteCount + snapshotBytes + index * 8)
    }
    return .valid(ExceptionMessageWireValue(
      kind: kind,
      runtimeCode: runtimeCode,
      faultingAddress: loadUInt64(bytes, at: 16),
      snapshot: snapshot,
      backtraceFrames: frames,
      frameCount: Int(frameCount)))
  }
}

/// One owned, validated exception message decoded from the wire. Backtrace
/// storage is fixed inline storage like the register snapshot; frames past
/// `frameCount` are zero and meaningless, matching the snapshot's unused-word
/// rule so equality cannot observe unspecified bytes.
public struct ExceptionMessageWireValue: Equatable, Sendable {
  public let kind: SynchronousFaultKind
  /// The exact runtime-code evidence of the kind: zero when the kind carries
  /// no TIR runtime code, never a second authority beside the kind itself.
  public let runtimeCode: UInt32
  public let faultingAddress: UInt64
  public let snapshot: ExceptionRegisterSnapshot
  private var backtraceFrames: InlineArray<64, UInt64>
  public let frameCount: Int

  init(
    kind: SynchronousFaultKind,
    runtimeCode: UInt32,
    faultingAddress: UInt64,
    snapshot: ExceptionRegisterSnapshot,
    backtraceFrames: InlineArray<64, UInt64>,
    frameCount: Int
  ) {
    self.kind = kind
    self.runtimeCode = runtimeCode
    self.faultingAddress = faultingAddress
    self.snapshot = snapshot
    self.backtraceFrames = backtraceFrames
    self.frameCount = frameCount
  }

  /// Read one backtrace frame. Element zero is the interrupted program
  /// counter. Out-of-range access is absence rather than a trap because this
  /// type is consumed on crash and exception paths.
  public func frame(at index: Int) -> UInt64? {
    guard index >= 0, index < frameCount else { return nil }
    return backtraceFrames[index]
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.kind == rhs.kind, lhs.runtimeCode == rhs.runtimeCode,
      lhs.faultingAddress == rhs.faultingAddress, lhs.snapshot == rhs.snapshot,
      lhs.frameCount == rhs.frameCount
    else { return false }
    for index in 0..<ExceptionMessageWire.maximumFrameCount
    where lhs.backtraceFrames[index] != rhs.backtraceFrames[index] {
      return false
    }
    return true
  }
}

public enum ExceptionMessageWireWriteOutcome: Equatable, Sendable {
  case written(byteCount: Int)
  case refused(ExceptionMessageWireIssue)
}

public enum ExceptionMessageWireIssue: Equatable, Sendable {
  case outputTooSmall(required: Int, actual: Int)
  case tooManyFrames(count: Int, maximum: Int)
  case inconsistentRuntimeCode
  case invalidSnapshot
  case shortInput
  case badMagic
  case unsupportedVersion(UInt32)
  case nonzeroReserved
  case unknownKind(UInt32)
  case inexactByteCount(expected: Int, actual: Int)
}

public enum ExceptionMessageWireAssessment: Equatable, Sendable {
  case valid(ExceptionMessageWireValue)
  case refused(ExceptionMessageWireIssue)
}

extension ExceptionMessage {
  /// Write this borrowed message as one canonical wire record for `isa`.
  /// The register payload is copied and validated as the exact canonical
  /// snapshot of that ISA before byte one is written; wrong-shape register
  /// evidence is malformed exception evidence, never a truncated wire
  /// message.
  @discardableResult
  public func writeWire(
    isa: TaskISA,
    into output: UnsafeMutableRawBufferPointer
  ) -> ExceptionMessageWireWriteOutcome {
    guard let snapshot = copyRegisters(isa: isa) else {
      return .refused(.invalidSnapshot)
    }
    return ExceptionMessageWire.write(
      kind: kind,
      faultingAddress: faultingAddress,
      snapshot: snapshot,
      backtrace: backtrace,
      into: output)
  }
}

/// Canonical register layout of one synchronous user exception. The layout
/// is architecture-neutral only at the container boundary: `isa` selects one
/// exact word order, and a snapshot with any other count is not section 11.4
/// evidence. The architecture/trap owner still owns the machine frame itself;
/// this contract is the stable diagnostic register set copied out of that
/// frame for exception routing and crash reporting.
///
/// The layouts include the integer and control registers a handler needs to
/// resume or diagnose the thread. Floating-point and vector state is thread
/// machine state owned by the context-switch layer and is deliberately not
/// duplicated into every exception message.
public enum ExceptionRegisterSnapshotShape {
  /// Largest canonical register snapshot on any Tarwin ISA.
  public static let maximumWordCount = 40

  /// Exact word count of the canonical user-exception snapshot for `isa`.
  public static func wordCount(for isa: TaskISA) -> Int {
    switch isa {
    case .aarch64: 40
    case .x64: 27
    case .rv64: 37
    }
  }

  /// Validate only the structural facts this owner can prove. Register
  /// contents are evidence even when the faulting thread damaged them, so
  /// canonicality, privilege and alignment remain architecture/trap-entry
  /// proofs rather than reasons to discard the exception itself.
  public static func validate(isa: TaskISA, words: UnsafeBufferPointer<UInt64>) -> Bool {
    words.count == wordCount(for: isa) && words.baseAddress != nil
  }

  private static func word(_ isa: TaskISA, _ words: UnsafeBufferPointer<UInt64>, _ index: Int) -> UInt64? {
    guard validate(isa: isa, words: words) else { return nil }
    return words[index]
  }

  /// The interrupted program counter in the canonical snapshot.
  public static func interruptedPC(isa: TaskISA, words: UnsafeBufferPointer<UInt64>) -> UInt64? {
    switch isa {
    case .aarch64: word(isa, words, 32)
    case .x64: word(isa, words, 16)
    case .rv64: word(isa, words, 31)
    }
  }

  /// The frame pointer from which section 11.4 backtrace capture starts.
  public static func framePointer(isa: TaskISA, words: UnsafeBufferPointer<UInt64>) -> UInt64? {
    switch isa {
    case .aarch64: word(isa, words, 29) // x29
    case .x64: word(isa, words, 6) // rbp
    case .rv64: word(isa, words, 7) // x8/s0; x1 is word zero
    }
  }

  /// The user thread-pointer value, where the ISA exposes it as thread state.
  /// rv64's tp is an ordinary integer register; aarch64 uses TPIDR_EL0 and
  /// x64 uses FS base, both represented as canonical control words.
  public static func threadPointer(isa: TaskISA, words: UnsafeBufferPointer<UInt64>) -> UInt64? {
    switch isa {
    case .aarch64: word(isa, words, 35)
    case .x64: word(isa, words, 26)
    case .rv64: word(isa, words, 3) // x4/tp; x1 is word zero
    }
  }

  /// The user shadow-stack pointer captured with the exception, where the
  /// architecture exposes it as a distinct control register.
  public static func userShadowStackPointer(
    isa: TaskISA, words: UnsafeBufferPointer<UInt64>
  ) -> UInt64? {
    switch isa {
    case .aarch64: word(isa, words, 38)
    case .x64: word(isa, words, 24)
    case .rv64: word(isa, words, 36)
    }
  }
}

/// An owned copy of one canonical exception register snapshot. Routing may
/// borrow pinned trap storage, but a channel sender or crash-report writer
/// that retains registers beyond the synchronous delivery walk must copy
/// them into this fixed-capacity value. No heap allocation or variable-size
/// backing is involved.
public struct ExceptionRegisterSnapshot: Equatable, Sendable {
  public static let maximumWordCount = ExceptionRegisterSnapshotShape.maximumWordCount

  private var words: InlineArray<40, UInt64>
  public let isa: TaskISA
  public let wordCount: Int

  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.isa == rhs.isa, lhs.wordCount == rhs.wordCount else { return false }
    for index in 0..<maximumWordCount where lhs.words[index] != rhs.words[index] {
      return false
    }
    return true
  }

  /// Copy one validated canonical buffer. Unused words of the fixed inline
  /// storage are zero so equality and wire production cannot observe
  /// unspecified bytes.
  public init?(isa: TaskISA, words source: UnsafeBufferPointer<UInt64>) {
    guard ExceptionRegisterSnapshotShape.validate(isa: isa, words: source) else { return nil }
    self.init(isa: isa, wordCount: source.count) { source[$0] }
  }

  /// Copy canonical words produced one at a time by an already bounded
  /// decoder or architecture frame owner. This initializer is allocation-free:
  /// malformed counts fail before any word is copied and no temporary variable
  ///-sized buffer is needed.
  public init?(isa: TaskISA, wordCount: Int, copyWord: (Int) -> UInt64) {
    guard wordCount == ExceptionRegisterSnapshotShape.wordCount(for: isa) else { return nil }
    var copied = InlineArray<40, UInt64>(repeating: 0)
    for index in 0..<wordCount {
      copied[index] = copyWord(index)
    }
    words = copied
    self.isa = isa
    self.wordCount = wordCount
  }

  /// Read one canonical word. Out-of-range access is absence rather than a
  /// trap because this type is consumed on crash and exception paths.
  public func word(at index: Int) -> UInt64? {
    guard index >= 0, index < wordCount else { return nil }
    return words[index]
  }

  public var interruptedPC: UInt64 {
    switch isa {
    case .aarch64: words[32]
    case .x64: words[16]
    case .rv64: words[31]
    }
  }

  public var framePointer: UInt64 {
    switch isa {
    case .aarch64: words[29]
    case .x64: words[6]
    case .rv64: words[7]
    }
  }

  public var threadPointer: UInt64 {
    switch isa {
    case .aarch64: words[35]
    case .x64: words[26]
    case .rv64: words[3]
    }
  }

  public var userShadowStackPointer: UInt64 {
    switch isa {
    case .aarch64: words[38]
    case .x64: words[24]
    case .rv64: words[36]
    }
  }
}

extension ExceptionMessage {
  /// Copy this message's borrowed register payload into owned fixed storage
  /// for the exact ISA the trap or execution owner proved. A wrong shape is
  /// malformed evidence, not a partially copied register set.
  public func copyRegisters(isa: TaskISA) -> ExceptionRegisterSnapshot? {
    ExceptionRegisterSnapshot(isa: isa, words: registers)
  }
}

public enum ExceptionRegisterSnapshotWireWriteOutcome: Equatable, Sendable {
  case written(byteCount: Int)
  case outputTooSmall(required: Int, actual: Int)
}

public enum ExceptionRegisterSnapshotWireIssue: Equatable, Sendable {
  case shortInput
  case badMagic
  case unsupportedVersion(UInt32)
  case unknownISA(UInt8)
  case wordCountMismatch(expected: UInt32, actual: UInt32)
  case inexactByteCount(expected: Int, actual: Int)
  case nonzeroReserved
}

public enum ExceptionRegisterSnapshotWireAssessment: Equatable, Sendable {
  case valid(ExceptionRegisterSnapshot)
  case refused(ExceptionRegisterSnapshotWireIssue)
}

/// Canonical little-endian byte encoding of an owned exception register
/// snapshot. Exception channels may choose their larger message framing, but
/// they must not invent a different per-architecture register order. The wire
/// header is sixteen bytes: magic, version, ISA byte, three reserved zero
/// bytes and the exact word count. All register words follow in canonical
/// order with no padding.
public enum ExceptionRegisterSnapshotWire {
  public static let magic: UInt32 = 0x4558_5253 // "EXRS"
  public static let version: UInt32 = 1
  public static let headerByteCount = 16

  public static func byteCount(for isa: TaskISA) -> Int {
    headerByteCount + ExceptionRegisterSnapshotShape.wordCount(for: isa) * 8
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

  /// Write one complete canonical record. Undersized output is left
  /// untouched: a prefix of register evidence is not a complete exception
  /// snapshot and must never be treated as one.
  public static func write(
    _ snapshot: ExceptionRegisterSnapshot,
    into output: UnsafeMutableRawBufferPointer
  ) -> ExceptionRegisterSnapshotWireWriteOutcome {
    let required = byteCount(for: snapshot.isa)
    guard output.count >= required else {
      return .outputTooSmall(required: required, actual: output.count)
    }
    storeUInt32(magic, into: output, at: 0)
    storeUInt32(version, into: output, at: 4)
    output[8] = snapshot.isa.rawValue
    output[9] = 0
    output[10] = 0
    output[11] = 0
    storeUInt32(UInt32(snapshot.wordCount), into: output, at: 12)
    for index in 0..<snapshot.wordCount {
      storeUInt64(snapshot.word(at: index) ?? 0, into: output, at: headerByteCount + index * 8)
    }
    return .written(byteCount: required)
  }

  /// Parse one complete canonical record into owned fixed storage. Reserved
  /// bytes are validated because only a later wire version may give them
  /// meaning; version one consumers must not silently drop future authority.
  public static func parse(
    _ bytes: UnsafeRawBufferPointer
  ) -> ExceptionRegisterSnapshotWireAssessment {
    guard bytes.count >= headerByteCount else { return .refused(.shortInput) }
    guard loadUInt32(bytes, at: 0) == magic else { return .refused(.badMagic) }
    let version = loadUInt32(bytes, at: 4)
    guard version == Self.version else { return .refused(.unsupportedVersion(version)) }
    guard bytes[9] == 0, bytes[10] == 0, bytes[11] == 0 else {
      return .refused(.nonzeroReserved)
    }
    guard let isa = TaskISA(rawValue: bytes[8]) else {
      return .refused(.unknownISA(bytes[8]))
    }
    let expectedCount = ExceptionRegisterSnapshotShape.wordCount(for: isa)
    let actualCount = loadUInt32(bytes, at: 12)
    guard actualCount == UInt32(expectedCount) else {
      return .refused(.wordCountMismatch(expected: UInt32(expectedCount), actual: actualCount))
    }
    let expectedBytes = byteCount(for: isa)
    guard bytes.count == expectedBytes else {
      return .refused(.inexactByteCount(expected: expectedBytes, actual: bytes.count))
    }

    guard let parsed = ExceptionRegisterSnapshot(
      isa: isa,
      wordCount: expectedCount,
      copyWord: { loadUInt64(bytes, at: headerByteCount + $0 * 8) })
    else {
      return .refused(.wordCountMismatch(expected: UInt32(expectedCount), actual: 0))
    }
    return .valid(parsed)
  }
}

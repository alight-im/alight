/// Shared strict UTF-8 validation for fixed diagnostic-name copies. The
/// validator is allocation-free and byte-counted: embedded NUL is a valid
/// scalar byte, while overlong, truncated, surrogate and out-of-range forms
/// are malformed.
enum DiagnosticUTF8 {
  static func isValid(_ bytes: UnsafeRawBufferPointer) -> Bool {
    var index = 0
    while index < bytes.count {
      let first = bytes[index]
      if first < 0x80 {
        index += 1
        continue
      }
      let width: Int
      var scalar: UInt32
      let minimum: UInt32
      switch first {
      case 0xc2...0xdf:
        width = 2
        scalar = UInt32(first & 0x1f)
        minimum = 0x80
      case 0xe0...0xef:
        width = 3
        scalar = UInt32(first & 0x0f)
        minimum = 0x800
      case 0xf0...0xf4:
        width = 4
        scalar = UInt32(first & 0x07)
        minimum = 0x1_0000
      default:
        return false
      }
      guard index <= bytes.count - width else { return false }
      for continuation in 1..<width {
        let byte = bytes[index + continuation]
        guard byte & 0xc0 == 0x80 else { return false }
        scalar = (scalar << 6) | UInt32(byte & 0x3f)
      }
      guard scalar >= minimum, scalar <= 0x10_ffff,
        scalar < 0xd800 || scalar > 0xdfff
      else { return false }
      index += width
    }
    return true
  }
}

/// Fixed diagnostic name owned by one thread-spawn request. The public wire
/// permits at most 64 bytes of well-formed UTF-8. Copying it into fixed
/// storage keeps the execution owner independent of the user memory the bytes
/// were copied from and makes the later object-property publication exact.
public struct ThreadDiagnosticName: Equatable, Sendable {
  public static let maximumByteCount = 64

  private var storage: InlineArray<64, UInt8>
  public let byteCount: Int

  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.byteCount == rhs.byteCount else { return false }
    for index in 0..<maximumByteCount where lhs.storage[index] != rhs.storage[index] {
      return false
    }
    return true
  }

  /// Validate and copy one already fault-copied user byte range. Embedded
  /// NUL bytes are valid UTF-8 and remain part of the diagnostic name; the
  /// byte count, not C string termination, is the wire contract.
  public init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count <= Self.maximumByteCount, Self.validUTF8(bytes) else { return nil }
    var copied = InlineArray<64, UInt8>(repeating: 0)
    for index in 0..<bytes.count {
      copied[index] = bytes[index]
    }
    storage = copied
    byteCount = bytes.count
  }

  public init() {
    storage = InlineArray<64, UInt8>(repeating: 0)
    byteCount = 0
  }

  private static func validUTF8(_ bytes: UnsafeRawBufferPointer) -> Bool {
    DiagnosticUTF8.isValid(bytes)
  }

  /// Read one byte of the fixed copied name. This indexed form keeps the
  /// owner usable in allocation-free kernel composition without exposing a
  /// pointer whose lifetime could escape the object owner's serialization.
  public func byte(at index: Int) -> UInt8? {
    guard index >= 0, index < byteCount else { return nil }
    return storage[index]
  }
}

/// Semantic normalization of version-one LibTessera `ThreadOptions` for one
/// spawn. The wire supplies zero as a default selector for both sizes. The
/// kernel never invents a machine-wide default inside this contract: the
/// system-information owner supplies `defaultStackSize`, while a zero guard
/// means one page of the target ISA before the architecture-independent
/// 64 KiB minimum is applied by `ThreadSpawnLayout`.
public struct ThreadSpawnOptionsContract: Equatable, Sendable {
  /// The only version-one flag: no thread handle is returned even though the
  /// execution member remains visible in process and job information.
  public static let detachedFlag: UInt32 = 1 << 0

  public let isa: TaskISA
  /// Resolved nonzero user-stack byte count before page rounding.
  public let requestedStackBytes: UInt64
  /// Resolved nonzero guard byte count before page rounding and before the
  /// 64 KiB architectural floor. A wire zero has already become one page.
  public let requestedGuardBytes: UInt64
  /// LibTessera QoS class, zero through five.
  public let qos: UInt8
  /// Whether the successful spawn returns no handle. Detachment is object
  /// ownership only; it never hides the thread from process accounting.
  public let detached: Bool
  /// Fixed copied diagnostic name, possibly empty.
  public let name: ThreadDiagnosticName

  public init?(
    isa: TaskISA,
    stackSize: UInt64,
    guardSize: UInt64,
    qos: UInt32,
    flags: UInt32,
    name: UnsafeRawBufferPointer,
    defaultStackSize: UInt64
  ) {
    let resolvedStack = stackSize == 0 ? defaultStackSize : stackSize
    let resolvedGuard = guardSize == 0 ? isa.pageSize : guardSize
    guard resolvedStack != 0, resolvedGuard != 0,
      qos <= 5, flags & ~Self.detachedFlag == 0,
      let copiedName = ThreadDiagnosticName(name)
    else { return nil }
    self.isa = isa
    requestedStackBytes = resolvedStack
    requestedGuardBytes = resolvedGuard
    self.qos = UInt8(qos)
    detached = flags & Self.detachedFlag != 0
    self.name = copiedName
  }

  /// Compose the exact guarded resource layout for these normalized options.
  /// Rounding or arithmetic overflow is a spawn refusal here rather than a
  /// partial allocation later.
  public func layout() -> ThreadSpawnLayout? {
    ThreadSpawnLayout(
      isa: isa, stackSize: requestedStackBytes, guardSize: requestedGuardBytes)
  }
}

/// One decoded fixed-size version-one LibTessera `ThreadOptions` record.
/// This value preserves the public zero selectors and the user-memory name
/// pair exactly. Resolving the default stack, resolving the default guard
/// for a target ISA and copying the byte-counted name are later semantic
/// steps because they require evidence the fixed bytes cannot carry.
public struct ThreadSpawnOptionsWireRequest: Equatable, Sendable {
  /// Requested user-stack bytes, or zero to select the system default.
  public let stackSize: UInt64
  /// Requested guard bytes, or zero to select one architectural page before
  /// the architecture-independent guard floor is applied by layout.
  public let guardSize: UInt64
  /// Public QoS class, zero through five.
  public let qos: UInt32
  /// Public option flags. Version one defines only bit zero, detached.
  public let flags: UInt32
  /// User address of the diagnostic-name bytes. A zero address is valid only
  /// when `nameCount` is zero; range and accessibility proof remain with the
  /// syscall owner because they are user-memory facts rather than wire shape.
  public let nameAddress: UInt64
  /// Exact byte count of the diagnostic name, at most 64.
  public let nameCount: UInt64

  /// Validate one semantic fixed record. This constructor performs every
  /// validation that needs neither the copied name nor machine defaults, so
  /// a caller cannot accidentally normalize a record the wire itself already
  /// proved malformed.
  public init?(
    stackSize: UInt64,
    guardSize: UInt64,
    qos: UInt32,
    flags: UInt32,
    nameAddress: UInt64,
    nameCount: UInt64
  ) {
    guard qos <= 5,
      flags & ~ThreadSpawnOptionsContract.detachedFlag == 0,
      nameCount <= UInt64(ThreadDiagnosticName.maximumByteCount),
      nameCount == 0 || nameAddress != 0
    else { return nil }
    self.stackSize = stackSize
    self.guardSize = guardSize
    self.qos = qos
    self.flags = flags
    self.nameAddress = nameAddress
    self.nameCount = nameCount
  }

  /// Resolve this fixed request against the exact copied name byte range it
  /// names. A count mismatch is authority substitution rather than malformed
  /// text: the syscall owner copied a different extent than the record asked
  /// it to copy, so no normalized options may exist. UTF-8 validation is
  /// byte-counted and interior NUL bytes remain valid name bytes.
  public func normalizedOptions(
    isa: TaskISA,
    copiedName: UnsafeRawBufferPointer,
    defaultStackSize: UInt64
  ) -> ThreadSpawnOptionsNormalizationAssessment {
    let expectedNameBytes = Int(nameCount)
    guard copiedName.count == expectedNameBytes else {
      return .refused(.copiedNameCountMismatch(expected: expectedNameBytes, copied: copiedName.count))
    }
    guard DiagnosticUTF8.isValid(copiedName) else { return .refused(.malformedNameUTF8) }
    guard stackSize != 0 || defaultStackSize != 0 else { return .refused(.absentDefaultStack) }
    guard let contract = ThreadSpawnOptionsContract(
      isa: isa,
      stackSize: stackSize,
      guardSize: guardSize,
      qos: qos,
      flags: flags,
      name: copiedName,
      defaultStackSize: defaultStackSize)
    else {
      // Fixed-record validation and the checks above cover the complete
      // constructor domain. Reaching this branch means the two validations
      // drifted apart; fail closed rather than guessing which rule is true.
      return .refused(.inconsistentOptions)
    }
    return .valid(contract)
  }
}

/// Canonical byte-level codec for the fixed 40-byte version-one
/// `ThreadOptions` input record. The syscall owner still proves that the
/// record and the variable-length name are inside user memory and performs
/// both copies. This codec owns the meaning of the fixed bytes: field order,
/// little-endian encoding, closed QoS and flag domains, the 64-byte name
/// bound and the null-address rule of a nonempty byte range.
///
/// Byte layout, all little-endian with no implicit padding:
///
/// | Offset | Size | Field |
/// | --- | --- | --- |
/// | 0 | u64 | requested stack bytes, zero for the system default |
/// | 8 | u64 | requested guard bytes, zero for one architectural page |
/// | 16 | u32 | QoS class, zero through five |
/// | 20 | u32 | flags; bit zero is detached, every other bit is malformed |
/// | 24 | u64 | diagnostic-name user address |
/// | 32 | u64 | diagnostic-name byte count, at most 64 |
public enum ThreadSpawnOptionsWire {
  public static let byteCount = 40

  /// Parse exactly one fixed input record. Unlike object-information output
  /// buffers, this is a copied syscall input shape: trailing bytes are not a
  /// larger receiving buffer and accepting them would make the provider's
  /// copy size part of the ABI. Every fixed-shape fact is proved before the
  /// request value exists.
  public static func parse(
    _ bytes: UnsafeRawBufferPointer
  ) -> ThreadSpawnOptionsWireParseAssessment {
    guard bytes.count == byteCount else {
      return .refused(.inexactByteCount(expected: byteCount, actual: bytes.count))
    }
    let qos = loadUInt32(bytes, at: 16)
    guard qos <= 5 else { return .refused(.qosOutOfRange(qos)) }
    let flags = loadUInt32(bytes, at: 20)
    let unknownFlags = flags & ~ThreadSpawnOptionsContract.detachedFlag
    guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
    let nameAddress = loadUInt64(bytes, at: 24)
    let nameCount = loadUInt64(bytes, at: 32)
    guard nameCount <= UInt64(ThreadDiagnosticName.maximumByteCount) else {
      return .refused(.nameTooLong(nameCount))
    }
    guard nameCount == 0 || nameAddress != 0 else { return .refused(.invalidNameAddress) }
    guard let request = ThreadSpawnOptionsWireRequest(
      stackSize: loadUInt64(bytes, at: 0),
      guardSize: loadUInt64(bytes, at: 8),
      qos: qos,
      flags: flags,
      nameAddress: nameAddress,
      nameCount: nameCount)
    else {
      // The detailed validation above is the complete fixed-input rule.
      // Reaching this branch means codec and request validation drifted;
      // fail closed rather than choosing one interpretation.
      return .refused(.inconsistentFixedInput)
    }
    return .valid(request)
  }

  /// Write one fixed input record in canonical little-endian order. The
  /// output must be exactly one record and is not touched unless it is;
  /// there are no reserved bytes in version one, so every output byte is
  /// one of the validated semantic fields.
  @discardableResult
  public static func write(
    _ request: ThreadSpawnOptionsWireRequest,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard output.count == byteCount else { return false }
    storeUInt64(request.stackSize, into: output, at: 0)
    storeUInt64(request.guardSize, into: output, at: 8)
    storeUInt32(request.qos, into: output, at: 16)
    storeUInt32(request.flags, into: output, at: 20)
    storeUInt64(request.nameAddress, into: output, at: 24)
    storeUInt64(request.nameCount, into: output, at: 32)
    return true
  }

  /// Compose fixed parsing and exact copied-name normalization. This is the
  /// convenience boundary for tests and compositions that already copied the
  /// variable-length bytes; syscall providers normally parse first, use the
  /// exposed name pair for their user-memory copy, and then call
  /// `normalizedOptions` on the request.
  public static func assess(
    bytes: UnsafeRawBufferPointer,
    copiedName: UnsafeRawBufferPointer,
    isa: TaskISA,
    defaultStackSize: UInt64
  ) -> ThreadSpawnOptionsWireAssessment {
    switch parse(bytes) {
    case .refused(let issue):
      return .refused(.fixed(issue))
    case .valid(let request):
      switch request.normalizedOptions(
        isa: isa, copiedName: copiedName, defaultStackSize: defaultStackSize)
      {
      case .valid(let contract): return .valid(contract)
      case .refused(let issue): return .refused(.normalization(issue))
      }
    }
  }

  private static func loadUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | UInt32(bytes[offset + 1]) << 8
      | UInt32(bytes[offset + 2]) << 16
      | UInt32(bytes[offset + 3]) << 24
  }

  private static func loadUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    UInt64(loadUInt32(bytes, at: offset))
      | UInt64(loadUInt32(bytes, at: offset + 4)) << 32
  }

  private static func storeUInt32(
    _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    output[offset] = UInt8(truncatingIfNeeded: value)
    output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func storeUInt64(
    _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    storeUInt32(UInt32(truncatingIfNeeded: value), into: output, at: offset)
    storeUInt32(UInt32(truncatingIfNeeded: value >> 32), into: output, at: offset + 4)
  }
}

public enum ThreadSpawnOptionsWireParseIssue: Equatable, Sendable {
  case inexactByteCount(expected: Int, actual: Int)
  case qosOutOfRange(UInt32)
  case unknownFlags(UInt32)
  case nameTooLong(UInt64)
  case invalidNameAddress
  case inconsistentFixedInput
}

public enum ThreadSpawnOptionsWireParseAssessment: Equatable, Sendable {
  case valid(ThreadSpawnOptionsWireRequest)
  case refused(ThreadSpawnOptionsWireParseIssue)
}

public enum ThreadSpawnOptionsNormalizationIssue: Equatable, Sendable {
  case copiedNameCountMismatch(expected: Int, copied: Int)
  case malformedNameUTF8
  case absentDefaultStack
  case inconsistentOptions
}

public enum ThreadSpawnOptionsNormalizationAssessment: Equatable, Sendable {
  case valid(ThreadSpawnOptionsContract)
  case refused(ThreadSpawnOptionsNormalizationIssue)
}

public enum ThreadSpawnOptionsWireIssue: Equatable, Sendable {
  case fixed(ThreadSpawnOptionsWireParseIssue)
  case normalization(ThreadSpawnOptionsNormalizationIssue)
}

public enum ThreadSpawnOptionsWireAssessment: Equatable, Sendable {
  case valid(ThreadSpawnOptionsContract)
  case refused(ThreadSpawnOptionsWireIssue)
}

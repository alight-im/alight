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

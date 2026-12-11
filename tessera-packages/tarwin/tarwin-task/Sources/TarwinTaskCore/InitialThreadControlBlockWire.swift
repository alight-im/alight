/// Validation of the initial user thread-control block named by Thread.create
/// (LibTessera §7.5 and TVISA §19). The block is exactly 64 bytes. Word zero
/// is the control block's own user address; bytes 8 through 47 are runtime or
/// library state and may contain any bit pattern their owners admit; bytes 48
/// through 63 are kernel-reserved and must be zero in the initial image.
///
/// This codec owns byte order and those fixed contents only. Alignment, user
/// range, stack/guard disjointness, writability and the rest of creation
/// geometry remain lifecycle and memory-owner proofs because they cannot be
/// decided from copied bytes.
public enum InitialThreadControlBlockWire {
  public static let byteCount = 64
  public static let alignment: UInt64 = 64

  /// Validate one copied initial control-block image for the user address it
  /// claims to describe. The input must contain the complete fixed record;
  /// the first and last two words are decoded byte-wise little endian on every
  /// Tarwin architecture. Runtime-owned words are deliberately not interpreted
  /// or copied into a second semantic representation.
  public static func validate(
    _ bytes: UnsafeRawBufferPointer, at address: UInt64
  ) -> InitialThreadControlBlockWireAssessment {
    guard bytes.count == byteCount else { return .refused(.byteCountMismatch(bytes.count)) }
    let selfAddress = loadUInt64(bytes, at: 0)
    guard selfAddress == address else {
      return .refused(.selfPointerMismatch(expected: address, actual: selfAddress))
    }
    let reserved48 = loadUInt64(bytes, at: 48)
    guard reserved48 == 0 else { return .refused(.nonzeroReserved(offset: 48, value: reserved48)) }
    let reserved56 = loadUInt64(bytes, at: 56)
    guard reserved56 == 0 else { return .refused(.nonzeroReserved(offset: 56, value: reserved56)) }
    return .valid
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
}

public enum InitialThreadControlBlockWireIssue: Equatable, Sendable {
  case byteCountMismatch(Int)
  case selfPointerMismatch(expected: UInt64, actual: UInt64)
  case nonzeroReserved(offset: UInt8, value: UInt64)
}

public enum InitialThreadControlBlockWireAssessment: Equatable, Sendable {
  case valid
  case refused(InitialThreadControlBlockWireIssue)
}

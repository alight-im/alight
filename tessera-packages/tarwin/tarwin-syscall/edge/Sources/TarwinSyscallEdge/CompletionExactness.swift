import TarwinABI
import TarwinSyscallExact

/// Completion kinds carried by LibTessera's 64-byte completion record in this
/// train. The values are the wire values used by the native completion port.
public enum CompletionWireKind: UInt32, CaseIterable, Sendable {
  case user = 0
  case signal = 1
  case timer = 2
  case io = 3
  case namespace = 4
  case launch = 5
  case grant = 6
  case net = 7
  case stream = 8
  case power = 9
  case service = 10
  case device = 11
}

/// The first exactness violation of a completion record, in field order.
public enum CompletionExactnessIssue: Equatable, Sendable {
  case unknownCompletionKind(UInt32)
  case unknownCompletionFlags(UInt32)
  case error(ErrorExactnessIssue)
  case errorResult0Nonzero
}

public enum CompletionWire {
  /// The only completion flag section 5.2 defines. Its meaning is independent
  /// of the structured error's flags in the first error word.
  public static var moreFlag: UInt32 { 1 }

  /// Assess the type/flags word, the first error word, the error detail word
  /// and result0 of one 64-byte completion. All words are already decoded as
  /// little-endian host integers. Key, result1, aux and timestamp are payload
  /// or evidence fields with no shape invariant of their own.
  ///
  /// The exact cross-field rule is section 5.2's handle rule: when the error
  /// is not Ok, result0 is zero and no handle was installed. A success is the
  /// all-zero structured error, including zero detail.
  public static func exactnessIssue(
    kindAndFlags: UInt64,
    errorPacked: UInt64,
    errorDetail: UInt64,
    result0: UInt64
  ) -> CompletionExactnessIssue? {
    let kindWord = UInt32(truncatingIfNeeded: kindAndFlags)
    guard CompletionWireKind(rawValue: kindWord) != nil else {
      return .unknownCompletionKind(kindWord)
    }
    let flags = UInt32(truncatingIfNeeded: kindAndFlags >> 32)
    let unknownFlags = flags & ~moreFlag
    guard unknownFlags == 0 else { return .unknownCompletionFlags(unknownFlags) }
    if let issue = errorWireExactnessIssue(packed: errorPacked, detail: errorDetail) {
      return .error(issue)
    }
    if errorPacked != 0 && result0 != 0 { return .errorResult0Nonzero }
    return nil
  }

  /// Pack kind and flags as they appear in word 3 of the completion record.
  @inlinable @inline(__always)
  public static func kindAndFlags(_ kind: CompletionWireKind, more: Bool = false) -> UInt64 {
    UInt64(kind.rawValue) | (UInt64(more ? moreFlag : 0) << 32)
  }

  /// Pack the first word of a structured error with exactly its implied flags.
  @inlinable @inline(__always)
  public static func errorPacked(
    _ code: SyscallErrorCode, subsystem: SyscallSubsystem
  ) -> UInt64 {
    if code == .ok { return 0 }
    return UInt64(code.rawValue) | (UInt64(subsystem.rawValue) << 32)
      | (UInt64(impliedSyscallErrorFlags(code)) << 48)
  }
}

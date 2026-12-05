/// The order of logical words here is §10.2, not a C calling convention.
///
/// `aarch64` is entered by `svc` and uses x0...x7 for argument words, `x64` is
/// entered by `syscall` and uses the six argument words representable in its
/// register contract, and `rv64` is entered by `ecall` and uses a0...a6.
public enum CallISA {
  case aarch64, x64, rv64

  /// Number of argument words this instruction set can carry directly in its
  /// system-call register contract.
  ///
  /// A call with more argument words uses the final direct register as the
  /// address of the user-memory tail block.
  public var argumentCount: Int {
    switch self {
    case .aarch64: 8
    case .x64: 6
    case .rv64: 7
    }
  }
  /// Byte width of the architecture's system-call entry instruction.
  ///
  /// x64 `syscall` is two bytes wide; AArch64 `svc` and rv64 `ecall` are both
  /// four bytes wide. The value is used when proving that the full instruction
  /// lies inside executable LibTessera code.
  public var instructionWidth: UInt64 { self == .x64 ? 2 : 4 }

  /// ELR and SYSCALL's RCX point past the instruction; SEPC points at ECALL.
  public func instruction(savedPC: UInt64) -> UInt64? {
    switch self {
    case .aarch64: return savedPC >= 4 && savedPC & 3 == 0 ? savedPC - 4 : nil
    case .x64: return savedPC >= 2 ? savedPC - 2 : nil
    case .rv64: return savedPC & 1 == 0 ? savedPC : nil
    }
  }
}

/// The architecture-independent logical argument words supplied with a
/// system call.
///
/// This value deliberately uses logical positions rather than machine register
/// names. Each trap entry translates its architecture-specific register layout
/// into this order before dispatch, and unused high words remain zero.
public struct CallRegisters {
  /// Logical argument words zero through seven.
  ///
  /// Architectures with fewer than eight direct argument registers leave the
  /// unsupported trailing values unused; when a call needs a user-memory tail
  /// block, the word at the architecture's final direct argument position is
  /// its address rather than call data.
  public var a0, a1, a2, a3, a4, a5, a6, a7: UInt64

  /// Create a logical argument word vector, defaulting every word to zero.
  ///
  /// The positional arguments correspond to `a0` through `a7` in order.
  public init(
    _ a0: UInt64 = 0, _ a1: UInt64 = 0, _ a2: UInt64 = 0, _ a3: UInt64 = 0,
    _ a4: UInt64 = 0, _ a5: UInt64 = 0, _ a6: UInt64 = 0, _ a7: UInt64 = 0
  ) {
    (self.a0, self.a1, self.a2, self.a3, self.a4, self.a5, self.a6, self.a7) = (
      a0, a1, a2, a3, a4, a5, a6, a7
    )
  }
  /// Access logical argument word `i`.
  ///
  /// The index must be in `0..<8`. Dispatch uses this indexed view so register
  /// capture can stay a flat sequence of words without encoding one machine's
  /// register names in the shared ABI.
  public subscript(i: Int) -> UInt64 {
    get {
      switch i {
      case 0: a0
      case 1: a1
      case 2: a2
      case 3: a3
      case 4: a4
      case 5: a5
      case 6: a6
      case 7: a7
      default: preconditionFailure()
      }
    }
    set {
      switch i {
      case 0: a0 = newValue
      case 1: a1 = newValue
      case 2: a2 = newValue
      case 3: a3 = newValue
      case 4: a4 = newValue
      case 5: a5 = newValue
      case 6: a6 = newValue
      case 7: a7 = newValue
      default: preconditionFailure()
      }
    }
  }
}

/// The four architecture-independent result words returned by a system call.
///
/// `status` is the packed success or error status, `detail` carries the
/// kernel-defined error detail or call-specific metadata, and `first` and
/// `second` carry the call's two general result words. Trap entry code writes
/// these logical words back in the architecture's result registers.
public struct CallResult {
  /// Packed status, detail and general result words, in logical return order.
  public let status, detail, first, second: UInt64

  /// Create a result vector, defaulting all result words to zero.
  ///
  /// A zero status means success. Nonzero statuses use `syscallStatus` packing:
  /// the low bits hold the error code and bits 32 upward hold the subsystem
  /// that produced it.
  public init(status: UInt64 = 0, detail: UInt64 = 0, first: UInt64 = 0, second: UInt64 = 0) {
    self.status = status
    self.detail = detail
    self.first = first
    self.second = second
  }
  /// The low 32-bit error or status code extracted from `status`.
  public var code: UInt32 { UInt32(truncatingIfNeeded: status) }
  /// The subsystem identifier packed into bits 32...47 of `status`.
  public var subsystem: UInt16 { UInt16(truncatingIfNeeded: status >> 32) }
}

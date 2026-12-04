/// Kernel-debug trap classification for rv64 (Tarwin §28.5).
///
/// The two environment-break encodings are architectural constants. A trigger
/// can also deliver cause 3 before an `ebreak` instruction, so the instruction
/// decode proves "an environment break executed here", not who asked for the
/// stop; both are the debugger's break instruction from the kernel's point of
/// view. The instruction word is supplied by the composition because reading
/// kernel text is itself a privileged memory access.
public enum Rv64KernelBreakInstruction: UInt8, Equatable, Sendable {
  /// `c.ebreak`, the 16-bit compressed encoding 0x9002.
  case compressed = 2
  /// `ebreak`, the 32-bit encoding 0x00100073.
  case standard = 4

  @_semantics("tarwin.context.any")
  public var instructionBytes: UInt8 { rawValue }

  /// Decode the first bytes at the exception program counter. `instruction`
  /// is little-endian instruction memory zero-extended into its low bits: for
  /// a compressed instruction only bits [15:0] are meaningful. The standard
  /// encoding is exact so unrelated following bytes cannot turn another
  /// instruction into a break.
  @_semantics("tarwin.context.any")
  public init?(instruction: UInt32) {
    if instruction & 0xffff == 0x9002 {
      self = .compressed
    } else if instruction == 0x0010_0073 {
      self = .standard
    } else {
      return nil
    }
  }
}

/// A breakpoint exception the kernel took on its own execution.
public enum Rv64KernelDebugTrap: Equatable, Sendable {
  /// An architectural `ebreak` or `c.ebreak` at the exception program counter.
  case breakInstruction(Rv64KernelBreakInstruction)
  /// Cause 3 without an environment-break instruction at the exception PC.
  /// This is the native-trigger evidence class; `stval` is preserved because a
  /// memory trigger reports the access address there, while an instruction or
  /// icount trigger may report zero. S-mode cannot read the machine-mode
  /// trigger CSRs, so hit bits and trigger identity are deliberately not
  /// invented here.
  case trigger(trapValue: UInt64)
}

/// Classify a kernel breakpoint exception without changing ordinary dispatch.
/// Nil means the evidence is not an rv64 kernel-debug trap: user execution,
/// another cause, a misaligned PC, or a PC outside the canonical kernel half.
/// Release compositions therefore keep sending the same frame to the ordinary
/// kernel-fault path.
@_semantics("tarwin.context.any")
public func rv64KernelDebugTrap(
  cause: RvTrapCause,
  fromUser: Bool,
  exceptionPC: UInt64,
  trapValue: UInt64,
  instruction: UInt32,
  sv57: Bool = false
) -> Rv64KernelDebugTrap? {
  guard !fromUser, cause == .breakpoint,
    exceptionPC & 1 == 0,
    rvCanonicalKernelAddress(exceptionPC, sv57: sv57)
  else { return nil }
  if let breakInstruction = Rv64KernelBreakInstruction(instruction: instruction) {
    return .breakInstruction(breakInstruction)
  }
  return .trigger(trapValue: trapValue)
}

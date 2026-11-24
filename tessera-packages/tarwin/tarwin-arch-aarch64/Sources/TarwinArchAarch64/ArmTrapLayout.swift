/// Byte offsets in the VHE host vector's 16-byte-aligned private stack frame.
/// ELR points past SVC; only x0...x3 may change during synchronous dispatch.
public enum ArmTrapLayout {
  public static let sp = 248, elr = 256, spsr = 264, esr = 272, tpidr = 280
  public static let fpcr = 288, fpsr = 296, userGCSPointer = 304, vectors = 320
  /// The interrupted GCSPR_EL2, zero unless the CPU's kernel runs on a
  /// guarded control stack.
  public static let kernelGCSPointer = 312
  public static let size = vectors + 32 * 16

  /// Entry-owned metadata inside the assembly's 848-byte frame allocation.
  /// The vector slot is at 832; FAR_EL2 is preserved at 840 because it is
  /// synchronous-fault evidence, not architectural state restored by eret.
  public static let vectorSlotKind = 832
  public static let faultAddress = 840
  public static let allocationSize = 848
}

/// Per-CPU control words consumed directly by the exception-entry assembly at
/// TPIDR_EL1. The block itself is pinned private kernel memory. Offsets zero,
/// eight and twenty-four must be initialized before vector installation.
/// Offset sixteen is zero until the SMP composition has proved FEAT_GCS
/// machine-wide and enabled user GCS execution; only then may it publish
/// `userGCSActive`. Offset twenty-four remains zero until machine-wide MTE
/// admission and exact checking-mode programming permit its controlled bits.
/// Offset thirty-two is this CPU's `ArmEntrySpeculationControl` word, resolved
/// from the CPU-model mitigation table before vector installation (§25.8).
/// Offset forty is the thread-work request: nonzero while the thread this CPU
/// runs has work that needs its own kernel stack (a reschedule, a system call
/// or fault that may sleep). Offset forty-eight is the kernel stack top of the
/// thread this CPU runs, which the scheduler republishes at every switch; the
/// exit path continues a lower-EL frame there when thread work is requested.
/// Offset sixteen is a word of two bits: `userGCSActive` as above, and
/// `kernelGCSActive`, set by `tarwin_aarch64_gcs_enter` when this CPU's
/// kernel runs on a guarded control stack. Offset fifty-six is the pointer
/// of this CPU's exception shadow stack; the entry reads it only under
/// `kernelGCSActive`, so a block written before the word existed is valid.
public enum ArmPerCPUExceptionLayout {
  public static let exceptionStackTop = 0
  public static let exceptionNesting = 8
  public static let userGCS = 16
  public static let memoryTagging = 24
  public static let speculation = 32
  public static let threadWork = 40
  public static let threadStackTop = 48
  public static let exceptionShadowStack = 56
  public static let minimumSize = 64
  public static let userGCSActive: UInt64 = 1
  public static let kernelGCSActive: UInt64 = 2
}

@_semantics("tarwin.context.any")
private func userWordSpan(_ address: UInt64, _ range: Range<UInt64>, _ count: Int) -> Bool {
  count > 0 && address & 7 == 0 && range.lowerBound >= 1 << 32 && range.upperBound <= 1 << 47
    && range.contains(address) && UInt64(count) <= (range.upperBound - address) / 8
}

/// Untagged W1 syscall tail. Hold the current process and its map stable;
/// load must use the VHE unprivileged instruction and its exact fault fixup.
/// No caller-supplied address is dereferenced as a kernel pointer.
// Invariant: `out` is the base of `words`, checked non-nil, and `i`, `j` come
// from `words.indices`, so `out + i` and `out[j]` stay inside the caller's
// buffer. The user address is only passed to `load` as an integer, never
// dereferenced here.
@_semantics("tarwin.context.any")
@unsafe public func copyArmUserWords(
  from address: UInt64, range: Range<UInt64>,
  into words: UnsafeMutableBufferPointer<UInt64>,
  load: (UInt64, UnsafeMutablePointer<UInt64>) -> Bool
) -> Bool {
  guard let out = words.baseAddress, userWordSpan(address, range, words.count)
  else { return false }
  for i in words.indices {
    if unsafe !load(address + UInt64(i) * 8, out + i) {
      for j in words.indices { unsafe out[j] = 0 }
      return false
    }
  }
  return true
}

/// Copy only initialized public result words. A later fault does not undo
/// a completed store; the caller must report failure, not a complete result.
// Invariant: `i` comes from `words.indices`; the caller of this `@unsafe`
// function vouches that `words` is initialized. The user address is only passed
// to `store` as an integer.
@_semantics("tarwin.context.any")
@unsafe public func writeArmUserWords(
  to address: UInt64, range: Range<UInt64>, from words: UnsafeBufferPointer<UInt64>,
  store: (UInt64, UInt64) -> Bool
) -> Bool {
  guard unsafe words.baseAddress != nil, userWordSpan(address, range, words.count)
  else { return false }
  for i in words.indices {
    guard unsafe store(address + UInt64(i) * 8, words[i]) else { return false }
  }
  return true
}

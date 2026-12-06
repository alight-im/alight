/// Byte offsets in the VHE host vector's 16-byte-aligned private stack frame.
/// ELR points past SVC; only x0...x3 may change during synchronous dispatch.
public enum ArmTrapLayout {
  public static let sp = 248, elr = 256, spsr = 264, esr = 272, tpidr = 280
  public static let fpcr = 288, fpsr = 296, userGCSPointer = 304
  /// The interrupted GCSPR_EL2, zero unless the CPU's kernel runs on a
  /// guarded control stack.
  public static let kernelGCSPointer = 312
  /// The interrupted user thread's POR_EL0 when FEAT_S1POE is active, zero
  /// when the machine-wide feature gate is absent.
  public static let userPermissionOverlay = 320
  /// The pinned kernel address of the runnable thread's five-pair process
  /// PAC bank when user key separation is active, zero before publication.
  /// The bank itself remains outside the frame so trap-frame copies and
  /// diagnostic output never carry key material; this word occupies the
  /// padding needed to keep vectors sixteen-byte aligned.
  public static let userPACKeyBank = 328
  public static let vectors = 336
  public static let size = vectors + 32 * 16

  /// Entry-owned metadata inside the assembly's 864-byte frame allocation.
  /// The vector slot is at 848; FAR_EL2 is preserved at 856 because it is
  /// synchronous-fault evidence, not architectural state restored by eret.
  public static let vectorSlotKind = 848
  public static let faultAddress = 856
  public static let allocationSize = 864
}

/// Per-CPU control words consumed directly by the exception-entry assembly at
/// TPIDR_EL1. The block itself is pinned private kernel memory. Offsets zero,
/// eight and twenty-four must be initialized before vector installation.
/// Offset sixteen is zero until the SMP composition publishes optional user
/// state controls: `userGCSActive` only after machine-wide FEAT_GCS evidence,
/// and `userPermissionOverlayActive` only after machine-wide FEAT_S1POE
/// evidence. Offset twenty-four remains zero until machine-wide MTE
/// admission and exact checking-mode programming permit its controlled bits.
/// Offset thirty-two is this CPU's `ArmEntrySpeculationControl` word, resolved
/// from the CPU-model mitigation table before vector installation (§25.8).
/// Offset forty is the thread-work request: nonzero while the thread this CPU
/// runs has work that needs its own kernel stack (a reschedule, a system call
/// or fault that may sleep). Offset forty-eight is the kernel stack top of the
/// thread this CPU runs, which the scheduler republishes at every switch; the
/// exit path continues a lower-EL frame there when thread work is requested.
/// Offset sixteen is a word of feature-publication bits: `userGCSActive` as
/// above; `kernelGCSActive`, set by `tarwin_aarch64_gcs_enter` when this CPU's
/// kernel runs on a guarded control stack; `userPermissionOverlayActive`,
/// published only after machine-wide FEAT_S1POE evidence because POR_EL0 is
/// user-writable architectural state; and `userPACKeySeparationActive`,
/// published after the baseline pointer-authentication controls are live and
/// the composition can bind every runnable user frame to its process key bank.
/// Offset sixty-four is the active process-bank reference the entry copies
/// into each newly captured frame and a validated lower-EL return republishes.
/// Offset fifty-six is the pointer of this
/// CPU's exception shadow stack; the entry reads it only under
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
  /// The pinned kernel address of the process PAC bank active at the most
  /// recent lower-EL return, zero before the first user thread. Entry copies
  /// it into each new frame before restoring kernel keys; lower-EL return
  /// republishes the frame's validated binding.
  public static let activeUserPACKeyBank = 64
  /// Dense logical processor number assigned once by boot composition. It is
  /// composition identity for fixed per-CPU tables, never MPIDR evidence.
  public static let processor = 72
  /// Native-probe helper-frame table publication. The table base and count
  /// describe pinned dispatcher storage; the precomputed slot address is the
  /// only word hot helper lookup consumes.
  public static let probeFrameTable = 80
  public static let probeFrameSlots = 88
  public static let probeFrameSlot = 96
  public static let minimumSize = 104
  public static let userGCSActive: UInt64 = 1
  public static let kernelGCSActive: UInt64 = 2
  public static let userPermissionOverlayActive: UInt64 = 4
  public static let userPACKeySeparationActive: UInt64 = 8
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

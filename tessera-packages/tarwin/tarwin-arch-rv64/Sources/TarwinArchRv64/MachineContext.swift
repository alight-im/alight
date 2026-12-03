/// Byte layout of the rv64 machine context shared with privileged assembly.
/// Integer, scalar-FP and vector-control fields are fixed; the v0...v31 area
/// is machine-dependent because rv64.base makes RVV mandatory while leaving
/// VLEN to the hart. The complete allocation is therefore
/// `size(vlenb:)`, never a compile-time constant. Context storage is 64-byte
/// aligned so the whole-register vector accesses never cross an alignment
/// boundary imposed by the primitive itself.
public enum Rv64MachineContextLayout {
  public static let s0 = 0, s1 = 8, s2 = 16, s3 = 24, s4 = 32, s5 = 40
  public static let s6 = 48, s7 = 56, s8 = 64, s9 = 72, s10 = 80, s11 = 88
  public static let ra = 96, stackPointer = 104, fcsr = 112, shadowPointer = 120
  public static let f0 = 128
  public static let floatingPointBytes = 256
  public static let vectorType = 384
  public static let vectorLength = 392
  public static let vectorStart = 400
  public static let vectorCSR = 408
  public static let vectorLengthBytes = 416
  public static let vectorRegisters = 448
  public static let fixedHeaderBytes = 448
  public static let alignment = 64

  /// Bytes occupied by all 32 architectural vector registers. `vlenb` is the
  /// architectural byte length of one register and is power-of-two by the
  /// vector specification; zero or a non-power-of-two discovery is malformed.
  @_semantics("tarwin.context.any")
  public static func vectorRegisterBytes(vlenb: UInt64) -> UInt64? {
    guard vlenb != 0, vlenb & (vlenb - 1) == 0, vlenb <= UInt64.max / 32 else { return nil }
    return vlenb * 32
  }

  /// Complete context storage bytes for one hart whose `vlenb` is known.
  @_semantics("tarwin.context.any")
  public static func size(vlenb: UInt64) -> Int? {
    guard let vectorBytes = vectorRegisterBytes(vlenb: vlenb),
      vectorBytes <= UInt64(Int.max - fixedHeaderBytes)
    else { return nil }
    return fixedHeaderBytes + Int(vectorBytes)
  }

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int, vlenb: UInt64) -> Bool {
    size(vlenb: vlenb).map { count >= $0 } == true
      && address & UInt64(alignment - 1) == 0
  }
}

/// Per-CPU fields used by the trap path before a general register frame exists.
public enum Rv64PerCPULayout {
  public static let exceptionStackTop = 0
  public static let exceptionNesting = 8
  public static let entryT6 = 16
  public static let entrySP = 24
  public static let userTP = 32
  public static let entryT4 = 40
  public static let entryT5 = 48
  public static let entryUserSSP = 56
  public static let kernelSSP = 64
  /// Nonzero when the trap exit path owes this hart's thread a call of
  /// `tarwin_rv64_thread_work` (Tarwin sections 8.3 and 12.9).
  public static let threadWork = 72
  /// Top of the kernel stack of the thread this hart runs.
  public static let threadStackTop = 80
  /// This hart's `RvEntrySpeculationControl` word (Tarwin section 25.8).
  public static let speculation = 88
  public static let minimumSize = 96
  public static let alignment = 16

  /// The block is kernel-private, pinned, aligned and large enough for every
  /// entry-control word before stvec is installed or user execution starts.
  @_semantics("tarwin.context.any")
  public static func validBlock(address: UInt64, count: Int) -> Bool {
    address != 0 && address & UInt64(alignment - 1) == 0 && count >= minimumSize
  }
}

/// Initialize every trap-entry-owned word in one validated per-CPU control
/// block before stvec or user execution is published. Scratch and user-save
/// slots start at zero because no trap frame is active. `kernelSSP` is the
/// supervisor shadow-stack pointer belonging to the exception stack; its
/// backing topology and shadow-page publication remain composition
/// obligations rather than facts this memory write can prove. The speculation
/// word is the one `rvSpeculationAdmission` resolved for this hart; until the
/// composition has it, the default is the form that assumes the most.
// Invariant: The guard proved the block holds `Rv64PerCPULayout.minimumSize /
// 8` words at a non-nil base, and every index written is an
// `Rv64PerCPULayout` offset below that size. The caller of this `@unsafe`
// function owns the block before it is published in sscratch.
@_semantics("tarwin.context.any")
@unsafe public func initializeRv64PerCPUControlBlock(
  _ words: UnsafeMutableBufferPointer<UInt64>,
  exceptionStackTop: UInt64, kernelSSP: UInt64,
  speculation: RvEntrySpeculationControl = .unidentified, sv57: Bool = false
) -> Bool {
  guard words.count >= Rv64PerCPULayout.minimumSize / 8,
    let base = words.baseAddress,
    Rv64PerCPULayout.validBlock(
      address: UInt64(UInt(bitPattern: base)), count: Rv64PerCPULayout.minimumSize),
    exceptionStackTop & UInt64(Rv64KernelStack.alignment - 1) == 0,
    kernelSSP & 7 == 0,
    rvCanonicalKernelAddress(exceptionStackTop, sv57: sv57),
    rvCanonicalKernelAddress(kernelSSP, sv57: sv57)
  else { return false }
  unsafe words[Rv64PerCPULayout.exceptionStackTop / 8] = exceptionStackTop
  unsafe words[Rv64PerCPULayout.exceptionNesting / 8] = 0
  unsafe words[Rv64PerCPULayout.entryT6 / 8] = 0
  unsafe words[Rv64PerCPULayout.entrySP / 8] = 0
  unsafe words[Rv64PerCPULayout.userTP / 8] = 0
  unsafe words[Rv64PerCPULayout.entryT4 / 8] = 0
  unsafe words[Rv64PerCPULayout.entryT5 / 8] = 0
  unsafe words[Rv64PerCPULayout.entryUserSSP / 8] = 0
  unsafe words[Rv64PerCPULayout.kernelSSP / 8] = kernelSSP
  unsafe words[Rv64PerCPULayout.threadWork / 8] = 0
  unsafe words[Rv64PerCPULayout.threadStackTop / 8] = 0
  unsafe words[Rv64PerCPULayout.speculation / 8] = speculation.rawValue
  return true
}

/// Kernel-stack architecture facts fixed by Tarwin §8. rv64 thread and
/// exception stacks are 24 KiB with a guard page below and shadow stack beside.
public enum Rv64KernelStack {
  public static let bytes = 24 * 1024
  public static let alignment = 16
}

/// Validate the allocation shape of one rv64 kernel or per-CPU exception
/// stack set: exactly one 4 KiB guard, exactly 24 KiB of usable ordinary
/// stack, and a whole-page Zicfiss allocation beside it. Placement in the
/// kernel half and the leaf attributes remain translation-composition work.
@_semantics("tarwin.context.any")
public func rvKernelStackAllocation(
  guardBytes: UInt64 = 4096, stackBytes: UInt64 = UInt64(Rv64KernelStack.bytes),
  shadowBytes: UInt64
) -> (guardBytes: UInt64, stackBytes: UInt64, shadowBytes: UInt64, total: UInt64)? {
  guard guardBytes == 4096, stackBytes == UInt64(Rv64KernelStack.bytes),
    shadowBytes >= 4096, shadowBytes & 4095 == 0, shadowBytes <= UInt64(1) << 20
  else { return nil }
  return (guardBytes, stackBytes, shadowBytes, guardBytes + stackBytes + shadowBytes)
}

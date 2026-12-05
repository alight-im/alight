/// Eager AVX-512 machine-state storage for x64 context switch.
///
/// AVX-512 and AVX10 arithmetic instructions are optional machine features,
/// but once Tarwin exposes them their register file is ordinary vector state
/// under §12.10 rather than lazy state. XSAVE represents that file as the
/// three architectural components OPMASK, ZMM_Hi256 and Hi16_ZMM in addition
/// to the x87/SSE/AVX baseline. Offsets are CPUID leaf-D machine evidence in
/// the standard (non-compacted) format; no offset is guessed from a model.
public enum X64XSaveComponent {
  public static let x87: UInt8 = 0
  public static let sse: UInt8 = 1
  public static let avx: UInt8 = 2
  public static let opmask: UInt8 = 5
  public static let zmmHi256: UInt8 = 6
  public static let hi16ZMM: UInt8 = 7
}

@_semantics("tarwin.context.any")
public func x64XSaveComponentMask(_ component: UInt8) -> UInt64 {
  component < 64 ? UInt64(1) << UInt64(component) : 0
}

public let x64XSaveOrdinaryComponentMask: UInt64 =
  x64XSaveComponentMask(X64XSaveComponent.x87)
  | x64XSaveComponentMask(X64XSaveComponent.sse)
  | x64XSaveComponentMask(X64XSaveComponent.avx)

public let x64XSaveAVX512ComponentMask: UInt64 =
  x64XSaveComponentMask(X64XSaveComponent.opmask)
  | x64XSaveComponentMask(X64XSaveComponent.zmmHi256)
  | x64XSaveComponentMask(X64XSaveComponent.hi16ZMM)

public let x64XSaveEagerAVX512Mask: UInt64 =
  x64XSaveOrdinaryComponentMask | x64XSaveAVX512ComponentMask

/// Machine evidence required before AVX-512 state may be switched or exposed.
/// AVX10 uses the same architectural ZMM/opmask state image; its instruction
/// enumeration therefore does not add another storage component.
public struct X64AVX512MachineEvidence: Equatable, Sendable {
  /// CPUID.7.0:EBX[16], the foundation instruction subset.
  public let foundation: Bool
  /// CPUID.7.0:EBX[17], the doubleword/quadword subset.
  public let doubleQuadword: Bool
  /// CPUID.7.0:EBX[28], the conflict-detection subset.
  public let conflictDetection: Bool
  /// CPUID.7.0:EBX[30], the byte/word subset.
  public let byteWord: Bool
  /// CPUID.7.0:EBX[31], the vector-length subset needed by x64.v4.
  public let vectorLength: Bool
  /// CPUID.7.0:EBX[21], the integer fused-multiply-add subset.
  public let ifma: Bool
  /// CPUID.7.0:ECX[1], the byte-vector permutation subset.
  public let vbmi: Bool
  /// CPUID.7.0:ECX[6], the second byte-vector permutation subset.
  public let vbmi2: Bool
  /// CPUID.7.0:ECX[11], the vector neural-network instruction subset.
  public let vnni: Bool
  /// CPUID.7.0:ECX[12], the bit-algebra subset.
  public let bitalg: Bool
  /// CPUID.7.0:ECX[14], the vector population-count subset.
  public let vpopcntdq: Bool
  /// CPUID.7.0:EDX[23], the half-precision floating-point subset.
  public let fp16: Bool
  /// CPUID.7.1:EAX[5], the brain floating-point subset. This AVX-512 BF16
  /// evidence is distinct from AMX-BF16 in leaf 7.0 EDX.
  public let bf16: Bool
  /// CPUID.D.0:XCR0-valid bits contain every eager component.
  public let xsaveComponents: Bool
  /// CPUID.7.1:EDX[19] with coherent leaf-24 evidence: AVX10 instructions
  /// use the same ZMM/opmask state even when AVX-512F itself is absent.
  public let avx10Foundation: Bool
  /// The complete x64.v4 AVX-512 instruction subset.
  @_semantics("tarwin.context.any")
  public var tesseraV4Instructions: Bool {
    foundation && doubleQuadword && conflictDetection && byteWord && vectorLength
  }
  /// The complete hardware closure TVISA names `x64.v4`: its five AVX-512
  /// instruction subsets together with the wide-vector XSAVE state. The
  /// instruction bits alone are never a user-visible target feature because
  /// a thread could not preserve the vector register file across a switch.
  @_semantics("tarwin.context.any")
  public var tesseraV4PublicationClosure: Bool {
    tesseraV4Instructions && xsaveComponents
  }
  /// The complete extended AVX-512 publication closure carried by
  /// `x64.avx10_2`: the x64.v4 subsets, IFMA, VBMI, VBMI2, VNNI, BITALG,
  /// VPOPCNTDQ, FP16 and BF16 together with the wide-vector XSAVE state.
  /// Nothing less may be widened into that target's feature set.
  @_semantics("tarwin.context.any")
  public var tesseraAVX512PublicationClosure: Bool {
    tesseraV4PublicationClosure
      && ifma && vbmi && vbmi2 && vnni && bitalg && vpopcntdq && fp16 && bf16
  }
  /// Whether exposing any AVX-512/AVX10 vector arithmetic requires this
  /// switch image. Instruction subsets beyond either foundation do not change
  /// the state.
  @_semantics("tarwin.context.any")
  public var requiresEagerState: Bool { foundation || avx10Foundation }
  /// Whether both instructions and the complete machine-state controls exist.
  @_semantics("tarwin.context.any")
  public var usableEagerState: Bool { requiresEagerState && xsaveComponents }

  @_semantics("tarwin.context.any")
  public init(
    cpuid7EBX: UInt64,
    cpuid7ECX: UInt64 = 0,
    cpuid7EDX: UInt64 = 0,
    cpuid7Subleaf1EAX: UInt64 = 0,
    xcr0ValidLow32: UInt64,
    avx10Foundation: Bool = false
  ) {
    foundation = cpuid7EBX & (UInt64(1) << 16) != 0
    doubleQuadword = cpuid7EBX & (UInt64(1) << 17) != 0
    conflictDetection = cpuid7EBX & (UInt64(1) << 28) != 0
    byteWord = cpuid7EBX & (UInt64(1) << 30) != 0
    vectorLength = cpuid7EBX & (UInt64(1) << 31) != 0
    ifma = cpuid7EBX & (UInt64(1) << 21) != 0
    vbmi = cpuid7ECX & (UInt64(1) << 1) != 0
    vbmi2 = cpuid7ECX & (UInt64(1) << 6) != 0
    vnni = cpuid7ECX & (UInt64(1) << 11) != 0
    bitalg = cpuid7ECX & (UInt64(1) << 12) != 0
    vpopcntdq = cpuid7ECX & (UInt64(1) << 14) != 0
    fp16 = cpuid7EDX & (UInt64(1) << 23) != 0
    bf16 = cpuid7Subleaf1EAX & (UInt64(1) << 5) != 0
    xsaveComponents = xcr0ValidLow32 & x64XSaveEagerAVX512Mask == x64XSaveEagerAVX512Mask
    self.avx10Foundation = avx10Foundation
  }
}

/// Whether XCR0 already contains every eager AVX-512 component. A partial
/// component set is not a Tarwin encoding because it would save only part of
/// one architectural ZMM lane file.
@_semantics("tarwin.context.any")
public func x64XCR0AVX512Enabled(_ value: UInt64) -> Bool {
  value & x64XSaveEagerAVX512Mask == x64XSaveEagerAVX512Mask
}

/// Construct the machine XCR0 value used before AVX-512/AVX10 ZMM state is
/// exposed. CPUID must already prove both the foundation instructions and the
/// complete XSAVE component set. The baseline x87/SSE/AVX bits are mandatory,
/// bit 63 remains clear, unrelated supported components (including AMX where
/// separately admitted) are preserved, and a pre-existing partial AVX-512 set
/// is machine misconfiguration rather than state to normalize.
@_semantics("tarwin.context.any")
public func x64XCR0AVX512MachineValue(
  current: UInt64, evidence: X64AVX512MachineEvidence
) -> UInt64? {
  guard evidence.usableEagerState,
    current & x64XSaveOrdinaryComponentMask == x64XSaveOrdinaryComponentMask,
    current & (UInt64(1) << 63) == 0
  else { return nil }
  let existing = current & x64XSaveAVX512ComponentMask
  guard existing == 0 || existing == x64XSaveAVX512ComponentMask else { return nil }
  return current | x64XSaveAVX512ComponentMask
}

/// Exact standard-XSAVE layout for one thread's complete eager image when
/// AVX-512 state is exposed. The fixed prefix through the end of the AVX
/// component occupies bytes 0...831. Optional component offsets begin after
/// it, are 64-byte aligned and never overlap.
public struct X64AVX512StorageLayout: Equatable, Sendable {
  public static let alignment = 64
  public static let fixedPrefixBytes: UInt64 = 832
  public static let opmaskBytes: UInt64 = 64
  public static let zmmHi256Bytes: UInt64 = 512
  public static let hi16ZMMBytes: UInt64 = 1024

  public let opmaskOffset: UInt64
  public let zmmHi256Offset: UInt64
  public let hi16ZMMOffset: UInt64
  public let storageBytes: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    opmaskSize: UInt64, opmaskOffset: UInt64,
    zmmHi256Size: UInt64, zmmHi256Offset: UInt64,
    hi16ZMMSize: UInt64, hi16ZMMOffset: UInt64
  ) {
    guard opmaskSize == Self.opmaskBytes,
      zmmHi256Size == Self.zmmHi256Bytes,
      hi16ZMMSize == Self.hi16ZMMBytes,
      opmaskOffset >= Self.fixedPrefixBytes,
      zmmHi256Offset >= Self.fixedPrefixBytes,
      hi16ZMMOffset >= Self.fixedPrefixBytes,
      opmaskOffset & UInt64(Self.alignment - 1) == 0,
      zmmHi256Offset & UInt64(Self.alignment - 1) == 0,
      hi16ZMMOffset & UInt64(Self.alignment - 1) == 0,
      opmaskOffset <= UInt64.max - opmaskSize,
      zmmHi256Offset <= UInt64.max - zmmHi256Size,
      hi16ZMMOffset <= UInt64.max - hi16ZMMSize
    else { return nil }

    let opmaskEnd = opmaskOffset + opmaskSize
    let zmmEnd = zmmHi256Offset + zmmHi256Size
    let hi16End = hi16ZMMOffset + hi16ZMMSize
    guard x64StorageSpansDisjoint(opmaskOffset, opmaskEnd, zmmHi256Offset, zmmEnd),
      x64StorageSpansDisjoint(opmaskOffset, opmaskEnd, hi16ZMMOffset, hi16End),
      x64StorageSpansDisjoint(zmmHi256Offset, zmmEnd, hi16ZMMOffset, hi16End)
    else { return nil }

    var end = opmaskEnd
    if zmmEnd > end { end = zmmEnd }
    if hi16End > end { end = hi16End }
    storageBytes = end
    self.opmaskOffset = opmaskOffset
    self.zmmHi256Offset = zmmHi256Offset
    self.hi16ZMMOffset = hi16ZMMOffset
  }

  /// Validate one pinned save image. `count` may be larger than the exact
  /// architectural end only when the caller owns the extra bytes; alignment
  /// remains mandatory because XSAVE/XRSTOR require it.
  @_semantics("tarwin.context.any")
  public func validStorage(address: UInt64, count: Int) -> Bool {
    count >= 0 && UInt64(count) >= storageBytes
      && address != 0 && address & UInt64(Self.alignment - 1) == 0
  }
}

/// Half-open byte-span disjointness with already validated inclusive ordering.
@_semantics("tarwin.context.any")
public func x64StorageSpansDisjoint(
  _ firstLower: UInt64, _ firstUpper: UInt64,
  _ secondLower: UInt64, _ secondUpper: UInt64
) -> Bool {
  firstUpper <= secondLower || secondUpper <= firstLower
}

/// Validate that outgoing and incoming XSAVE storage cannot overlap. Without
/// this proof the outgoing save could overwrite bytes the incoming restore is
/// about to consume when ownership composition accidentally aliases threads.
@_semantics("tarwin.context.any")
public func x64XSaveStorageDisjoint(
  firstAddress: UInt64, firstCount: Int,
  secondAddress: UInt64, secondCount: Int
) -> Bool {
  guard firstCount >= 0, secondCount >= 0,
    firstAddress != 0, secondAddress != 0,
    firstAddress <= UInt64.max - UInt64(firstCount),
    secondAddress <= UInt64.max - UInt64(secondCount)
  else { return false }
  return x64StorageSpansDisjoint(
    firstAddress, firstAddress + UInt64(firstCount),
    secondAddress, secondAddress + UInt64(secondCount))
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_context_switch_xsave")
  @_semantics("tarwin.context.any")
  private func contextSwitchXSave(
    _ save: UInt64, _ restore: UInt64,
    _ saveStorage: UInt64, _ restoreStorage: UInt64,
    _ mask: UInt64
  )

  @_extern(c, "tarwin_x64_context_switch_process_xsave")
  @_semantics("tarwin.context.any")
  private func contextSwitchProcessXSave(
    _ save: UInt64, _ restore: UInt64,
    _ saveStorage: UInt64, _ restoreStorage: UInt64,
    _ mask: UInt64
  )

  @_semantics("tarwin.context.any")
  private func validAVX512SwitchOperands(
    save: UInt64, restore: UInt64,
    saveStorage: UInt64, saveStorageCount: Int,
    restoreStorage: UInt64, restoreStorageCount: Int,
    layout: X64AVX512StorageLayout, la57: Bool
  ) -> Bool {
    save != 0 && restore != 0
      && save & UInt64(X64MachineContextLayout.alignment - 1) == 0
      && restore & UInt64(X64MachineContextLayout.alignment - 1) == 0
      && layout.validStorage(address: saveStorage, count: saveStorageCount)
      && layout.validStorage(address: restoreStorage, count: restoreStorageCount)
      && x64XSaveStorageDisjoint(
        firstAddress: saveStorage, firstCount: saveStorageCount,
        secondAddress: restoreStorage, secondCount: restoreStorageCount)
      && x64CanonicalKernelAddress(save, la57: la57)
      && x64CanonicalKernelAddress(restore, la57: la57)
      && x64CanonicalKernelAddress(saveStorage, la57: la57)
      && x64CanonicalKernelAddress(restoreStorage, la57: la57)
  }

  /// Switch every eager x87/SSE/AVX/AVX-512 component in one privileged
  /// transition. Before an image is first restored it must be zero except for
  /// the architectural reset MXCSR value `0x1f80` at legacy-image byte 24: a
  /// zero XSTATE_BV initializes x87, XMM, AVX and AVX-512 component state, but
  /// standard-form XRSTOR still loads MXCSR from the legacy image. The
  /// composition chooses this primitive machine-wide when it exposes AVX state
  /// wider than AVX2; choosing the baseline primitive for one thread and this
  /// primitive for another would split the register file. AMX remains lazy and
  /// is deliberately outside the mask.
  @_semantics("tarwin.context.any")
  @unsafe public func switchX64MachineContextAVX512(
    save: UInt64, restore: UInt64,
    saveStorage: UInt64, saveStorageCount: Int,
    restoreStorage: UInt64, restoreStorageCount: Int,
    layout: X64AVX512StorageLayout, la57: Bool = false
  ) -> Bool {
    guard validAVX512SwitchOperands(
      save: save, restore: restore,
      saveStorage: saveStorage, saveStorageCount: saveStorageCount,
      restoreStorage: restoreStorage, restoreStorageCount: restoreStorageCount,
      layout: layout, la57: la57)
    else { return false }
    contextSwitchXSave(
      save, restore, saveStorage, restoreStorage, x64XSaveEagerAVX512Mask)
    return true
  }

  /// Complete eager-vector switch across a process boundary. When the job
  /// identity changes, the assembly writes IBPB immediately before the same
  /// integer/CET/XSAVE transition; unknown identities are boundaries. As with
  /// the baseline form, lack of machine IBPB evidence fails closed rather than
  /// executing an architecturally undefined MSR write.
  @_semantics("tarwin.context.any")
  @unsafe public func switchX64MachineContextAVX512BetweenJobs(
    save: UInt64, restore: UInt64,
    saveStorage: UInt64, saveStorageCount: Int,
    restoreStorage: UInt64, restoreStorageCount: Int,
    layout: X64AVX512StorageLayout, la57: Bool = false,
    fromJob: UInt64, toJob: UInt64, ibpbAvailable: Bool
  ) -> Bool {
    guard validAVX512SwitchOperands(
      save: save, restore: restore,
      saveStorage: saveStorage, saveStorageCount: saveStorageCount,
      restoreStorage: restoreStorage, restoreStorageCount: restoreStorageCount,
      layout: layout, la57: la57)
    else { return false }
    if x64ProcessPredictionBarrierRequired(fromJob: fromJob, toJob: toJob) {
      guard ibpbAvailable else { return false }
      contextSwitchProcessXSave(
        save, restore, saveStorage, restoreStorage, x64XSaveEagerAVX512Mask)
    } else {
      contextSwitchXSave(
        save, restore, saveStorage, restoreStorage, x64XSaveEagerAVX512Mask)
    }
    return true
  }
#endif

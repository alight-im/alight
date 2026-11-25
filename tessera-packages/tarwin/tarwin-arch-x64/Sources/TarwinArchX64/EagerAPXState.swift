/// APX extended general-purpose registers across a context switch (Tarwin
/// section 5.1: APX is used when present; decision AX-061).
///
/// APX adds R16...R31. They are general registers of the thread, so they
/// are eager state (section 12.10), but the kernel image is built for
/// `x64.v3` and never names them: between a thread's entry to the kernel
/// and its return they still hold the thread's values. Only a switch to
/// another thread has to move them, and it does so as XSAVE component 19 of
/// the thread's extended image, together with the vector state.
public enum X64APXState {
  /// The XSAVE state component of R16...R31.
  public static let component: UInt8 = 19
  /// Sixteen 64-bit registers.
  public static let bytes: UInt64 = 128
  public static let firstRegister: UInt8 = 16
  public static let lastRegister: UInt8 = 31
}

public let x64XSaveAPXComponentMask: UInt64 = UInt64(1) << UInt64(X64APXState.component)

/// What CPUID says about APX on one CPU.
public struct X64APXMachineEvidence: Equatable, Sendable {
  /// CPUID.7.1:EDX[21], APX_F: the instructions and the registers.
  public let foundation: Bool
  /// CPUID.D.0:EAX[19]: XCR0 can enable the registers' state component.
  public let xsaveComponent: Bool

  /// Whether the registers can be given to user code and switched.
  @_semantics("tarwin.context.any")
  public var usableEagerState: Bool { foundation && xsaveComponent }

  @_semantics("tarwin.context.any")
  public init(cpuid7Subleaf1EDX: UInt64, xcr0ValidLow32: UInt64) {
    foundation = cpuid7Subleaf1EDX & (UInt64(1) << 21) != 0
    xsaveComponent = xcr0ValidLow32 & x64XSaveAPXComponentMask != 0
  }
}

/// Whether XCR0 enables R16...R31.
@_semantics("tarwin.context.any")
public func x64XCR0APXEnabled(_ value: UInt64) -> Bool {
  value & x64XSaveAPXComponentMask != 0
}

/// The XCR0 value that enables R16...R31 on a CPU whose CPUID proves APX.
/// Every other component stays as it is. Nil where the CPU has no APX, the
/// x87/SSE/AVX components are not all enabled, or the reserved bit 63 is
/// set. The MPX components share the registers' storage and cannot be
/// enabled with them; Tarwin never enables MPX, so their presence is a
/// misconfigured machine and is refused too.
@_semantics("tarwin.context.any")
public func x64XCR0APXMachineValue(
  current: UInt64, evidence: X64APXMachineEvidence
) -> UInt64? {
  guard evidence.usableEagerState,
    current & x64XSaveOrdinaryComponentMask == x64XSaveOrdinaryComponentMask,
    current & (UInt64(1) << 63) == 0,
    current & 0x18 == 0
  else { return nil }
  return current | x64XSaveAPXComponentMask
}

/// The standard-format XSAVE image of a thread on a machine that gives user
/// code R16...R31: the x87/SSE/AVX prefix, the APX component, and the
/// AVX-512 components where the machine exposes those too. The APX offset
/// is CPUID.D.19:EBX and its size CPUID.D.19:EAX.
public struct X64APXStorageLayout: Equatable, Sendable {
  public static let alignment = 64

  public let apxOffset: UInt64
  /// The AVX-512 components of the same image, where they are switched.
  public let avx512: X64AVX512StorageLayout?
  public let storageBytes: UInt64

  @_semantics("tarwin.context.any")
  public init?(apxSize: UInt64, apxOffset: UInt64, avx512: X64AVX512StorageLayout? = nil) {
    guard apxSize == X64APXState.bytes,
      apxOffset >= X64AVX512StorageLayout.fixedPrefixBytes,
      apxOffset & UInt64(Self.alignment - 1) == 0,
      apxOffset <= UInt64.max - apxSize
    else { return nil }
    let end = apxOffset + apxSize
    var bytes = end
    if let avx512 {
      guard
        x64StorageSpansDisjoint(
          apxOffset, end, avx512.opmaskOffset,
          avx512.opmaskOffset + X64AVX512StorageLayout.opmaskBytes),
        x64StorageSpansDisjoint(
          apxOffset, end, avx512.zmmHi256Offset,
          avx512.zmmHi256Offset + X64AVX512StorageLayout.zmmHi256Bytes),
        x64StorageSpansDisjoint(
          apxOffset, end, avx512.hi16ZMMOffset,
          avx512.hi16ZMMOffset + X64AVX512StorageLayout.hi16ZMMBytes)
      else { return nil }
      if avx512.storageBytes > bytes { bytes = avx512.storageBytes }
    }
    self.apxOffset = apxOffset
    self.avx512 = avx512
    storageBytes = bytes
  }

  /// The components one switch saves and restores: everything eager.
  @_semantics("tarwin.context.any")
  public var mask: UInt64 {
    x64XSaveOrdinaryComponentMask | x64XSaveAPXComponentMask
      | (avx512 == nil ? 0 : x64XSaveAVX512ComponentMask)
  }

  /// One pinned image: 64-byte aligned and long enough for every component.
  @_semantics("tarwin.context.any")
  public func validStorage(address: UInt64, count: Int) -> Bool {
    count >= 0 && UInt64(count) >= storageBytes
      && address != 0 && address & UInt64(Self.alignment - 1) == 0
  }

  /// Byte offset of XSTATE_BV in the image's header.
  @_semantics("tarwin.context.any")
  static var stateBitmapOffset: Int { 512 }

  // Invariant: Only `register` and `setRegister` call this, after
  // `validStorage` proved a nonzero 64-byte-aligned address with
  // `storageBytes` bytes behind it in the caller's buffer, with the header's
  // XSTATE_BV offset or a multiple-of-eight offset inside the APX component,
  // all below `storageBytes`. The caller of those functions vouches that the
  // thread owning the image is not running.
  @_semantics("tarwin.context.any")
  private func loadWord(_ address: UInt, _ offset: Int) -> UInt64 {
    UInt64(
      littleEndian: unsafe UnsafeRawPointer(bitPattern: address)!.load(
        fromByteOffset: offset, as: UInt64.self))
  }

  // Invariant: Only `setRegister` calls this, under the conditions of
  // `loadWord` and with the image exclusively held by its caller.
  @_semantics("tarwin.context.any")
  private func storeWord(_ address: UInt, _ offset: Int, _ value: UInt64) {
    unsafe UnsafeMutableRawPointer(bitPattern: address)!.storeBytes(
      of: value.littleEndian, toByteOffset: offset, as: UInt64.self)
  }

  /// R16...R31 of a thread that is not running, from its image (thread
  /// state for a debugger or a crash report). A component the image does
  /// not hold is in its initial state: zero. Nil for another register or
  /// for memory that is not an aligned image of the layout's size.
  @_semantics("tarwin.context.any")
  public func register(_ number: UInt8, in image: UnsafeRawBufferPointer) -> UInt64? {
    let base = UInt(bitPattern: image.baseAddress)
    guard number >= X64APXState.firstRegister, number <= X64APXState.lastRegister,
      validStorage(address: UInt64(base), count: image.count)
    else { return nil }
    guard loadWord(base, Self.stateBitmapOffset) & x64XSaveAPXComponentMask != 0 else { return 0 }
    return loadWord(base, Int(apxOffset) + 8 * Int(number - X64APXState.firstRegister))
  }

  /// Set one of R16...R31 of a thread that is not running. Where the image
  /// did not hold the component, the other fifteen registers become
  /// explicit zeros, which is what they were. False, and nothing written,
  /// for another register or for memory that is not an aligned image of
  /// the layout's size.
  @_semantics("tarwin.context.any")
  public func setRegister(
    _ number: UInt8, to value: UInt64, in image: UnsafeMutableRawBufferPointer
  ) -> Bool {
    let base = UInt(bitPattern: image.baseAddress)
    guard number >= X64APXState.firstRegister, number <= X64APXState.lastRegister,
      validStorage(address: UInt64(base), count: image.count)
    else { return false }
    let present = loadWord(base, Self.stateBitmapOffset)
    if present & x64XSaveAPXComponentMask == 0 {
      var index = 0
      while index < Int(X64APXState.bytes) {
        storeWord(base, Int(apxOffset) + index, 0)
        index += 8
      }
      storeWord(base, Self.stateBitmapOffset, present | x64XSaveAPXComponentMask)
    }
    storeWord(base, Int(apxOffset) + 8 * Int(number - X64APXState.firstRegister), value)
    return true
  }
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
  private func validAPXSwitchOperands(
    save: UInt64, restore: UInt64,
    saveStorage: UInt64, saveStorageCount: Int,
    restoreStorage: UInt64, restoreStorageCount: Int,
    layout: X64APXStorageLayout, la57: Bool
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

  /// The context switch of a machine that gives user code R16...R31: the
  /// callee-saved integer state and the CET handoff of the ordinary switch,
  /// and every eager XSAVE component (x87, SSE, AVX, APX, and the AVX-512
  /// components where `layout` has them) in the same privileged transition.
  /// A composition that enables APX in XCR0 uses this switch for every
  /// thread; both images are zeroed before their first use, so a new thread
  /// starts with R16...R31 zero and never with another thread's values.
  /// False, and nothing switched, for operands that are not two aligned
  /// kernel contexts and two disjoint images of `layout`'s size.
  @_semantics("tarwin.context.any")
  @unsafe public func switchX64MachineContextAPX(
    save: UInt64, restore: UInt64,
    saveStorage: UInt64, saveStorageCount: Int,
    restoreStorage: UInt64, restoreStorageCount: Int,
    layout: X64APXStorageLayout, la57: Bool = false
  ) -> Bool {
    guard validAPXSwitchOperands(
      save: save, restore: restore,
      saveStorage: saveStorage, saveStorageCount: saveStorageCount,
      restoreStorage: restoreStorage, restoreStorageCount: restoreStorageCount,
      layout: layout, la57: la57)
    else { return false }
    contextSwitchXSave(save, restore, saveStorage, restoreStorage, layout.mask)
    return true
  }

  /// The same switch across a process boundary: where the job changes (or
  /// either is unknown) IBPB is written first, and a machine without IBPB
  /// evidence is refused, as in the baseline form.
  @_semantics("tarwin.context.any")
  @unsafe public func switchX64MachineContextAPXBetweenJobs(
    save: UInt64, restore: UInt64,
    saveStorage: UInt64, saveStorageCount: Int,
    restoreStorage: UInt64, restoreStorageCount: Int,
    layout: X64APXStorageLayout, la57: Bool = false,
    fromJob: UInt64, toJob: UInt64, ibpbAvailable: Bool
  ) -> Bool {
    guard validAPXSwitchOperands(
      save: save, restore: restore,
      saveStorage: saveStorage, saveStorageCount: saveStorageCount,
      restoreStorage: restoreStorage, restoreStorageCount: restoreStorageCount,
      layout: layout, la57: la57)
    else { return false }
    if x64ProcessPredictionBarrierRequired(fromJob: fromJob, toJob: toJob) {
      guard ibpbAvailable else { return false }
      contextSwitchProcessXSave(save, restore, saveStorage, restoreStorage, layout.mask)
    } else {
      contextSwitchXSave(save, restore, saveStorage, restoreStorage, layout.mask)
    }
    return true
  }
#endif

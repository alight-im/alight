/// Guest AdvSIMD/floating-point transfer state.
///
/// The base aarch64 vector register file is exact fixed-size state: q0...q31
/// in order, then FPCR and FPSR. This is deliberately the architecture's
/// 528-byte register image, the same shape the standalone copy assembly uses,
/// rather than a word-expanded migration encoding. Scalable-vector z/p/FFR,
/// streaming-SME and ZA/ZT state are separate optional units: their dynamic
/// layouts live in `ScalableVectorState.swift` and are never silently folded
/// into this base image.
public enum ArmGuestVectorStateLayout {
  public static let vectors = 0
  public static let vectorBytes = 512
  public static let fpcr = 512
  public static let fpsr = 520
  public static let byteCount = 528
  public static let wordCount = 66
  public static let alignment = 16

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int) -> Bool {
    count == byteCount && address != 0 && address & UInt64(alignment - 1) == 0
  }
}

/// Defined FPCR bits in Tarwin's exposed aarch64 profile. The mask covers
/// the base rounding, flush, denormal and exception-trap controls and the
/// FEAT_AFP NEP/AH/FIZ bits. Reserved bits are rejected rather than carried
/// as state whose meaning a target machine cannot reproduce.
public let armGuestVectorFPCRMask: UInt64 = 0x07c8_9f00 | 7

/// Defined FPSR bits: the cumulative exception flags, IDC and QC. Every
/// vector-register byte is arbitrary architectural data, but a control or
/// status word outside this mask is not reproducible base vector state.
public let armGuestVectorFPSRMask: UInt64 = 0x0800_009f

/// True when the control words of one image are loadable base architectural
/// state. FPCR and FPSR live in the low halves of their sixty-four-bit
/// transfer words; the high halves are reserved zero.
@_semantics("tarwin.context.any")
public func armGuestVectorControlValid(fpcr: UInt64, fpsr: UInt64) -> Bool {
  fpcr & ~armGuestVectorFPCRMask == 0 && fpsr & ~armGuestVectorFPSRMask == 0
}

/// True when `image` is one exact base vector transfer image. Validation is
/// deliberately shallow for vector bytes: every q-register bit pattern is
/// architectural data and must migrate bit for bit.
@_semantics("tarwin.context.any")
public func armGuestVectorImageValid(_ image: UnsafeRawBufferPointer) -> Bool {
  guard image.count == ArmGuestVectorStateLayout.byteCount else { return false }
  return armGuestVectorControlValid(
    fpcr: unsafe image.loadUnaligned(
      fromByteOffset: ArmGuestVectorStateLayout.fpcr, as: UInt64.self),
    fpsr: unsafe image.loadUnaligned(
      fromByteOffset: ArmGuestVectorStateLayout.fpsr, as: UInt64.self))
}

/// Write the architectural reset base vector state: every q register, FPCR
/// and FPSR zero. Zero FPCR is round-to-nearest-even, no flush-to-zero and no
/// trapped exceptions; zero FPSR carries no accrued exception.
@_semantics("tarwin.context.any")
@unsafe public func resetArmGuestVectorState(
  into image: UnsafeMutableRawBufferPointer
) -> Bool {
  guard image.count == ArmGuestVectorStateLayout.byteCount,
    let base = image.baseAddress,
    ArmGuestVectorStateLayout.validStorage(
      address: UInt64(UInt(bitPattern: base)), count: image.count)
  else { return false }
  for offset in 0..<ArmGuestVectorStateLayout.byteCount { unsafe image[offset] = 0 }
  return true
}

/// Whether two transfer images cannot overlap. The host image is written
/// before the guest image is installed and the guest image is written before
/// the host image is restored, so aliasing would destroy one side of the
/// exact bracket.
@_semantics("tarwin.context.any")
public func armGuestVectorImagesDisjoint(
  _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
) -> Bool {
  guard let firstBase = first.baseAddress, let secondBase = second.baseAddress,
    first.count >= 0, second.count >= 0
  else { return false }
  let firstAddress = UInt64(UInt(bitPattern: firstBase))
  let secondAddress = UInt64(UInt(bitPattern: secondBase))
  guard firstAddress <= UInt64.max - UInt64(first.count),
    secondAddress <= UInt64.max - UInt64(second.count)
  else { return false }
  let firstEnd = firstAddress + UInt64(first.count)
  let secondEnd = secondAddress + UInt64(second.count)
  return firstEnd <= secondAddress || secondEnd <= firstAddress
}

// Invariant: The caller proved the two ranges disjoint and at least
// `byteCount` long. The copy is architectural byte state, not typed Swift
// object memory. The caller owns both ranges for the duration of the copy.
@_semantics("tarwin.context.any")
private func armGuestVectorTransferCopy(
  from source: UnsafeRawBufferPointer,
  sourceOffset: Int,
  into destination: UnsafeMutableRawBufferPointer,
  destinationOffset: Int,
  byteCount: Int
) {
  guard byteCount != 0,
    let sourceBase = source.baseAddress,
    let destinationBase = destination.baseAddress
  else { return }
  unsafe destinationBase.advanced(by: destinationOffset).copyMemory(
    from: sourceBase.advanced(by: sourceOffset), byteCount: byteCount)
}

/// Export the base AdvSIMD/floating-point state of a stopped vCPU's machine
/// context into the canonical transfer image. This is deliberately a memory
/// transformation: the saved context owns the vCPU state, while the live CPU
/// may be running an unrelated thread. Integer, shadow-stack, memory-tag and
/// optional scalable-vector state outside the base q0...q31/FPCR/FPSR unit is
/// not part of the image.
// Invariant: Both exact storage shapes and disjointness are proved before
// the first write. The copied vector range is exactly 512 bytes inside both
// layouts, and each control word lands at its architecture-owned offset. The
// caller owns the stopped context and destination image exclusively.
@_semantics("tarwin.context.any")
@unsafe public func exportArmGuestVectorState(
  from machineContext: UnsafeRawBufferPointer,
  into image: UnsafeMutableRawBufferPointer
) -> Bool {
  guard machineContext.count >= ArmMachineContextLayout.size,
    image.count == ArmGuestVectorStateLayout.byteCount,
    let contextBase = machineContext.baseAddress,
    let imageBase = image.baseAddress,
    ArmMachineContextLayout.validStorage(
      address: UInt64(UInt(bitPattern: contextBase)), count: machineContext.count),
    ArmGuestVectorStateLayout.validStorage(
      address: UInt64(UInt(bitPattern: imageBase)), count: image.count),
    unsafe armGuestVectorImagesDisjoint(
      machineContext, UnsafeRawBufferPointer(image))
  else { return false }

  let fpcr = unsafe machineContext.loadUnaligned(
    fromByteOffset: ArmMachineContextLayout.fpcr, as: UInt64.self)
  let fpsr = unsafe machineContext.loadUnaligned(
    fromByteOffset: ArmMachineContextLayout.fpsr, as: UInt64.self)
  guard armGuestVectorControlValid(fpcr: fpcr, fpsr: fpsr) else { return false }

  unsafe armGuestVectorTransferCopy(
    from: machineContext, sourceOffset: ArmMachineContextLayout.vectors,
    into: image, destinationOffset: ArmGuestVectorStateLayout.vectors,
    byteCount: ArmGuestVectorStateLayout.vectorBytes)
  unsafe imageBase.storeBytes(
    of: fpcr, toByteOffset: ArmGuestVectorStateLayout.fpcr, as: UInt64.self)
  unsafe imageBase.storeBytes(
    of: fpsr, toByteOffset: ArmGuestVectorStateLayout.fpsr, as: UInt64.self)
  return unsafe armGuestVectorImageValid(UnsafeRawBufferPointer(image))
}

/// Install one validated base vector transfer image into the corresponding
/// fields of a stopped vCPU's machine context. Every integer, program,
/// shadow-stack, memory-tag and optional scalable-vector field outside that
/// unit is preserved exactly. Complete-image validation precedes the first
/// write, so malformed migration input cannot produce a half-updated context.
// Invariant: Both exact storage shapes, disjointness and control validity
// are proved before the first write. The copied vector range is exactly 512
// bytes inside both layouts, and each control word lands at its architecture
// owned offset. The caller owns the stopped context exclusively.
@_semantics("tarwin.context.any")
@unsafe public func installArmGuestVectorState(
  _ image: UnsafeRawBufferPointer,
  into machineContext: UnsafeMutableRawBufferPointer
) -> Bool {
  guard machineContext.count >= ArmMachineContextLayout.size,
    let contextBase = machineContext.baseAddress,
    let imageBase = image.baseAddress,
    ArmMachineContextLayout.validStorage(
      address: UInt64(UInt(bitPattern: contextBase)), count: machineContext.count),
    ArmGuestVectorStateLayout.validStorage(
      address: UInt64(UInt(bitPattern: imageBase)), count: image.count),
    unsafe armGuestVectorImagesDisjoint(image, UnsafeRawBufferPointer(machineContext)),
    unsafe armGuestVectorImageValid(image)
  else { return false }

  unsafe armGuestVectorTransferCopy(
    from: image, sourceOffset: ArmGuestVectorStateLayout.vectors,
    into: machineContext, destinationOffset: ArmMachineContextLayout.vectors,
    byteCount: ArmGuestVectorStateLayout.vectorBytes)
  let fpcr = unsafe image.loadUnaligned(
    fromByteOffset: ArmGuestVectorStateLayout.fpcr, as: UInt64.self)
  let fpsr = unsafe image.loadUnaligned(
    fromByteOffset: ArmGuestVectorStateLayout.fpsr, as: UInt64.self)
  unsafe contextBase.storeBytes(
    of: fpcr, toByteOffset: ArmMachineContextLayout.fpcr, as: UInt64.self)
  unsafe contextBase.storeBytes(
    of: fpsr, toByteOffset: ArmMachineContextLayout.fpsr, as: UInt64.self)
  return true
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_fp_save")
  @_semantics("tarwin.context.any")
  private func guestVectorSave(_ storage: UInt64)

  @_extern(c, "tarwin_aarch64_fp_restore")
  @_semantics("tarwin.context.any")
  private func guestVectorRestore(_ storage: UInt64)

  // Invariant: `validStorage` has proved one aligned 528-byte pinned image at
  // a nonzero address. The assembly copy writes or reads exactly that shape.
  // The caller owns the image and the interrupt exclusion of the live lane.
  @_semantics("tarwin.context.any")
  private func armGuestVectorImageAddress(
    _ image: UnsafeRawBufferPointer
  ) -> UInt64? {
    guard let base = image.baseAddress else { return nil }
    let address = UInt64(UInt(bitPattern: base))
    return ArmGuestVectorStateLayout.validStorage(address: address, count: image.count)
      ? address : nil
  }

  /// Capture the live base q0...q31/FPCR/FPSR state of the current CPU. The
  /// caller owns interrupt exclusion and the execution lane whose registers
  /// are live. This primitive does not switch scalable-vector or SME state.
  @_semantics("tarwin.context.any")
  @unsafe public func captureArmGuestVectorState(
    into image: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let address = unsafe armGuestVectorImageAddress(UnsafeRawBufferPointer(image))
    else { return false }
    guestVectorSave(address)
    return true
  }

  /// Install one validated base vector transfer image as the live state of
  /// the current CPU. Validation precedes the copy so malformed migration
  /// input cannot become guest control state. This primitive does not switch
  /// scalable-vector or SME state.
  @_semantics("tarwin.context.any")
  @unsafe public func installArmGuestVectorState(
    _ image: UnsafeRawBufferPointer
  ) -> Bool {
    guard let address = unsafe armGuestVectorImageAddress(image),
      unsafe armGuestVectorImageValid(image)
    else { return false }
    guestVectorRestore(address)
    return true
  }

  // Invariant: The address was validated by `armGuestVectorImageAddress` and
  // the image was captured from this CPU, so its control words are already
  // architectural hardware state. This restore is only for the host half of
  // one exact bracket, never for untrusted migration input.
  @_semantics("tarwin.context.any")
  @unsafe private func armRestoreCapturedVectorState(_ image: UnsafeRawBufferPointer) {
    if let address = unsafe armGuestVectorImageAddress(image) { guestVectorRestore(address) }
  }

  /// Run an AArch64 guest with its base AdvSIMD/floating-point state
  /// installed. `hostImage` and `guestImage` are caller-pinned, disjoint
  /// 528-byte transfer images. The host state is captured first, the
  /// validated guest image is live across the guest run, the exit state is
  /// captured back into `guestImage`, and the captured host state is restored
  /// before this wrapper returns.
  ///
  /// This is only the base vector bracket. A machine that exposes SVE2 or
  /// SME2 to the guest must compose the corresponding scalable-vector capture
  /// and install brackets of `GuestScalableVectorState.swift` around the same
  /// run; this wrapper neither infers nor replaces that optional-state
  /// ownership. `.refused` means no guest instruction ran.
  @_semantics("tarwin.context.any")
  @unsafe public func armRunGuestWithVectorState(
    state: UnsafeMutableBufferPointer<UInt64>,
    hostImage: UnsafeMutableRawBufferPointer,
    guestImage: UnsafeMutableRawBufferPointer
  ) -> ArmGuestRunOutcome {
    guard unsafe armGuestVectorImagesDisjoint(
      UnsafeRawBufferPointer(hostImage), UnsafeRawBufferPointer(guestImage)),
      unsafe armGuestVectorImageValid(UnsafeRawBufferPointer(guestImage)),
      unsafe captureArmGuestVectorState(into: hostImage)
    else { return .refused }
    guard unsafe installArmGuestVectorState(UnsafeRawBufferPointer(guestImage))
    else { return .refused }
    let outcome = unsafe armRunGuest(state: state)
    _ = unsafe captureArmGuestVectorState(into: guestImage)
    unsafe armRestoreCapturedVectorState(UnsafeRawBufferPointer(hostImage))
    return outcome
  }
#endif

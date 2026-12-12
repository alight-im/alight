/// Guest floating-point/vector transfer state in the processor's
/// standard-format XSAVE image.
///
/// Tarwin's x64 hypervisor contract gives a guest only x87, SSE, AVX and the
/// three AVX-512 user components. MPX, protection-key, AMX, APX and every
/// supervisor component are outside that contract. The transfer image is
/// nevertheless the architecture's own standard format rather than a second
/// register encoding: bytes zero through 511 are the legacy region, bytes
/// 512 through 575 the XSAVE header, and every enabled dynamic component
/// stays at its CPUID-enumerated standard-format offset. The fixed 4 KiB
/// image is large enough for every component the contract can offer.
public enum X64GuestVectorStateLayout {
  public static let legacyBytes = 512
  public static let stateBitmap = 512
  public static let compactionBitmap = 520
  public static let reservedHeader = 528
  public static let headerEnd = 576
  public static let mxcsr = 24
  public static let byteCount = 4096
  public static let wordCount = 512
  public static let alignment = 64

  /// XCR0 components the guest contract may offer: x87, SSE, AVX, opmask,
  /// ZMM_Hi256 and Hi16_ZMM.
  public static let offerableComponents: UInt64 = 0xe7

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int) -> Bool {
    count == byteCount && address != 0 && address & UInt64(alignment - 1) == 0
  }
}

/// Machine evidence needed to interpret one guest XSAVE transfer image.
/// `components` is the intersection offered to this guest, `areaBytes` the
/// CPUID leaf-D standard-format area size for exactly those components, and
/// `mxcsrMask` the processor's MXCSR_MASK. The layout itself is architectural;
/// these facts are machine evidence because component presence, the end of
/// the standard area and the accepted MXCSR bits are not constants.
public struct X64GuestVectorCapabilities: Equatable, Sendable {
  public let components: UInt64
  public let areaBytes: Int
  public let mxcsrMask: UInt32

  @_semantics("tarwin.context.any")
  public init?(components: UInt64, areaBytes: Int, mxcsrMask: UInt32) {
    guard components & ~X64GuestVectorStateLayout.offerableComponents == 0,
      components & 1 != 0,
      components & 4 == 0 || components & 2 != 0
    else { return nil }
    let avx512 = components & 0xe0
    guard avx512 == 0 || (avx512 == 0xe0 && components & 4 != 0) else { return nil }

    // Fixed lower bounds of the architectural component sizes. CPUID may
    // place padding before or between components, but cannot make a valid
    // standard area smaller than the components themselves.
    var minimum = X64GuestVectorStateLayout.headerEnd
    if components & 4 != 0 { minimum += 256 }
    if components & 0x20 != 0 { minimum += 64 }
    if components & 0x40 != 0 { minimum += 512 }
    if components & 0x80 != 0 { minimum += 1024 }
    guard areaBytes >= minimum,
      areaBytes <= X64GuestVectorStateLayout.byteCount
    else { return nil }

    self.components = components
    self.areaBytes = areaBytes
    self.mxcsrMask = mxcsrMask
  }
}

/// True when `xcr0` is a guest control value inside the offered component
/// closure. x87 is mandatory, AVX requires SSE, and the three AVX-512
/// components are all present or all absent.
@_semantics("tarwin.context.any")
public func x64GuestVectorControlValid(
  _ xcr0: UInt64, capabilities: X64GuestVectorCapabilities
) -> Bool {
  guard xcr0 & 1 != 0, xcr0 & ~capabilities.components == 0,
    xcr0 & 4 == 0 || xcr0 & 2 != 0
  else { return false }
  let avx512 = xcr0 & 0xe0
  return avx512 == 0 || (avx512 == 0xe0 && xcr0 & 4 != 0)
}

// Invariant: `image.count` is exactly `X64GuestVectorStateLayout.byteCount`
// and every call site has proved that count before calling. The loop writes
// only in-range bytes. The caller owns the image exclusively.
@_semantics("tarwin.context.any")
private func x64ZeroGuestVectorImage(_ image: UnsafeMutableRawBufferPointer) {
  for offset in 0..<image.count { unsafe image[offset] = 0 }
}

/// Write the architectural reset floating-point/vector state as a transfer
/// image. XSTATE_BV is zero, so XRSTOR initializes component register state;
/// standard-form XRSTOR still consumes MXCSR from the legacy image, so that
/// field carries the architectural reset value rather than inheriting zeroed
/// exception-mask meaning by accident.
@_semantics("tarwin.context.any")
@unsafe public func resetX64GuestVectorState(
  into image: UnsafeMutableRawBufferPointer
) -> Bool {
  guard image.count == X64GuestVectorStateLayout.byteCount,
    let base = image.baseAddress,
    X64GuestVectorStateLayout.validStorage(
      address: UInt64(UInt(bitPattern: base)), count: image.count)
  else { return false }
  unsafe x64ZeroGuestVectorImage(image)
  unsafe base.storeBytes(
    of: UInt32(0x1f80), toByteOffset: X64GuestVectorStateLayout.mxcsr, as: UInt32.self)
  return true
}

// Invariant: `area.count` is at least `capabilities.areaBytes`, and the
// capability constructor has already proved that value is at least the XSAVE
// header end. Every byte indexed here is therefore inside the caller's area.
@_semantics("tarwin.context.any")
private func x64GuestVectorAreaValid(
  _ area: UnsafeRawBufferPointer,
  capabilities: X64GuestVectorCapabilities
) -> Bool {
  guard area.count >= capabilities.areaBytes,
    unsafe area.loadUnaligned(
      fromByteOffset: X64GuestVectorStateLayout.stateBitmap, as: UInt64.self)
      & ~capabilities.components == 0,
    unsafe area.loadUnaligned(
      fromByteOffset: X64GuestVectorStateLayout.compactionBitmap, as: UInt64.self) == 0
  else { return false }

  for offset in X64GuestVectorStateLayout.reservedHeader..<X64GuestVectorStateLayout.headerEnd {
    guard unsafe area[offset] == 0 else { return false }
  }
  if capabilities.components & 6 != 0 {
    let mxcsr = unsafe area.loadUnaligned(
      fromByteOffset: X64GuestVectorStateLayout.mxcsr, as: UInt32.self)
    guard mxcsr & ~capabilities.mxcsrMask == 0 else { return false }
  }
  return true
}

/// True when XRSTOR with the offered components enabled can load `image`
/// without faulting and no byte outside the CPUID-enumerated standard area
/// carries hidden state. The header must be standard format, its present
/// bitmap cannot name a component the guest was not offered, every reserved
/// header byte is zero, MXCSR names only bits the processor accepts, and the
/// fixed tail beyond the machine's area is zero. Component register bytes
/// inside the area are copied exactly: no bit pattern there is malformed
/// architectural vector data.
@_semantics("tarwin.context.any")
public func x64GuestVectorImageValid(
  _ image: UnsafeRawBufferPointer,
  capabilities: X64GuestVectorCapabilities
) -> Bool {
  guard image.count == X64GuestVectorStateLayout.byteCount,
    unsafe x64GuestVectorAreaValid(image, capabilities: capabilities)
  else { return false }
  for offset in capabilities.areaBytes..<X64GuestVectorStateLayout.byteCount {
    guard unsafe image[offset] == 0 else { return false }
  }
  return true
}

/// Whether two transfer images cannot overlap. A host and guest image that
/// alias would make the entry bracket destroy the state it is required to
/// restore, so overlap is malformed composition input rather than a copy.
@_semantics("tarwin.context.any")
public func x64GuestVectorImagesDisjoint(
  _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
) -> Bool {
  guard let firstBase = first.baseAddress, let secondBase = second.baseAddress else {
    return false
  }
  return x64XSaveStorageDisjoint(
    firstAddress: UInt64(UInt(bitPattern: firstBase)), firstCount: first.count,
    secondAddress: UInt64(UInt(bitPattern: secondBase)), secondCount: second.count)
}

@_semantics("tarwin.context.any")
private func x64GuestVectorSavedAreaValid(
  address: UInt64, count: Int, capabilities: X64GuestVectorCapabilities
) -> Bool {
  address != 0 && address & UInt64(X64GuestVectorStateLayout.alignment - 1) == 0
    && count >= capabilities.areaBytes
}

// Invariant: The caller proved the two ranges disjoint and at least
// `byteCount` long. The copy is architectural byte state, not typed Swift
// object memory. The caller owns both ranges for the duration of the copy.
@_semantics("tarwin.context.any")
private func x64GuestVectorTransferCopy(
  from source: UnsafeRawBufferPointer,
  into destination: UnsafeMutableRawBufferPointer,
  byteCount: Int
) {
  guard byteCount != 0,
    let sourceBase = source.baseAddress,
    let destinationBase = destination.baseAddress
  else { return }
  unsafe destinationBase.copyMemory(from: sourceBase, byteCount: byteCount)
}

/// Export the saved standard-format vector area of a stopped vCPU into the
/// fixed canonical transfer image. x64 does not require the wider state to
/// live inside the integer machine-context block: baseline state may be the
/// block's embedded XSAVE area while AVX-512 state may be the separate eager
/// image chosen machine-wide. This function therefore operates on whichever
/// pinned standard-format saved area owns the stopped vCPU's offered vector
/// state. Bytes beyond that area in machine storage, including unrelated
/// machine components, are neither copied nor interpreted.
// Invariant: Both storage shapes, alignment and disjointness are proved
// before the first write. The destination is zeroed in full, then exactly
// `capabilities.areaBytes` are copied inside both ranges. The caller owns the
// stopped saved area and the destination image exclusively.
@_semantics("tarwin.context.any")
@unsafe public func exportX64GuestVectorState(
  from savedArea: UnsafeRawBufferPointer,
  into image: UnsafeMutableRawBufferPointer,
  capabilities: X64GuestVectorCapabilities
) -> Bool {
  guard let savedBase = savedArea.baseAddress,
    let imageBase = image.baseAddress,
    x64GuestVectorSavedAreaValid(
      address: UInt64(UInt(bitPattern: savedBase)), count: savedArea.count,
      capabilities: capabilities),
    X64GuestVectorStateLayout.validStorage(
      address: UInt64(UInt(bitPattern: imageBase)), count: image.count),
    unsafe x64GuestVectorImagesDisjoint(savedArea, UnsafeRawBufferPointer(image)),
    unsafe x64GuestVectorAreaValid(savedArea, capabilities: capabilities)
  else { return false }

  unsafe x64ZeroGuestVectorImage(image)
  unsafe x64GuestVectorTransferCopy(
    from: savedArea, into: image, byteCount: capabilities.areaBytes)
  return unsafe x64GuestVectorImageValid(
    UnsafeRawBufferPointer(image), capabilities: capabilities)
}

/// Install one validated transfer image into the pinned standard-format
/// saved vector area of a stopped vCPU. Bytes beyond the offered component
/// area in machine storage are preserved exactly, so unrelated machine state
/// cannot be destroyed by guest migration input. Validation precedes the
/// first write, leaving no half-updated vector area after refusal.
// Invariant: Both storage shapes, alignment and disjointness are proved
// before the first write, and complete-image validation has proved every
// control relation. Exactly `capabilities.areaBytes` are copied inside both
// ranges. The caller owns the stopped saved area exclusively.
@_semantics("tarwin.context.any")
@unsafe public func installX64GuestVectorState(
  _ image: UnsafeRawBufferPointer,
  into savedArea: UnsafeMutableRawBufferPointer,
  capabilities: X64GuestVectorCapabilities
) -> Bool {
  guard let savedBase = savedArea.baseAddress,
    x64GuestVectorSavedAreaValid(
      address: UInt64(UInt(bitPattern: savedBase)), count: savedArea.count,
      capabilities: capabilities),
    unsafe x64GuestVectorImagesDisjoint(image, UnsafeRawBufferPointer(savedArea)),
    unsafe x64GuestVectorImageValid(image, capabilities: capabilities)
  else { return false }

  unsafe x64GuestVectorTransferCopy(
    from: image, into: savedArea, byteCount: capabilities.areaBytes)
  return true
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_xsave_mask")
  @_semantics("tarwin.context.any")
  private func guestVectorXSave(_ storage: UInt64, _ mask: UInt64)

  @_extern(c, "tarwin_x64_xrstor_mask")
  @_semantics("tarwin.context.any")
  private func guestVectorXRestore(_ storage: UInt64, _ mask: UInt64)

  /// Capture the live x87/SSE/AVX/AVX-512 register state of the current CPU
  /// into one transfer image. The image is zeroed first so bytes beyond the
  /// machine's CPUID-enumerated standard area remain exact rather than
  /// whatever an earlier allocation or migration image left there. The caller
  /// owns interrupt exclusion and the execution lane whose registers are live.
  // Invariant: `validStorage` proves the exact aligned 4 KiB shape before the
  // assembly XSAVE writes at most `areaBytes` inside it. The zero loop writes
  // only in-range bytes. The caller of this `@unsafe` function owns the image.
  @_semantics("tarwin.context.any")
  @unsafe public func captureX64GuestVectorState(
    into image: UnsafeMutableRawBufferPointer,
    capabilities: X64GuestVectorCapabilities
  ) -> Bool {
    guard let base = image.baseAddress,
      X64GuestVectorStateLayout.validStorage(
        address: UInt64(UInt(bitPattern: base)), count: image.count)
    else { return false }
    unsafe x64ZeroGuestVectorImage(image)
    guestVectorXSave(UInt64(UInt(bitPattern: base)), capabilities.components)
    return true
  }

  /// Install one validated transfer image as the live vector state of the
  /// current CPU. Validation happens before XRSTOR, so malformed migration
  /// input cannot fault the kernel or partially reinterpret the image. The
  /// caller owns interrupt exclusion and must not return to another execution
  /// lane before restoring that lane's state.
  @_semantics("tarwin.context.any")
  @unsafe public func installX64GuestVectorState(
    _ image: UnsafeRawBufferPointer,
    capabilities: X64GuestVectorCapabilities
  ) -> Bool {
    guard let base = image.baseAddress,
      X64GuestVectorStateLayout.validStorage(
        address: UInt64(UInt(bitPattern: base)), count: image.count),
      unsafe x64GuestVectorImageValid(image, capabilities: capabilities)
    else { return false }
    guestVectorXRestore(UInt64(UInt(bitPattern: base)), capabilities.components)
    return true
  }

  /// Run an SVM guest with its complete offered vector state installed.
  /// `hostImage` and `guestImage` are caller-pinned, disjoint 4 KiB transfer
  /// images. The host's live state is captured first, the validated guest
  /// image is installed across VMRUN, the exit state is captured back into
  /// `guestImage`, and the host image is restored before this wrapper returns.
  /// False means no guest instruction ran, either because the ordinary SVM
  /// operands or vector images were malformed.
  ///
  /// The wrapper performs no allocation and no floating-point or vector work
  /// of its own. The caller holds the same interrupt exclusion required by
  /// `x64RunSVMGuest`; that exclusion is what makes the four-state bracket
  /// indivisible with respect to the host lane.
  @_semantics("tarwin.context.any")
  @unsafe public func x64RunSVMGuestWithVectorState(
    vmcbPhysical: UInt64, spills: UnsafeMutableBufferPointer<UInt64>,
    hostStatePhysical: UInt64, speculation: X64GuestSpeculationControl,
    hostImage: UnsafeMutableRawBufferPointer,
    guestImage: UnsafeMutableRawBufferPointer,
    capabilities: X64GuestVectorCapabilities
  ) -> Bool {
    guard unsafe x64GuestVectorImagesDisjoint(
      UnsafeRawBufferPointer(hostImage), UnsafeRawBufferPointer(guestImage)),
      unsafe x64GuestVectorImageValid(
        UnsafeRawBufferPointer(guestImage), capabilities: capabilities),
      unsafe captureX64GuestVectorState(into: hostImage, capabilities: capabilities)
    else { return false }
    guard unsafe installX64GuestVectorState(
      UnsafeRawBufferPointer(guestImage), capabilities: capabilities)
    else { return false }
    let ran = unsafe x64RunSVMGuest(
      vmcbPhysical: vmcbPhysical, spills: spills,
      hostStatePhysical: hostStatePhysical, speculation: speculation)
    _ = unsafe captureX64GuestVectorState(into: guestImage, capabilities: capabilities)
    _ = unsafe installX64GuestVectorState(
      UnsafeRawBufferPointer(hostImage), capabilities: capabilities)
    return ran
  }

  /// Run a VMX guest with the same exact host/guest vector-state bracket as
  /// `x64RunSVMGuestWithVectorState`. A failed VM entry did not run guest
  /// instructions, but the live registers are still captured back into the
  /// guest image before the host image is restored, preserving one exact
  /// ownership rule for every outcome.
  @_semantics("tarwin.context.any")
  @unsafe public func x64RunVMXGuestWithVectorState(
    spills: UnsafeMutableBufferPointer<UInt64>, rax: UnsafeMutablePointer<UInt64>,
    launched: Bool, speculation: X64GuestSpeculationControl,
    hostImage: UnsafeMutableRawBufferPointer,
    guestImage: UnsafeMutableRawBufferPointer,
    capabilities: X64GuestVectorCapabilities
  ) -> X64VMXRunResult? {
    guard unsafe x64GuestVectorImagesDisjoint(
      UnsafeRawBufferPointer(hostImage), UnsafeRawBufferPointer(guestImage)),
      unsafe x64GuestVectorImageValid(
        UnsafeRawBufferPointer(guestImage), capabilities: capabilities),
      unsafe captureX64GuestVectorState(into: hostImage, capabilities: capabilities)
    else { return nil }
    guard unsafe installX64GuestVectorState(
      UnsafeRawBufferPointer(guestImage), capabilities: capabilities)
    else { return nil }
    let result = unsafe x64RunVMXGuest(
      spills: spills, rax: rax, launched: launched, speculation: speculation)
    _ = unsafe captureX64GuestVectorState(into: guestImage, capabilities: capabilities)
    _ = unsafe installX64GuestVectorState(
      UnsafeRawBufferPointer(hostImage), capabilities: capabilities)
    return result
  }
#endif

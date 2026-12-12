/// Machine vector facts needed to validate a guest's scalar floating-point
/// and RVV state image.
///
/// rv64.base makes the vector extension mandatory but leaves VLEN to the
/// hart. Tarwin admits only a machine with one uniform power-of-two `vlenb`,
/// so that value is both a sizing fact and migration evidence. ELEN is not
/// guessed from VLEN: the composition passes the widest element width it
/// proved, and the architectural SEW/LMUL constraint is checked against it.
public struct Rv64GuestVectorCapabilities: Equatable, Sendable {
  /// Bytes in one architectural vector register (`vlenb`).
  public let vectorLengthBytes: UInt64
  /// Widest supported element width in bits, normally 64 for the RVA23
  /// vector closure. A narrower implementation must not accept vtype values
  /// whose SEW/LMUL pair it cannot execute.
  public let maximumElementBits: UInt8

  @_semantics("tarwin.context.any")
  public init?(vectorLengthBytes vlenb: UInt64, maximumElementBits: UInt8 = 64) {
    guard Rv64MachineContextLayout.vectorRegisterBytes(vlenb: vlenb) != nil,
      maximumElementBits >= 8, maximumElementBits <= 64,
      maximumElementBits & (maximumElementBits - 1) == 0,
      vlenb &* 8 >= UInt64(maximumElementBits)
    else { return nil }
    vectorLengthBytes = vlenb
    self.maximumElementBits = maximumElementBits
  }
}

/// Byte layout of the rv64 guest floating-point/vector transfer image.
///
/// The image begins with scalar floating-point state because rv64 treats F/D
/// and RVV as distinct architectural units with independent status bits. The
/// vector control block is fixed width and the v0...v31 register area follows
/// at a 64-byte boundary. `vlenb` is carried in the image so a snapshot is
/// self-describing; installation must still require it to equal the target
/// machine's uniform value.
public enum Rv64GuestVectorStateLayout {
  public static let f0 = 0
  public static let floatingPointBytes = 256
  public static let fcsr = 256
  public static let vectorType = 264
  public static let vectorLength = 272
  public static let vectorStart = 280
  public static let vectorCSR = 288
  public static let vectorLengthBytes = 296
  public static let reservedBase = 304
  public static let vectorRegisters = 320
  public static let fixedHeaderBytes = 320
  public static let alignment = 64

  /// Bytes in a complete image for `vlenb`: fixed header plus 32 whole
  /// architectural vector registers. Nil for malformed or unrepresentable
  /// machine evidence.
  @_semantics("tarwin.context.any")
  public static func byteCount(vlenb: UInt64) -> Int? {
    guard let registers = Rv64MachineContextLayout.vectorRegisterBytes(vlenb: vlenb),
      registers <= UInt64(Int.max - fixedHeaderBytes)
    else { return nil }
    return fixedHeaderBytes + Int(registers)
  }

  /// UInt64 words in a complete image. The layout is always eight-byte
  /// exact because the minimum architectural `vlenb` is 16 bytes.
  @_semantics("tarwin.context.any")
  public static func wordCount(vlenb: UInt64) -> Int? {
    byteCount(vlenb: vlenb).map { $0 / 8 }
  }

  /// Whether caller-owned storage can hold the complete image. Alignment is
  /// part of the contract so whole-register vector copies do not cross a
  /// boundary imposed by the architecture primitive that performs them.
  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int, vlenb: UInt64) -> Bool {
    byteCount(vlenb: vlenb).map { count == $0 } == true
      && address != 0 && address & UInt64(alignment - 1) == 0
  }
}

/// Decode the architectural LMUL exponent of a valid non-`vill` vtype.
/// Encodings 0...3 are 1, 2, 4 and 8; encodings 5, 6 and 7 are 1/8, 1/4
/// and 1/2. Encoding four is reserved.
@_semantics("tarwin.context.any")
private func rv64VectorLMULExponent(_ encoding: UInt64) -> Int? {
  switch encoding {
  case 0: return 0
  case 1: return 1
  case 2: return 2
  case 3: return 3
  case 5: return -3
  case 6: return -2
  case 7: return -1
  default: return nil
  }
}

/// Whether a `vtype` image is legal vector state on a machine whose widest
/// element is `maximumElementBits`. An illegal-setting image is exactly the
/// architectural `vill` form: bit 63 set and every other bit zero. A valid
/// setting has no reserved high bits, a defined SEW of 8, 16, 32 or 64, a
/// defined LMUL, and SEW no wider than LMUL times ELEN. That final relation
/// is architectural, not a microarchitecture tuning decision: outside it a
/// fractional register group cannot hold even one element of the selected
/// width.
@_semantics("tarwin.context.any")
public func rv64VectorTypeValid(_ vtype: UInt64, maximumElementBits: UInt8 = 64) -> Bool {
  let vill: UInt64 = 1 << 63
  if vtype & vill != 0 { return vtype == vill }
  guard vtype >> 8 == 0 else { return false }
  let lmulEncoding = vtype & 7
  let sewEncoding = (vtype >> 3) & 7
  guard sewEncoding <= 3, let lmulExponent = rv64VectorLMULExponent(lmulEncoding),
    maximumElementBits >= 8, maximumElementBits <= 64,
    maximumElementBits & (maximumElementBits - 1) == 0
  else { return false }
  let sewLog2 = 3 + Int(sewEncoding)
  let elenLog2 = maximumElementBits.trailingZeroBitCount
  return sewLog2 <= elenLog2 + lmulExponent
}

/// VLMAX for a valid `vtype` and hart register width, the architectural
/// value LMUL * VLEN / SEW. Nil for malformed machine evidence or a vtype
/// the machine cannot execute. The arithmetic is exact power-of-two
/// arithmetic: no rounding decision is made here.
@_semantics("tarwin.context.any")
public func rv64VectorVLMAX(
  vtype: UInt64, vlenb: UInt64, maximumElementBits: UInt8 = 64
) -> UInt64? {
  guard rv64VectorTypeValid(vtype, maximumElementBits: maximumElementBits),
    vtype & (1 << 63) == 0,
    Rv64MachineContextLayout.vectorRegisterBytes(vlenb: vlenb) != nil
  else { return nil }
  let lmulExponent = rv64VectorLMULExponent(vtype & 7)
  guard let lmulExponent else { return nil }
  let sewLog2 = 3 + UInt64((vtype >> 3) & 7)
  var elements = vlenb &* 8
  if lmulExponent >= 0 {
    let shift = UInt64(lmulExponent)
    guard shift < 64, elements <= UInt64.max >> shift else { return nil }
    elements <<= shift
  } else {
    elements >>= UInt64(-lmulExponent)
  }
  guard elements != 0 else { return nil }
  let vlmax = elements >> sewLog2
  return vlmax == 0 ? nil : vlmax
}

/// Whether scalar floating-point control `fcsr` is an architectural image.
/// Only five accrued exception flags and a three-bit dynamic rounding mode
/// exist; rounding modes five through seven are reserved in `frm`.
@_semantics("tarwin.context.any")
public func rv64GuestFCSRValid(_ fcsr: UInt64) -> Bool {
  fcsr >> 8 == 0 && (fcsr >> 5) & 7 <= 4
}

/// Whether `vcsr` is an architectural image: `vxsat` in bit zero and the
/// two-bit fixed-point rounding mode in bits two and one. All four rounding
/// encodings are defined; every higher bit is reserved.
@_semantics("tarwin.context.any")
public func rv64GuestVCSRValid(_ vcsr: UInt64) -> Bool {
  vcsr <= 7
}

/// Validate the relationship of the vector control words. `vl` may never
/// exceed VLMAX. A nonzero `vstart` must name an element below the current
/// VLMAX because greater values are reserved by the vector architecture.
/// When `vill` is set there is no current VLMAX; the only portable canonical
/// illegal-setting state is `vl` and `vstart` both zero, which is the state
/// produced by a refused vset instruction.
@_semantics("tarwin.context.any")
public func rv64GuestVectorControlValid(
  fcsr: UInt64, vtype: UInt64, vl: UInt64, vstart: UInt64, vcsr: UInt64,
  capabilities: Rv64GuestVectorCapabilities
) -> Bool {
  guard rv64GuestFCSRValid(fcsr), rv64GuestVCSRValid(vcsr),
    rv64VectorTypeValid(vtype, maximumElementBits: capabilities.maximumElementBits)
  else { return false }
  if vtype & (1 << 63) != 0 { return vl == 0 && vstart == 0 }
  guard let vlmax = rv64VectorVLMAX(
    vtype: vtype, vlenb: capabilities.vectorLengthBytes,
    maximumElementBits: capabilities.maximumElementBits)
  else { return false }
  return vl <= vlmax && vstart < vlmax
}

/// The control half of one validated vector-state image. Register contents
/// intentionally remain bytes in the image: every bit pattern of f0...f31
/// and v0...v31 is architectural data, including NaN payloads and agnostic
/// vector lanes.
public struct Rv64GuestVectorControl: Equatable, Sendable {
  public let fcsr: UInt64
  public let vectorType: UInt64
  public let vectorLength: UInt64
  public let vectorStart: UInt64
  public let vectorCSR: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    fcsr: UInt64, vectorType: UInt64, vectorLength: UInt64,
    vectorStart: UInt64, vectorCSR: UInt64,
    capabilities: Rv64GuestVectorCapabilities
  ) {
    guard rv64GuestVectorControlValid(
      fcsr: fcsr, vtype: vectorType, vl: vectorLength, vstart: vectorStart,
      vcsr: vectorCSR, capabilities: capabilities)
    else { return nil }
    self.fcsr = fcsr
    self.vectorType = vectorType
    self.vectorLength = vectorLength
    self.vectorStart = vectorStart
    self.vectorCSR = vectorCSR
  }
}

@_semantics("tarwin.context.any")
private func rv64GuestVectorWord(
  _ image: UnsafeRawBufferPointer, _ offset: Int
) -> UInt64 {
  unsafe image.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
}

/// Validate one complete scalar floating-point/vector image. The byte count
/// must be exact, the embedded `vlenb` must equal the target machine's,
/// reserved header bytes must be zero, and the control words must satisfy
/// their architectural relations. Register bytes are not scanned for magic
/// values because every bit pattern in them is meaningful architectural
/// state; exact size is the format proof they require.
@_semantics("tarwin.context.any")
public func rv64GuestVectorImageValid(
  _ image: UnsafeRawBufferPointer,
  capabilities: Rv64GuestVectorCapabilities
) -> Bool {
  guard let bytes = Rv64GuestVectorStateLayout.byteCount(
    vlenb: capabilities.vectorLengthBytes),
    image.count == bytes
  else { return false }
  guard unsafe rv64GuestVectorWord(image, Rv64GuestVectorStateLayout.vectorLengthBytes)
    == capabilities.vectorLengthBytes
  else { return false }
  for offset in Rv64GuestVectorStateLayout.reservedBase..<Rv64GuestVectorStateLayout.vectorRegisters {
    guard unsafe image[offset] == 0 else { return false }
  }
  return unsafe rv64GuestVectorControlValid(
    fcsr: rv64GuestVectorWord(image, Rv64GuestVectorStateLayout.fcsr),
    vtype: rv64GuestVectorWord(image, Rv64GuestVectorStateLayout.vectorType),
    vl: rv64GuestVectorWord(image, Rv64GuestVectorStateLayout.vectorLength),
    vstart: rv64GuestVectorWord(image, Rv64GuestVectorStateLayout.vectorStart),
    vcsr: rv64GuestVectorWord(image, Rv64GuestVectorStateLayout.vectorCSR),
    capabilities: capabilities)
}

/// Read the control half of a valid image. Nil means the image failed the
/// complete validation boundary; callers never receive a partially decoded
/// control state.
@_semantics("tarwin.context.any")
public func rv64GuestVectorControl(
  in image: UnsafeRawBufferPointer,
  capabilities: Rv64GuestVectorCapabilities
) -> Rv64GuestVectorControl? {
  guard unsafe rv64GuestVectorImageValid(image, capabilities: capabilities) else { return nil }
  return unsafe Rv64GuestVectorControl(
    fcsr: rv64GuestVectorWord(image, Rv64GuestVectorStateLayout.fcsr),
    vectorType: rv64GuestVectorWord(image, Rv64GuestVectorStateLayout.vectorType),
    vectorLength: rv64GuestVectorWord(image, Rv64GuestVectorStateLayout.vectorLength),
    vectorStart: rv64GuestVectorWord(image, Rv64GuestVectorStateLayout.vectorStart),
    vectorCSR: rv64GuestVectorWord(image, Rv64GuestVectorStateLayout.vectorCSR),
    capabilities: capabilities)
}

/// Write the architectural reset image: every register and control word zero
/// except the immutable embedded `vlenb` evidence. Zero vtype is the valid
/// e8m1, tail/mask-undisturbed form, so reset state is executable rather
/// than an illegal-setting special case.
// Invariant: The guard proved `image` is exactly the complete byte count for
// `capabilities` and has a non-nil base. Every byte written is therefore in
// the image; the final whole-image validation below independently checks the
// format before success is reported. The caller of this `@unsafe` function
// owns the storage exclusively for the duration of the call.
@_semantics("tarwin.context.any")
@unsafe public func rv64GuestVectorImageReset(
  into image: UnsafeMutableRawBufferPointer,
  capabilities: Rv64GuestVectorCapabilities
) -> Bool {
  guard let bytes = Rv64GuestVectorStateLayout.byteCount(
    vlenb: capabilities.vectorLengthBytes),
    image.count == bytes, let base = image.baseAddress
  else { return false }
  for index in 0..<bytes { unsafe image[index] = 0 }
  unsafe base.storeBytes(
    of: capabilities.vectorLengthBytes,
    toByteOffset: Rv64GuestVectorStateLayout.vectorLengthBytes,
    as: UInt64.self)
  return unsafe rv64GuestVectorImageValid(
    UnsafeRawBufferPointer(image), capabilities: capabilities)
}

/// Whether two transfer images cannot overlap. A host and guest image that
/// alias would make the entry bracket destroy the state it is required to
/// restore, so overlap is malformed composition input rather than a copy.
@_semantics("tarwin.context.any")
public func rv64GuestVectorImagesDisjoint(
  _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
) -> Bool {
  guard let firstBase = first.baseAddress, let secondBase = second.baseAddress else { return false }
  let firstAddress = UInt(bitPattern: firstBase)
  let secondAddress = UInt(bitPattern: secondBase)
  let firstCount = UInt(first.count)
  let secondCount = UInt(second.count)
  if firstAddress <= secondAddress {
    return secondAddress - firstAddress >= firstCount
  }
  return firstAddress - secondAddress >= secondCount
}

// Invariant: The caller proved the two ranges disjoint and at least
// `byteCount` long. `copyMemory` is the architecture primitive's block move;
// vector registers are architectural data, not typed Swift objects.
@_semantics("tarwin.context.any")
private func rv64VectorTransferCopy(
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

/// Export the scalar floating-point and vector part of a stopped thread's
/// machine context into the canonical guest transfer image.
///
/// This is deliberately a memory-state transformation, not a live-hart CSR
/// read. A stopped vCPU's architectural vector state is owned by its saved
/// machine context; reading the current hart's f/v registers instead would
/// capture whichever thread happens to be running. The export proves exact
/// machine sizing, embedded `vlenb` agreement, vector-control validity and
/// disjoint storage before copying. Integer, shadow-stack and other machine
/// context state is outside this register-set image.
// Invariant: Both exact storage shapes and disjointness are proved before
// the first write. Every copied range is the fixed f0...f31 block, fixed
// control words or exactly `32 * vlenb` vector bytes inside its owning
// buffer. The caller owns both buffers for the duration of the operation.
@_semantics("tarwin.context.any")
@unsafe public func exportRv64GuestVectorState(
  from machineContext: UnsafeRawBufferPointer,
  into image: UnsafeMutableRawBufferPointer,
  capabilities: Rv64GuestVectorCapabilities
) -> Bool {
  guard let contextBytes = Rv64MachineContextLayout.size(
    vlenb: capabilities.vectorLengthBytes),
    let imageBytes = Rv64GuestVectorStateLayout.byteCount(
      vlenb: capabilities.vectorLengthBytes),
    machineContext.count >= contextBytes,
    image.count == imageBytes,
    let contextBase = machineContext.baseAddress,
    let imageBase = image.baseAddress,
    Rv64MachineContextLayout.validStorage(
      address: UInt64(UInt(bitPattern: contextBase)), count: machineContext.count,
      vlenb: capabilities.vectorLengthBytes),
    Rv64GuestVectorStateLayout.validStorage(
      address: UInt64(UInt(bitPattern: imageBase)), count: image.count,
      vlenb: capabilities.vectorLengthBytes),
    unsafe rv64GuestVectorImagesDisjoint(
      machineContext, UnsafeRawBufferPointer(image))
  else { return false }

  let fcsr = unsafe machineContext.loadUnaligned(
    fromByteOffset: Rv64MachineContextLayout.fcsr, as: UInt64.self)
  let vectorType = unsafe machineContext.loadUnaligned(
    fromByteOffset: Rv64MachineContextLayout.vectorType, as: UInt64.self)
  let vectorLength = unsafe machineContext.loadUnaligned(
    fromByteOffset: Rv64MachineContextLayout.vectorLength, as: UInt64.self)
  let vectorStart = unsafe machineContext.loadUnaligned(
    fromByteOffset: Rv64MachineContextLayout.vectorStart, as: UInt64.self)
  let vectorCSR = unsafe machineContext.loadUnaligned(
    fromByteOffset: Rv64MachineContextLayout.vectorCSR, as: UInt64.self)
  let embeddedLength = unsafe machineContext.loadUnaligned(
    fromByteOffset: Rv64MachineContextLayout.vectorLengthBytes, as: UInt64.self)
  guard embeddedLength == capabilities.vectorLengthBytes,
    rv64GuestVectorControlValid(
      fcsr: fcsr, vtype: vectorType, vl: vectorLength, vstart: vectorStart,
      vcsr: vectorCSR, capabilities: capabilities)
  else { return false }

  // Clear the fixed transfer header first so reserved bytes are exact even
  // if the caller reuses a previous image.
  for offset in 0..<Rv64GuestVectorStateLayout.fixedHeaderBytes {
    unsafe image[offset] = 0
  }
  unsafe rv64VectorTransferCopy(
    from: machineContext, sourceOffset: Rv64MachineContextLayout.f0,
    into: image, destinationOffset: Rv64GuestVectorStateLayout.f0,
    byteCount: Rv64GuestVectorStateLayout.floatingPointBytes)
  unsafe imageBase.storeBytes(
    of: fcsr, toByteOffset: Rv64GuestVectorStateLayout.fcsr, as: UInt64.self)
  unsafe imageBase.storeBytes(
    of: vectorType, toByteOffset: Rv64GuestVectorStateLayout.vectorType, as: UInt64.self)
  unsafe imageBase.storeBytes(
    of: vectorLength, toByteOffset: Rv64GuestVectorStateLayout.vectorLength, as: UInt64.self)
  unsafe imageBase.storeBytes(
    of: vectorStart, toByteOffset: Rv64GuestVectorStateLayout.vectorStart, as: UInt64.self)
  unsafe imageBase.storeBytes(
    of: vectorCSR, toByteOffset: Rv64GuestVectorStateLayout.vectorCSR, as: UInt64.self)
  unsafe imageBase.storeBytes(
    of: capabilities.vectorLengthBytes,
    toByteOffset: Rv64GuestVectorStateLayout.vectorLengthBytes,
    as: UInt64.self)
  let vectorBytes = Int(capabilities.vectorLengthBytes) * 32
  unsafe rv64VectorTransferCopy(
    from: machineContext, sourceOffset: Rv64MachineContextLayout.vectorRegisters,
    into: image, destinationOffset: Rv64GuestVectorStateLayout.vectorRegisters,
    byteCount: vectorBytes)
  return unsafe rv64GuestVectorImageValid(
    UnsafeRawBufferPointer(image), capabilities: capabilities)
}

/// Install one validated guest scalar floating-point/vector transfer image
/// into the corresponding fields of a stopped vCPU's machine context. All
/// integer, program-counter, privilege, shadow-stack and non-vector machine
/// fields are preserved exactly. Validation of the complete image happens
/// before the first write, so malformed migration input cannot produce a
/// half-updated execution context.
// Invariant: Both exact storage shapes and disjointness are proved before
// the first write, and `rv64GuestVectorImageValid` has proved every copied
// control relation. Copies stay inside the architecture-owned f/vector
// fields of the destination. The caller owns the stopped context exclusively.
@_semantics("tarwin.context.any")
@unsafe public func installRv64GuestVectorState(
  _ image: UnsafeRawBufferPointer,
  into machineContext: UnsafeMutableRawBufferPointer,
  capabilities: Rv64GuestVectorCapabilities
) -> Bool {
  guard let contextBytes = Rv64MachineContextLayout.size(
    vlenb: capabilities.vectorLengthBytes),
    machineContext.count >= contextBytes,
    let contextBase = machineContext.baseAddress,
    Rv64MachineContextLayout.validStorage(
      address: UInt64(UInt(bitPattern: contextBase)), count: machineContext.count,
      vlenb: capabilities.vectorLengthBytes),
    unsafe rv64GuestVectorImagesDisjoint(
      image, UnsafeRawBufferPointer(machineContext)),
    unsafe rv64GuestVectorImageValid(image, capabilities: capabilities)
  else { return false }

  unsafe rv64VectorTransferCopy(
    from: image, sourceOffset: Rv64GuestVectorStateLayout.f0,
    into: machineContext, destinationOffset: Rv64MachineContextLayout.f0,
    byteCount: Rv64GuestVectorStateLayout.floatingPointBytes)
  for (sourceOffset, destinationOffset) in [
    (Rv64GuestVectorStateLayout.fcsr, Rv64MachineContextLayout.fcsr),
    (Rv64GuestVectorStateLayout.vectorType, Rv64MachineContextLayout.vectorType),
    (Rv64GuestVectorStateLayout.vectorLength, Rv64MachineContextLayout.vectorLength),
    (Rv64GuestVectorStateLayout.vectorStart, Rv64MachineContextLayout.vectorStart),
    (Rv64GuestVectorStateLayout.vectorCSR, Rv64MachineContextLayout.vectorCSR),
  ] {
    let value = unsafe image.loadUnaligned(fromByteOffset: sourceOffset, as: UInt64.self)
    unsafe contextBase.storeBytes(of: value, toByteOffset: destinationOffset, as: UInt64.self)
  }
  unsafe contextBase.storeBytes(
    of: capabilities.vectorLengthBytes,
    toByteOffset: Rv64MachineContextLayout.vectorLengthBytes,
    as: UInt64.self)
  let vectorBytes = Int(capabilities.vectorLengthBytes) * 32
  unsafe rv64VectorTransferCopy(
    from: image, sourceOffset: Rv64GuestVectorStateLayout.vectorRegisters,
    into: machineContext, destinationOffset: Rv64MachineContextLayout.vectorRegisters,
    byteCount: vectorBytes)
  return true
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_fp_save")
  @_semantics("tarwin.context.any")
  private func rv64GuestVectorSave(_ storage: UInt64, _ vlenb: UInt64)

  @_extern(c, "tarwin_rv64_fp_restore")
  @_semantics("tarwin.context.any")
  private func rv64GuestVectorRestore(_ storage: UInt64, _ vlenb: UInt64)

  // Invariant: `validStorage` has proved one aligned image of exactly the
  // machine-dependent transfer size. The assembly copy writes or reads
  // exactly that shape and stops rather than write when the hart's `vlenb`
  // differs. The caller owns the image and interrupt exclusion of the live
  // lane.
  @_semantics("tarwin.context.any")
  private func rv64GuestVectorImageAddress(
    _ image: UnsafeRawBufferPointer,
    capabilities: Rv64GuestVectorCapabilities
  ) -> UInt64? {
    guard let base = image.baseAddress else { return nil }
    let address = UInt64(UInt(bitPattern: base))
    return Rv64GuestVectorStateLayout.validStorage(
      address: address, count: image.count, vlenb: capabilities.vectorLengthBytes)
      ? address : nil
  }

  /// Capture the live scalar floating-point and complete RVV state of the
  /// current hart into one canonical transfer image. The caller owns
  /// interrupt exclusion and the execution lane whose registers are live.
  /// The copy itself is non-destructive: the assembly primitive temporarily
  /// zeroes `vstart` only while whole-register stores move the register file,
  /// then restores the captured interrupted element index before returning.
  /// False means the storage shape or post-copy architectural validation
  /// failed; machine state that fails validation is evidence of a hart or
  /// composition defect, never an image a migration may reinterpret.
  @_semantics("tarwin.context.any")
  @unsafe public func captureRv64GuestVectorState(
    into image: UnsafeMutableRawBufferPointer,
    capabilities: Rv64GuestVectorCapabilities
  ) -> Bool {
    guard let address = unsafe rv64GuestVectorImageAddress(
      UnsafeRawBufferPointer(image), capabilities: capabilities)
    else { return false }
    // The copy primitive owns every architectural field but not the two
    // reserved format qwords. Clear exactly those bytes before the capture
    // so a reused image cannot carry hidden state across the transfer.
    for offset in Rv64GuestVectorStateLayout.reservedBase..<Rv64GuestVectorStateLayout.vectorRegisters {
      unsafe image[offset] = 0
    }
    rv64GuestVectorSave(address, capabilities.vectorLengthBytes)
    return unsafe rv64GuestVectorImageValid(
      UnsafeRawBufferPointer(image), capabilities: capabilities)
  }

  /// Install one validated transfer image as the live scalar floating-point
  /// and vector state of the current hart. Validation precedes the copy, so
  /// malformed migration input cannot fault the kernel or partially
  /// reinterpret vector control state. The caller owns interrupt exclusion
  /// and must not return to another execution lane before restoring that
  /// lane's state.
  @_semantics("tarwin.context.any")
  @unsafe public func installRv64GuestVectorState(
    _ image: UnsafeRawBufferPointer,
    capabilities: Rv64GuestVectorCapabilities
  ) -> Bool {
    guard let address = unsafe rv64GuestVectorImageAddress(image, capabilities: capabilities),
      unsafe rv64GuestVectorImageValid(image, capabilities: capabilities)
    else { return false }
    rv64GuestVectorRestore(address, capabilities.vectorLengthBytes)
    return true
  }

  // Invariant: The address was validated by `rv64GuestVectorImageAddress`
  // and the image was captured from this hart, so its control words are
  // already architectural hardware state. This restore is only for the host
  // half of one exact bracket, never for untrusted migration input.
  @_semantics("tarwin.context.any")
  @unsafe private func rv64RestoreCapturedVectorState(
    _ image: UnsafeRawBufferPointer,
    capabilities: Rv64GuestVectorCapabilities
  ) {
    if let address = unsafe rv64GuestVectorImageAddress(image, capabilities: capabilities) {
      rv64GuestVectorRestore(address, capabilities.vectorLengthBytes)
    }
  }

  /// Run an rv64 guest with its complete scalar floating-point/vector state
  /// installed. `hostImage` and `guestImage` are caller-pinned, disjoint
  /// transfer images for the machine's uniform VLEN. The host state is
  /// captured first, the validated guest image is live across the guest run,
  /// the exit state is captured back into `guestImage`, and the captured
  /// host state is restored before this wrapper returns. False means no
  /// guest instruction ran, either because the ordinary run-state operands
  /// or the vector images were malformed.
  ///
  /// The wrapper performs no allocation and no floating-point or vector work
  /// of its own. The caller holds the same interrupt exclusion required by
  /// `rvRunGuest`; that exclusion is what makes the four-state bracket
  /// indivisible with respect to the host lane.
  @_semantics("tarwin.context.any")
  @unsafe public func rvRunGuestWithVectorState(
    state: UnsafeMutableBufferPointer<UInt64>,
    hostImage: UnsafeMutableRawBufferPointer,
    guestImage: UnsafeMutableRawBufferPointer,
    capabilities: Rv64GuestVectorCapabilities
  ) -> Bool {
    guard unsafe rv64GuestVectorImagesDisjoint(
      UnsafeRawBufferPointer(hostImage), UnsafeRawBufferPointer(guestImage)),
      unsafe rv64GuestVectorImageValid(
        UnsafeRawBufferPointer(guestImage), capabilities: capabilities),
      unsafe captureRv64GuestVectorState(into: hostImage, capabilities: capabilities)
    else { return false }
    guard unsafe installRv64GuestVectorState(
      UnsafeRawBufferPointer(guestImage), capabilities: capabilities)
    else { return false }
    let ran = unsafe rvRunGuest(state: state)
    _ = unsafe captureRv64GuestVectorState(into: guestImage, capabilities: capabilities)
    unsafe rv64RestoreCapturedVectorState(
      UnsafeRawBufferPointer(hostImage), capabilities: capabilities)
    return ran
  }
#endif

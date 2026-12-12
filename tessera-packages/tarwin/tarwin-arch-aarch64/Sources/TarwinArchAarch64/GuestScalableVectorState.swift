/// Guest scalable-vector and streaming-matrix transfer state.
///
/// `ArmGuestVectorStateLayout` owns the base q0...q31/FPCR/FPSR image. The
/// optional units are deliberately separate because their architectural size
/// is dynamic: a stopped vCPU's non-streaming SVE lane is z0...z31, p0...p15
/// and FFR at the machine vector length, streaming-mode z/p state exists only
/// while SVCR.SM is set at the machine streaming length, and the ZA matrix
/// with SME2's ZT0 table exists only while SVCR.ZA is set. The byte layouts
/// are exactly the lazy-state layouts of `ScalableVectorState.swift`: each
/// image is self-describing through the vector-length word in its 64-byte
/// header, with bytes 8...63 reserved zero. Reusing the one layout means a
/// capture produced by the live-lane save primitives is already canonical
/// transfer state and never passes through a second encoding.
///
/// These primitives are memory-shape evidence. The z, predicate, FFR, ZA and
/// ZT0 bytes are arbitrary architectural data and migrate bit for bit;
/// validation therefore proves exactly the header, the length evidence and
/// the reserved-zero padding, never the register contents. Publication is
/// meaningful only for a stopped vCPU whose lazy-vector ownership the
/// composition has already proved: the hypervisor switches host and guest
/// ownership of the units around the transfer and never treats the values as
/// host process state.

/// Read the embedded vector-length word of one scalable-vector image header.
/// The result is the raw first word; length validity is a separate check so a
/// malformed image is evidence rather than a clamped value.
@_semantics("tarwin.context.any")
public func armGuestScalableVectorTransferLengthWord(
  _ image: UnsafeRawBufferPointer
) -> UInt64? {
  guard image.count >= ArmSVEStateLayout.headerBytes else { return nil }
  return unsafe image.loadUnaligned(
    fromByteOffset: ArmSVEStateLayout.vectorLengthOffset, as: UInt64.self)
}

/// Whether the reserved header bytes 8...63 of one image are exactly zero.
/// A nonzero reserved byte is not reproducible transfer state: the same image
/// restored on a machine whose implementation-defined interpretation differs
/// would silently change architectural behavior.
@_semantics("tarwin.context.any")
public func armGuestScalableVectorHeaderReservedZero(
  _ image: UnsafeRawBufferPointer
) -> Bool {
  guard image.count >= ArmSVEStateLayout.headerBytes else { return false }
  var index = ArmSVEStateLayout.reservedOffset
  while index < ArmSVEStateLayout.headerBytes {
    if unsafe image[index] != 0 { return false }
    index += 1
  }
  return true
}

@_semantics("tarwin.context.any")
private func armGuestTransferImageConsistent(
  _ image: UnsafeRawBufferPointer, sizeForEmbeddedLength size: Int?
) -> Bool {
  guard let lengthWord = unsafe armGuestScalableVectorTransferLengthWord(image),
    ArmSVEStateLayout.validVectorLengthBytes(lengthWord),
    let size,
    image.count == size,
    unsafe armGuestScalableVectorHeaderReservedZero(image)
  else { return false }
  return true
}

/// True when `image` is one exact non-streaming guest SVE transfer image:
/// machine-wide SVE2 evidence exists, the embedded length is an architectural
/// vector length, the image is exactly the size that length implies, and the
/// reserved header is zero. The z, predicate and FFR bytes are not inspected:
/// every bit pattern is reproducible architectural data. SVE2 is the unit
/// Tarwin exposes machine-wide; a machine with only base SVE never admits the
/// unit, so no lesser feature evidence can validate this image.
@_semantics("tarwin.context.any")
public func armGuestSVETransferImageValid(
  _ image: UnsafeRawBufferPointer,
  machineWideFeatures: ArmOptionalProcessorFeatures
) -> Bool {
  guard machineWideFeatures.contains(.sve2) else { return false }
  let length = unsafe armGuestScalableVectorTransferLengthWord(image)
  return unsafe armGuestTransferImageConsistent(
    image, sizeForEmbeddedLength: length.flatMap { ArmSVEStateLayout.size(vectorLengthBytes: $0) })
}

/// True when `image` is one exact streaming-mode guest z/p transfer image.
/// Machine-wide SME2 evidence is required because streaming mode does not
/// exist without SME. The image has no FFR component, matching the exposed
/// profile in which SMCR.FA64 is never enabled for the lane.
@_semantics("tarwin.context.any")
public func armGuestStreamingSVETransferImageValid(
  _ image: UnsafeRawBufferPointer,
  machineWideFeatures: ArmOptionalProcessorFeatures
) -> Bool {
  guard machineWideFeatures.contains(.sme2) else { return false }
  let length = unsafe armGuestScalableVectorTransferLengthWord(image)
  return unsafe armGuestTransferImageConsistent(
    image,
    sizeForEmbeddedLength: length.flatMap { ArmStreamingSVEStateLayout.size(vectorLengthBytes: $0) })
}

/// True when `image` is one exact guest ZA/ZT0 transfer image: the square
/// matrix at the embedded streaming length followed by the fixed 64-byte
/// SME2 lookup table. Machine-wide SME2 evidence is required. Every matrix
/// and table byte is arbitrary architectural data.
@_semantics("tarwin.context.any")
public func armGuestSMEZATransferImageValid(
  _ image: UnsafeRawBufferPointer,
  machineWideFeatures: ArmOptionalProcessorFeatures
) -> Bool {
  guard machineWideFeatures.contains(.sme2) else { return false }
  let length = unsafe armGuestScalableVectorTransferLengthWord(image)
  return unsafe armGuestTransferImageConsistent(
    image,
    sizeForEmbeddedLength: length.flatMap { ArmSMEZAStateLayout.size(vectorLengthBytes: $0) })
}

/// Whether the embedded length of one validated image is exactly the machine
/// length the capture and restore lanes run at. Restore on a CPU whose
/// current length differs fails closed in the lane primitives, so a migration
/// image at any other length is not transferable state for this machine:
/// a shorter image cannot fill the architectural lanes and a longer one
/// cannot fit them. Widening or narrowing migration is a re-encoding policy
/// above this primitive, never a silent property of it.
@_semantics("tarwin.context.any")
public func armGuestScalableVectorLengthMatchesMachine(
  imageLengthBytes: UInt64, machineVectorLengthBytes: UInt64
) -> Bool {
  ArmSVEStateLayout.validVectorLengthBytes(imageLengthBytes)
    && imageLengthBytes == machineVectorLengthBytes
}

/// Validate SVCR as guest transfer state. Exactly SM (bit 0) and ZA (bit 1)
/// are architectural; every other bit is outside the exact per-vCPU state and
/// is rejected rather than normalized. SME state exists only with machine-wide
/// SME2 evidence, so without it no value is valid transfer input.
@_semantics("tarwin.context.any")
public func armGuestSVCRValid(
  _ value: UInt64,
  machineWideFeatures: ArmOptionalProcessorFeatures
) -> Bool {
  guard machineWideFeatures.contains(.sme2) else { return false }
  return ArmSMEStatusControl.exactly(value) != nil
}

/// Whole-snapshot consistency of one stopped vCPU's optional scalable-vector
/// transfer state.
///
/// `svcr` is nil when the machine has no SME2 evidence or the guest was never
/// admitted SME; the z/p lane images are nil when the guest never first-used
/// the corresponding unit, because lazy state that was never enabled has no
/// architectural contents to migrate. The exact rules:
///
/// - Without machine-wide SVE2 evidence no image of any kind may exist.
/// - Without machine-wide SME2 evidence `svcr`, the streaming lane image and
///   the ZA image must all be absent.
/// - `svcr`, when present, must be exactly SM/ZA state.
/// - SVCR.SM set means the stopped lane is streaming: the streaming image at
///   the machine streaming length must be present and the non-streaming image
///   absent. Entering streaming mode is itself use of the lane, so there is
///   no streaming-mode vCPU without lane state.
/// - SVCR.SM clear, or no SME at all, means the lane is the non-streaming
///   image at the machine vector length when the guest used the unit, and no
///   streaming image may exist.
/// - The ZA image at the machine streaming length is present exactly when
///   SVCR.ZA is set. Disabling ZA zeroes the matrix architecturally, so a
///   ZA-clear vCPU carries no matrix state and a ZA-set one cannot be
///   reconstructed without it.
/// - Every present image must be individually valid and its embedded length
///   must equal the corresponding machine length exactly.
@_semantics("tarwin.context.any")
public func armGuestScalableVectorSnapshotValid(
  svcr: UInt64?,
  nonStreaming: UnsafeRawBufferPointer?,
  streaming: UnsafeRawBufferPointer?,
  za: UnsafeRawBufferPointer?,
  machineVectorLengthBytes: UInt64,
  machineStreamingVectorLengthBytes: UInt64,
  machineWideFeatures: ArmOptionalProcessorFeatures
) -> Bool {
  let sve = machineWideFeatures.contains(.sve2)
  let sme = machineWideFeatures.contains(.sme2)
  if !sve {
    guard unsafe nonStreaming == nil, unsafe streaming == nil, unsafe za == nil, svcr == nil
    else { return false }
    return true
  }
  if !sme {
    guard svcr == nil, unsafe streaming == nil, unsafe za == nil else { return false }
  }

  var streamingMode = false
  var zaActive = false
  if let svcr {
    guard armGuestSVCRValid(svcr, machineWideFeatures: machineWideFeatures)
    else { return false }
    streamingMode = svcr & ArmSMEStatusControl.streamingMode.rawValue != 0
    zaActive = svcr & ArmSMEStatusControl.za.rawValue != 0
  }

  if streamingMode {
    guard let streaming = unsafe streaming, unsafe nonStreaming == nil else { return false }
    guard unsafe armGuestStreamingSVETransferImageValid(
      streaming, machineWideFeatures: machineWideFeatures),
      let length = unsafe armGuestScalableVectorTransferLengthWord(streaming),
      armGuestScalableVectorLengthMatchesMachine(
        imageLengthBytes: length,
        machineVectorLengthBytes: machineStreamingVectorLengthBytes)
    else { return false }
  } else {
    guard unsafe streaming == nil else { return false }
    if let nonStreaming = unsafe nonStreaming {
      guard unsafe armGuestSVETransferImageValid(
        nonStreaming, machineWideFeatures: machineWideFeatures),
        let length = unsafe armGuestScalableVectorTransferLengthWord(nonStreaming),
        armGuestScalableVectorLengthMatchesMachine(
          imageLengthBytes: length,
          machineVectorLengthBytes: machineVectorLengthBytes)
      else { return false }
    }
  }

  if zaActive {
    guard let za = unsafe za else { return false }
    guard unsafe armGuestSMEZATransferImageValid(za, machineWideFeatures: machineWideFeatures),
      let length = unsafe armGuestScalableVectorTransferLengthWord(za),
      armGuestScalableVectorLengthMatchesMachine(
        imageLengthBytes: length,
        machineVectorLengthBytes: machineStreamingVectorLengthBytes)
    else { return false }
  } else {
    guard unsafe za == nil else { return false }
  }
  return true
}

/// Write the reset non-streaming transfer image for one vector length: the
/// embedded length word, zero reserved bytes and zero z/p/FFR state. Zero
/// predicates select no lanes and a zero FFR is the architecture's
/// first-fault quiescent state. False for an invalid length or storage that
/// is not exactly the implied size; nothing is written in that case.
@_semantics("tarwin.context.any")
@unsafe public func resetArmGuestSVETransferImage(
  into image: UnsafeMutableRawBufferPointer,
  vectorLengthBytes length: UInt64
) -> Bool {
  guard let size = ArmSVEStateLayout.size(vectorLengthBytes: length),
    image.count == size, let base = image.baseAddress
  else { return false }
  for offset in 0..<size { unsafe image[offset] = 0 }
  unsafe base.storeBytes(
    of: length, toByteOffset: ArmSVEStateLayout.vectorLengthOffset, as: UInt64.self)
  return true
}

/// Write the reset streaming-mode transfer image for one streaming length.
/// False for an invalid length or wrong-size storage; nothing is written in
/// that case.
@_semantics("tarwin.context.any")
@unsafe public func resetArmGuestStreamingSVETransferImage(
  into image: UnsafeMutableRawBufferPointer,
  vectorLengthBytes length: UInt64
) -> Bool {
  guard let size = ArmStreamingSVEStateLayout.size(vectorLengthBytes: length),
    image.count == size, let base = image.baseAddress
  else { return false }
  for offset in 0..<size { unsafe image[offset] = 0 }
  unsafe base.storeBytes(
    of: length, toByteOffset: ArmStreamingSVEStateLayout.vectorLengthOffset,
    as: UInt64.self)
  return true
}

/// Write the reset ZA/ZT0 transfer image for one streaming length: a zero
/// matrix and a zero lookup table. This is also the architectural state after
/// a ZA enable with no matrix writes, so a composition can use it as initial
/// state for a vCPU admitted with SVCR.ZA set. False for an invalid length or
/// wrong-size storage; nothing is written in that case.
@_semantics("tarwin.context.any")
@unsafe public func resetArmGuestSMEZATransferImage(
  into image: UnsafeMutableRawBufferPointer,
  vectorLengthBytes length: UInt64
) -> Bool {
  guard let size = ArmSMEZAStateLayout.size(vectorLengthBytes: length),
    image.count == size, let base = image.baseAddress
  else { return false }
  for offset in 0..<size { unsafe image[offset] = 0 }
  unsafe base.storeBytes(
    of: length, toByteOffset: ArmSMEZAStateLayout.vectorLengthOffset, as: UInt64.self)
  return true
}

/// Erase one caller-owned transfer image copy. The byte count is not
/// validated against any layout because erasure must succeed even for a
/// malformed or truncated buffer the composition is destroying; the entire
/// supplied range is zeroed unconditionally. Other copies of the same state
/// are not affected; this is for the pinned transfer storage a composition
/// destroys after switching or migration.
// Invariant: the caller of this `@unsafe` function owns the whole range
// exclusively; zeroing architectural byte state needs no further proof.
@_semantics("tarwin.context.any")
@unsafe public func eraseArmGuestScalableVectorTransferImage(
  _ image: UnsafeMutableRawBufferPointer
) {
  for offset in 0..<image.count { unsafe image[offset] = 0 }
}

/// Whether two transfer image ranges cannot overlap. Capture writes the
/// outgoing image before the incoming image is installed, so aliasing would
/// destroy one side of the exact bracket.
@_semantics("tarwin.context.any")
public func armGuestScalableVectorImagesDisjoint(
  _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
) -> Bool {
  guard let firstBase = first.baseAddress, let secondBase = second.baseAddress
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

/// Copy one validated transfer image into separate caller-owned storage of
/// exactly the same size. Validation of the source precedes the first write
/// and the destination is validated after the copy, so malformed input can
/// never become half-published transfer state. False for a malformed source,
/// a count mismatch or overlapping ranges; nothing is written in those cases.
// Invariant: exact shape, disjointness and source validity are proved before
// the first write. The copied bytes are architectural byte state, not typed
// Swift object memory. The caller owns both ranges for the duration.
@_semantics("tarwin.context.any")
@unsafe public func copyArmGuestSVETransferImage(
  from source: UnsafeRawBufferPointer,
  into destination: UnsafeMutableRawBufferPointer,
  machineWideFeatures: ArmOptionalProcessorFeatures
) -> Bool {
  guard source.count == destination.count,
    unsafe armGuestSVETransferImageValid(source, machineWideFeatures: machineWideFeatures),
    unsafe armGuestScalableVectorImagesDisjoint(source, UnsafeRawBufferPointer(destination)),
    let sourceBase = source.baseAddress,
    let destinationBase = destination.baseAddress
  else { return false }
  unsafe destinationBase.copyMemory(from: sourceBase, byteCount: source.count)
  return unsafe armGuestSVETransferImageValid(
    UnsafeRawBufferPointer(destination), machineWideFeatures: machineWideFeatures)
}

/// One admitted vCPU's complete optional scalable-vector execution contract.
///
/// Machine evidence answers whether a create word may exist; it is not the
/// vCPU's exposure policy. A machine can implement SVE2 and SME2 while a
/// particular virtual machine was created without either group. This value
/// binds the admitted feature closure to the exact machine-wide vector
/// lengths that lazy transfer state uses, so validation and CPTR_EL2 exposure
/// are decisions of the guest contract rather than accidental exposure of
/// host-implemented state. Lengths of unselected units are zero: they are not
/// part of the vCPU's architectural contract even when the machine implements
/// them.
public struct ArmGuestScalableVectorContract: Equatable, Sendable {
  /// Coherent machine-creation feature closure admitted for this vCPU.
  public let features: ArmGuestFeatures
  /// Machine-wide non-streaming SVE length in bits when `features` contains
  /// `sve2`, otherwise zero.
  public let sveVectorLengthBits: UInt16
  /// Machine-wide SME streaming length in bits when `features` contains
  /// `sme2`, otherwise zero.
  public let streamingVectorLengthBits: UInt16

  /// Bind one admitted feature closure to machine evidence. The evidence's
  /// admission answer must be exactly this closure: malformed words, absent
  /// host groups and malformed lazy-state length evidence all refuse rather
  /// than narrowing the contract. Length evidence of an unselected unit is
  /// irrelevant and remains zero here.
  @_semantics("tarwin.context.any")
  public init?(
    features: ArmGuestFeatures,
    machine: ArmGuestFeatureMachineEvidence
  ) {
    guard machine.admit(word: features.rawValue) == .admitted(features) else { return nil }
    self.features = features
    sveVectorLengthBits = features.contains(.sve2) ? machine.sveVectorLengthBits : 0
    streamingVectorLengthBits = features.contains(.sme2) ? machine.smeStreamingVectorLengthBits : 0
  }

  /// Non-streaming transfer length in bytes. Zero means the unit was never
  /// admitted; architectural lengths are multiples of sixteen bytes so the
  /// conversion of an admitted length is exact.
  @_semantics("tarwin.context.any")
  public var sveVectorLengthBytes: UInt64 { UInt64(sveVectorLengthBits / 8) }

  /// Streaming transfer length in bytes, or zero when SME was never admitted.
  @_semantics("tarwin.context.any")
  public var streamingVectorLengthBytes: UInt64 { UInt64(streamingVectorLengthBits / 8) }

  /// Validate one stopped optional-vector snapshot against this vCPU's
  /// feature contract, not the host's wider implementation. An SVE image in
  /// a guest created without SVE2 is malformed cross-state evidence even on
  /// an SVE2 machine, and likewise streaming or ZA state in a guest created
  /// without SME2.
  @_semantics("tarwin.context.any")
  public func snapshotValid(
    svcr: UInt64?,
    nonStreaming: UnsafeRawBufferPointer?,
    streaming: UnsafeRawBufferPointer?,
    za: UnsafeRawBufferPointer?
  ) -> Bool {
    guard let projection = features.systemStateFeatures else { return false }
    return unsafe armGuestScalableVectorSnapshotValid(
      svcr: svcr, nonStreaming: nonStreaming, streaming: streaming, za: za,
      machineVectorLengthBytes: sveVectorLengthBytes,
      machineStreamingVectorLengthBytes: streamingVectorLengthBytes,
      machineWideFeatures: projection)
  }

  /// CPTR_EL2 value for entering this vCPU. Base floating-point exposure is
  /// unchanged; the SVE and SME pairs follow exactly this admitted feature
  /// closure. Host implementation is already admission evidence of the
  /// contract and is not consulted again as a substitute for guest selection.
  @_semantics("tarwin.context.any")
  public func cptrValue(current: UInt64) -> UInt64? {
    guard let projection = features.systemStateFeatures else { return nil }
    return ArmGuestScalableVectorExposure.cptrValue(
      current: current,
      sve: features.contains(.sve2),
      sme: features.contains(.sme2),
      machineWideFeatures: projection)
  }
}

/// The VHE-layout CPTR_EL2 exposure contract for guest execution of the
/// optional vector units.
///
/// In Tarwin's VHE host regime CPTR_EL2 uses the CPACR field layout: FPEN at
/// bits 21...20, ZEN at bits 17...16 and SMEN at bits 25...24, each a
/// dependent two-bit pair that is either fully enabled or fully disabled.
/// While a vCPU runs, the hypervisor owns this register as machine
/// composition: base floating-point and AdvSIMD are part of every guest's
/// architectural state and are always exposed, while the SVE and SME pairs
/// follow exactly the units the vCPU was admitted with. Exposing a unit whose
/// lane state the composition does not switch would silently share host or
/// other-vCPU register contents with the guest, and trapping a unit the
/// composition does switch would make every guest access a hypervisor exit
/// rather than direct architectural behavior. The guest's own CPACR_EL1
/// remains in `ArmGuestSystemState`: it is the guest kernel's policy over its
/// user threads, never the hypervisor's exposure decision.
public enum ArmGuestScalableVectorExposure {
  public static let fpenPair: UInt64 = UInt64(0b11) << 20
  public static let zenPair: UInt64 = UInt64(0b11) << 16
  public static let smenPair: UInt64 = UInt64(0b11) << 24

  /// Construct the CPTR_EL2 value for entering one vCPU. The floating-point
  /// pair is always fully exposed; ZEN follows `sve` and SMEN follows `sme`.
  /// Unrelated register bits are preserved exactly, because implementation
  /// state outside the three pairs is not this composition's to rewrite.
  /// Exposure without machine-wide feature evidence is refusal evidence and
  /// the caller must test for it before entering the vCPU: a unit the machine
  /// does not implement cannot execute guest instructions, so publishing its
  /// pair would manufacture hypervisor-visible traps the composition never
  /// owns.
  @_semantics("tarwin.context.any")
  public static func cptrValue(
    current: UInt64,
    sve: Bool,
    sme: Bool,
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> UInt64? {
    if sve, !machineWideFeatures.contains(.sve2) { return nil }
    if sme, !machineWideFeatures.contains(.sme2) { return nil }
    // SME execution is architecturally layered on the SVE lane: exposing
    // streaming mode without the non-streaming pair would leave the shared
    // z/p registers trapped in one of the guest's two modes.
    if sme, !sve { return nil }
    var result = current | fpenPair
    if sve {
      result |= zenPair
    } else {
      result &= ~zenPair
    }
    if sme {
      result |= smenPair
    } else {
      result &= ~smenPair
    }
    return result
  }

  /// Exact readback evidence for one unit's exposure pair. Only the complete
  /// pair counts as exposed; either partial encoding is machine state this
  /// composition never publishes and is reported as unexposed rather than
  /// normalized.
  @_semantics("tarwin.context.any")
  public static func exposed(_ value: UInt64, unit: ArmUserVectorAccessUnit) -> Bool {
    let pair: UInt64
    switch unit {
    case .ordinaryFloatingPoint: pair = fpenPair
    case .sve: pair = zenPair
    case .sme: pair = smenPair
    }
    return value & pair == pair
  }

  /// Whether the three exposure pairs of one CPTR_EL2 value are each in an
  /// exact complete-or-clear encoding. A partial pair has no Tarwin meaning:
  /// the dependent architecture encoding either fails to provide the exposed
  /// access or exposes a control shape that did not come from this
  /// composition, so the value is evidence of inconsistent machine state.
  @_semantics("tarwin.context.any")
  public static func pairsExact(_ value: UInt64) -> Bool {
    let fp = value & fpenPair
    let zen = value & zenPair
    let smen = value & smenPair
    return (fp == 0 || fp == fpenPair) && (zen == 0 || zen == zenPair)
      && (smen == 0 || smen == smenPair)
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Capture the live non-streaming SVE lane of the stopped vCPU into
  /// caller-pinned transfer storage at the machine vector length. This is the
  /// same architectural copy as the host lazy-unit save; the composition
  /// performs it only while the vCPU's bank owns the lower-exception-level
  /// unit on the current CPU, with interrupt exclusion already proved.
  // Invariant: storage shape is proved against the live machine length before
  // the assembly copy touches it, and the caller of this `@unsafe` function
  // owns the storage and the lane's execution exclusion.
  @_semantics("tarwin.context.any")
  @unsafe public func captureArmGuestSVEState(
    into image: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let base = image.baseAddress else { return false }
    let address = UInt64(UInt(bitPattern: base))
    return unsafe saveArmSVEState(storage: address, count: image.count)
  }

  /// Install one validated non-streaming transfer image as the live lane of
  /// the current CPU. Validation against machine-wide SVE2 evidence and the
  /// exact image shape precedes the copy, so malformed migration input never
  /// becomes guest register state.
  // Invariant: as for capture, plus the input has been proven canonical
  // transfer state for this machine's length by the caller's composition.
  @_semantics("tarwin.context.any")
  @unsafe public func installArmGuestSVEState(
    _ image: UnsafeRawBufferPointer,
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard unsafe armGuestSVETransferImageValid(image, machineWideFeatures: machineWideFeatures),
      let base = image.baseAddress,
      let length = unsafe armGuestScalableVectorTransferLengthWord(image)
    else { return false }
    let machineLength = unsafe armSVEVectorLengthBytes()
    guard armGuestScalableVectorLengthMatchesMachine(
      imageLengthBytes: length, machineVectorLengthBytes: machineLength)
    else { return false }
    let address = UInt64(UInt(bitPattern: base))
    return unsafe restoreArmSVEState(storage: address, count: image.count)
  }

  /// Capture the live streaming-mode z/p lane of the stopped vCPU. The
  /// architectural copy refuses unless PSTATE.SM is active, so the caller
  /// must already own evidence that the stopped lane is streaming; the result
  /// image is canonical transfer state at the machine streaming length.
  // Invariant: as for the non-streaming capture, plus the caller vouches the
  // lane is in streaming mode with SMCR.FA64 clear exactly as the exposed
  // profile requires.
  @_semantics("tarwin.context.any")
  @unsafe public func captureArmGuestStreamingSVEState(
    into image: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let base = image.baseAddress else { return false }
    let address = UInt64(UInt(bitPattern: base))
    return unsafe saveArmStreamingSVEState(storage: address, count: image.count)
  }

  /// Install one validated streaming-mode transfer image. The incoming
  /// vCPU's SVCR.SM publication is the composition's own step and must
  /// complete first: this primitive performs the register copy of a lane
  /// already established as streaming, never the mode transition.
  // Invariant: as for the non-streaming install.
  @_semantics("tarwin.context.any")
  @unsafe public func installArmGuestStreamingSVEState(
    _ image: UnsafeRawBufferPointer,
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard unsafe armGuestStreamingSVETransferImageValid(
      image, machineWideFeatures: machineWideFeatures),
      let base = image.baseAddress,
      let length = unsafe armGuestScalableVectorTransferLengthWord(image)
    else { return false }
    let machineLength = unsafe armStreamingSVEVectorLengthBytes()
    guard armGuestScalableVectorLengthMatchesMachine(
      imageLengthBytes: length, machineVectorLengthBytes: machineLength)
    else { return false }
    let address = UInt64(UInt(bitPattern: base))
    return unsafe restoreArmStreamingSVEState(storage: address, count: image.count)
  }

  /// Capture the live ZA matrix and ZT0 table of the stopped vCPU. The
  /// architectural copy refuses unless PSTATE.ZA is active, matching the
  /// snapshot rule that a ZA-clear vCPU carries no matrix state.
  // Invariant: as for the streaming capture, with PSTATE.ZA in place of
  // PSTATE.SM.
  @_semantics("tarwin.context.any")
  @unsafe public func captureArmGuestSMEZAState(
    into image: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let base = image.baseAddress else { return false }
    let address = UInt64(UInt(bitPattern: base))
    return unsafe saveArmSMEZAState(storage: address, count: image.count)
  }

  /// Install one validated ZA/ZT0 transfer image after the incoming vCPU's
  /// SVCR.ZA publication. The composition publishes ZA before this copy and
  /// restores the matrix before any streaming lane image, because the mode
  /// transition itself can change the architectural vector lane.
  // Invariant: as for the streaming install.
  @_semantics("tarwin.context.any")
  @unsafe public func installArmGuestSMEZAState(
    _ image: UnsafeRawBufferPointer,
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard unsafe armGuestSMEZATransferImageValid(image, machineWideFeatures: machineWideFeatures),
      let base = image.baseAddress,
      let length = unsafe armGuestScalableVectorTransferLengthWord(image)
    else { return false }
    let machineLength = unsafe armStreamingSVEVectorLengthBytes()
    guard armGuestScalableVectorLengthMatchesMachine(
      imageLengthBytes: length, machineVectorLengthBytes: machineLength)
    else { return false }
    let address = UInt64(UInt(bitPattern: base))
    return unsafe restoreArmSMEZAState(storage: address, count: image.count)
  }
#endif

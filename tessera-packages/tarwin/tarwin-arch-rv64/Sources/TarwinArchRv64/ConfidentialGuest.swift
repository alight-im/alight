/// CoVE guest-extension (COVG) ABI validation and transport.
///
/// COVG is the confidential VM's side of the AP-TEE contract. Its ECALLs first
/// trap to the TSM; the supervisor-domain selector is therefore not guest input.
/// The root-domain security manager binds the call to the domain in which the
/// TVM was created, so this interface emits only the low sixteen-bit function
/// selector with the reserved and domain fields zero. Host-side COVH/COVI calls
/// remain the domain-scoped operations of `RvCoveHostInterface`.
///
/// The portable rules here are deliberately stronger than a thin ECALL veneer:
/// every guest-physical extent is checked against implemented address width and
/// the composition's confidential/shared/MMIO region evidence before firmware
/// or the TSM can consume it. The architecture package does not mutate those
/// region tables because assignment changes complete asynchronously through
/// host exits; it proves the requested transition's operands and leaves exact
/// ownership sequencing to the virtual-machine composition.
public enum RvCoveGuestFunction {
  public static let addMMIORegion: UInt32 = 0
  public static let removeMMIORegion: UInt32 = 1
  public static let shareMemoryRegion: UInt32 = 2
  public static let unshareMemoryRegion: UInt32 = 3
  public static let allowExternalInterrupt: UInt32 = 4
  public static let denyExternalInterrupt: UInt32 = 5
  public static let getAttestationCapabilities: UInt32 = 6
  public static let extendMeasurement: UInt32 = 7
  public static let getEvidence: UInt32 = 8
  public static let retrieveSecret: UInt32 = 9
  public static let readMeasurement: UInt32 = 10

  /// The highest function number owned by the base COVG contract. CoVE-IO
  /// functions are a separate namespace and are never silently accepted here.
  public static let maximumBaseFunction: UInt32 = 10

  /// A COVG selector valid for a guest ECALL. Bits sixteen and above must be
  /// zero because the guest does not choose the target supervisor domain.
  @_semantics("tarwin.context.any")
  public static func selector(_ function: UInt32) -> UInt32? {
    function <= maximumBaseFunction ? function : nil
  }
}

/// Measurement hash algorithms in the COVG attestation-capabilities ABI.
public enum RvCoveHashAlgorithm: UInt32, Equatable, Sendable {
  case sha384 = 0
  case sha512 = 1
  case sha3_384 = 2
  case sha3_512 = 3

  /// Digest bytes produced by this algorithm. Extend and read-measurement
  /// operand validation uses this exact length rather than a platform guess.
  @_semantics("tarwin.context.any")
  public var digestBytes: UInt64 {
    switch self {
    case .sha384, .sha3_384: return 48
    case .sha512, .sha3_512: return 64
    }
  }
}

/// Certificate formats advertised by the attestation-capabilities ABI.
public struct RvCoveCertificateFormats: OptionSet, Equatable, Sendable {
  public let rawValue: UInt32

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  public static let cbor = Self(rawValue: 1 << 0)
  public static let x509 = Self(rawValue: 1 << 1)

  /// One format selector must be a single advertised bit, not a combination or
  /// zero. Combinations have no certificate meaning in the COVG ABI.
  @_semantics("tarwin.context.any")
  public func containsExactlyOne(_ selector: UInt64) -> Bool {
    guard selector <= UInt64(UInt32.max), selector != 0,
      selector & (selector - 1) == 0
    else { return false }
    return rawValue & UInt32(selector) != 0
  }
}

/// Whether a measurement register belongs to the initial or runtime set.
public enum RvCoveMeasurementType: UInt32, Equatable, Sendable {
  case initial = 0
  case runtime = 1
}

/// One descriptor in the fixed twenty-six-entry measurement-register map.
/// The array position is the measurement index used by extend/read calls;
/// `tcgPCRIndex` is only interoperability metadata and is not interpreted as
/// the index merely because it names a PCR-like value.
public struct RvCoveMeasurementRegisterDescriptor: Equatable, Sendable {
  public let hashAlgorithm: RvCoveHashAlgorithm
  public let measurementType: RvCoveMeasurementType
  public let tcgPCRIndex: UInt8

  @_semantics("tarwin.context.any")
  public init(
    hashAlgorithm: RvCoveHashAlgorithm,
    measurementType: RvCoveMeasurementType,
    tcgPCRIndex: UInt8
  ) {
    self.hashAlgorithm = hashAlgorithm
    self.measurementType = measurementType
    self.tcgPCRIndex = tcgPCRIndex
  }

  /// A zero descriptor is filler after the implemented registers, never a
  /// valid implemented-register description. SHA-384/initial/PCR-zero is a
  /// possible real descriptor and must therefore appear inside the counted
  /// prefix rather than being inferred from zero bytes.
  @_semantics("tarwin.context.any")
  public static let zero = Self(
    hashAlgorithm: .sha384, measurementType: .initial, tcgPCRIndex: 0)
}

/// Exact rv64 byte layout of the current COVG attestation-capabilities
/// structure. The descriptor array starts at byte twenty because a descriptor
/// is four-byte aligned in the C ABI; bytes eighteen and nineteen are padding.
/// Twenty-six twelve-byte descriptors end at byte 332 and bytes 332...335 are
/// tail padding needed by the structure's eight-byte alignment.
public enum RvCoveAttestationCapabilitiesLayout {
  public static let tcbSVN = 0
  public static let hashAlgorithm = 8
  public static let certificateFormats = 12
  public static let initialMeasurements = 16
  public static let runtimeMeasurements = 17
  public static let countPadding = 18
  public static let descriptors = 20
  public static let descriptorBytes = 12
  public static let descriptorCount = 26
  public static let maximumInitialMeasurements = 8
  public static let maximumRuntimeMeasurements = 18
  public static let tailPadding = 332
  public static let byteCount = 336

  public static let descriptorHashAlgorithm = 0
  public static let descriptorMeasurementType = 4
  public static let descriptorTCGPCRIndex = 8
  public static let descriptorPadding = 9
}

/// Validated attestation capabilities. Validation is exact where the ABI gives
/// a field meaning: counted measurement descriptors must have known hash and
/// measurement-type values, use the same hash as the capability header and be
/// ordered as the initial prefix followed by the runtime prefix. C padding and
/// descriptors after the counted prefix carry no ABI meaning and are ignored,
/// which keeps the decoder compatible with implementations that do not zero
/// unspecified bytes.
public struct RvCoveGuestAttestationCapabilities: Sendable {
  public let tcbSVN: UInt64
  public let hashAlgorithm: RvCoveHashAlgorithm
  public let certificateFormats: RvCoveCertificateFormats
  public let initialMeasurementCount: UInt8
  public let runtimeMeasurementCount: UInt8
  public let descriptors: InlineArray<26, RvCoveMeasurementRegisterDescriptor>

  /// Construct capabilities from a complete fixed descriptor image. The first
  /// `initialMeasurementCount` entries must be initial measurements and the
  /// next `runtimeMeasurementCount` entries runtime measurements. Entries after
  /// that counted prefix are outside the ABI's measurement map.
  @_semantics("tarwin.context.any")
  public init?(
    tcbSVN: UInt64,
    hashAlgorithm: RvCoveHashAlgorithm,
    certificateFormats: RvCoveCertificateFormats,
    initialMeasurementCount: UInt8,
    runtimeMeasurementCount: UInt8,
    descriptors: InlineArray<26, RvCoveMeasurementRegisterDescriptor>
  ) {
    guard initialMeasurementCount <= 8, runtimeMeasurementCount <= 18
    else { return nil }
    let initial = Int(initialMeasurementCount)
    let runtime = Int(runtimeMeasurementCount)
    for index in 0..<26 {
      let descriptor = descriptors[index]
      if index < initial {
        guard descriptor.measurementType == .initial,
          descriptor.hashAlgorithm == hashAlgorithm
        else { return nil }
      } else if index < initial + runtime {
        guard descriptor.measurementType == .runtime,
          descriptor.hashAlgorithm == hashAlgorithm
        else { return nil }
      }
    }
    self.tcbSVN = tcbSVN
    self.hashAlgorithm = hashAlgorithm
    self.certificateFormats = certificateFormats
    self.initialMeasurementCount = initialMeasurementCount
    self.runtimeMeasurementCount = runtimeMeasurementCount
    self.descriptors = descriptors
  }

  /// The number of readable measurement registers in the descriptor prefix.
  @_semantics("tarwin.context.any")
  public var measurementCount: UInt64 {
    UInt64(initialMeasurementCount) + UInt64(runtimeMeasurementCount)
  }

  /// Whether `index` names any implemented measurement register. The index is
  /// the fixed descriptor-array ordinal, not the optional TCG PCR metadata.
  @_semantics("tarwin.context.any")
  public func measurementIndexIsActive(_ index: UInt64) -> Bool {
    index < measurementCount
  }

  /// Whether `index` names a runtime measurement register and may therefore
  /// be extended by the TVM. Initial measurements are read-only evidence.
  @_semantics("tarwin.context.any")
  public func measurementIndexIsRuntime(_ index: UInt64) -> Bool {
    index >= UInt64(initialMeasurementCount) && index < measurementCount
  }

  /// Exact equality over every architectural field and all twenty-six
  /// descriptors, including zero filler. `InlineArray` does not synthesize
  /// Equatable, so the comparison is explicit and fixed-cost.
  @_semantics("tarwin.context.any")
  public static func == (
    left: RvCoveGuestAttestationCapabilities,
    right: RvCoveGuestAttestationCapabilities
  ) -> Bool {
    guard left.tcbSVN == right.tcbSVN,
      left.hashAlgorithm == right.hashAlgorithm,
      left.certificateFormats == right.certificateFormats,
      left.initialMeasurementCount == right.initialMeasurementCount,
      left.runtimeMeasurementCount == right.runtimeMeasurementCount
    else { return false }
    for index in 0..<26 where left.descriptors[index] != right.descriptors[index] {
      return false
    }
    return true
  }
}

extension RvCoveGuestAttestationCapabilities: Equatable {}

// Invariant: callers use these helpers only after proving the byte offset and
// width are inside the exact capabilities image; the load itself is unaligned
// because the ABI's byte positions are explicit rather than Swift layout.
@_semantics("tarwin.context.any")
private func rvCoveGuestLoad32(_ image: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
  unsafe image.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
}

// Invariant: same bounded-image precondition as the thirty-two-bit helper.
@_semantics("tarwin.context.any")
private func rvCoveGuestLoad64(_ image: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
  unsafe image.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
}

/// Decode the exact current 336-byte capabilities image. Longer input is not
/// truncated into evidence: a future structure revision must be admitted as a
/// future ABI rather than mistaken for today's complete contract.
// Invariant: `image.count == byteCount` is checked before every typed load and
// byte read below; all constants used are offsets inside those 336 bytes.
@_semantics("tarwin.context.any")
public func rvCoveGuestAttestationCapabilities(
  from image: UnsafeRawBufferPointer
) -> RvCoveGuestAttestationCapabilities? {
  typealias Layout = RvCoveAttestationCapabilitiesLayout
  guard image.count == Layout.byteCount,
    let hashAlgorithm = RvCoveHashAlgorithm(
      rawValue: unsafe rvCoveGuestLoad32(image, Layout.hashAlgorithm))
  else { return nil }
  let initialCount = unsafe image[Layout.initialMeasurements]
  let runtimeCount = unsafe image[Layout.runtimeMeasurements]
  guard initialCount <= UInt8(Layout.maximumInitialMeasurements),
    runtimeCount <= UInt8(Layout.maximumRuntimeMeasurements)
  else { return nil }

  var descriptors = InlineArray<26, RvCoveMeasurementRegisterDescriptor>(
    repeating: .zero)
  let activeCount = Int(initialCount) + Int(runtimeCount)
  for index in 0..<activeCount {
    let base = Layout.descriptors + index * Layout.descriptorBytes
    guard let descriptorHash = RvCoveHashAlgorithm(
      rawValue: unsafe rvCoveGuestLoad32(image, base + Layout.descriptorHashAlgorithm)),
      let type = RvCoveMeasurementType(
        rawValue: unsafe rvCoveGuestLoad32(image, base + Layout.descriptorMeasurementType))
    else { return nil }
    descriptors[index] = RvCoveMeasurementRegisterDescriptor(
      hashAlgorithm: descriptorHash,
      measurementType: type,
      tcgPCRIndex: unsafe image[base + Layout.descriptorTCGPCRIndex])
  }

  return unsafe RvCoveGuestAttestationCapabilities(
    tcbSVN: rvCoveGuestLoad64(image, Layout.tcbSVN),
    hashAlgorithm: hashAlgorithm,
    certificateFormats: RvCoveCertificateFormats(
      rawValue: rvCoveGuestLoad32(image, Layout.certificateFormats)),
    initialMeasurementCount: initialCount,
    runtimeMeasurementCount: runtimeCount,
    descriptors: descriptors)
}

/// Serialize validated capabilities in the exact little-endian ABI image. The
/// output length must be exactly the current structure size; padding and all
/// unused descriptors are zeroed before fields are stored.
// Invariant: `output.count == byteCount` is checked first and every store uses
// a constant offset or a descriptor index below twenty-six inside those bytes.
// The caller owns the output exclusively for the duration of the call.
@_semantics("tarwin.context.any")
@unsafe public func rvCoveGuestSerializeAttestationCapabilities(
  _ capabilities: RvCoveGuestAttestationCapabilities,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  typealias Layout = RvCoveAttestationCapabilitiesLayout
  guard output.count == Layout.byteCount, let base = output.baseAddress else { return false }
  for index in 0..<Layout.byteCount { unsafe output[index] = 0 }
  unsafe base.storeBytes(of: capabilities.tcbSVN, toByteOffset: Layout.tcbSVN, as: UInt64.self)
  unsafe base.storeBytes(
    of: capabilities.hashAlgorithm.rawValue,
    toByteOffset: Layout.hashAlgorithm,
    as: UInt32.self)
  unsafe base.storeBytes(
    of: capabilities.certificateFormats.rawValue,
    toByteOffset: Layout.certificateFormats,
    as: UInt32.self)
  unsafe output[Layout.initialMeasurements] = capabilities.initialMeasurementCount
  unsafe output[Layout.runtimeMeasurements] = capabilities.runtimeMeasurementCount
  for index in 0..<Layout.descriptorCount {
    let descriptor = capabilities.descriptors[index]
    let offset = Layout.descriptors + index * Layout.descriptorBytes
    unsafe base.storeBytes(
      of: descriptor.hashAlgorithm.rawValue,
      toByteOffset: offset + Layout.descriptorHashAlgorithm,
      as: UInt32.self)
    unsafe base.storeBytes(
      of: descriptor.measurementType.rawValue,
      toByteOffset: offset + Layout.descriptorMeasurementType,
      as: UInt32.self)
    unsafe output[offset + Layout.descriptorTCGPCRIndex] = descriptor.tcgPCRIndex
  }
  return true
}

/// End of one nonzero guest-physical byte extent, or nil for overflow or an
/// extent outside the implemented width. Unlike typed page operations this
/// helper does not force the length to page granularity because attestation
/// buffers have byte lengths.
@_semantics("tarwin.context.any")
private func rvCoveGuestRangeEnd(base: UInt64, length: UInt64, bits: UInt8) -> UInt64? {
  guard length != 0, bits > 0, bits <= 64 else { return nil }
  let (end, overflow) = base.addingReportingOverflow(length)
  guard !overflow else { return nil }
  if bits < 64 {
    let limit = UInt64(1) << UInt64(bits)
    guard end <= limit else { return nil }
  }
  return end
}

/// Whether a byte extent is representable and wholly inside one region of the
/// supplied fixed region table. The table's regions are page aligned, while
/// the extent end may be byte granular; ordinary half-open containment is the
/// required behavior.
@_semantics("tarwin.context.any")
private func rvCoveGuestRangeIsInRegion(
  base: UInt64,
  length: UInt64,
  guestPhysicalBits: UInt8,
  regions: RvCoveMemoryRegionTable
) -> Bool {
  guard let end = rvCoveGuestRangeEnd(base: base, length: length, bits: guestPhysicalBits),
    // Invariant: the table is caller-pinned for this read-only evidence check;
    // neither the value nor backing reference escapes it.
    unsafe regions.guestPhysicalBits == guestPhysicalBits
  else { return false }
  return unsafe regions.containsRange(base: base, end: end)
}

/// Whether a page-aligned nonzero range is valid in the implemented guest
/// physical address width. Zero is invalid length even when the base is valid:
/// an empty MMIO or assignment region would otherwise look like a successful
/// no-op while hiding a malformed guest request.
@_semantics("tarwin.context.any")
public func rvCoveGuestPageRangeValid(
  base: UInt64, length: UInt64, guestPhysicalBits: UInt8
) -> Bool {
  guard base & 4095 == 0, length & 4095 == 0 else { return false }
  return rvCoveGuestRangeEnd(base: base, length: length, bits: guestPhysicalBits) != nil
}

/// Whether an MMIO addition can be forwarded. MMIO is an assignment of guest
/// physical address space, not a memory alias: it must not overlap declared
/// confidential memory, live shared memory or an already defined MMIO region.
@_semantics("tarwin.context.any")
public func rvCoveGuestMMIOAdditionValid(
  base: UInt64,
  length: UInt64,
  guestPhysicalBits: UInt8,
  confidentialRegions: RvCoveMemoryRegionTable,
  sharedRegions: RvCoveMemoryRegionTable,
  mmioRegions: RvCoveMemoryRegionTable
) -> Bool {
  guard rvCoveGuestPageRangeValid(
    base: base, length: length, guestPhysicalBits: guestPhysicalBits),
    let end = rvCoveGuestRangeEnd(base: base, length: length, bits: guestPhysicalBits),
    // Invariant: the three tables are caller-pinned for these read-only
    // evidence checks; neither the values nor backing references escape them.
    unsafe confidentialRegions.guestPhysicalBits == guestPhysicalBits,
    unsafe sharedRegions.guestPhysicalBits == guestPhysicalBits,
    unsafe mmioRegions.guestPhysicalBits == guestPhysicalBits
  else { return false }
  // Invariant: the three tables are caller-pinned for this read-only overlap
  // query; no reference or backing pointer escapes it.
  return unsafe !confidentialRegions.overlaps(base: base, end: end)
    && !sharedRegions.overlaps(base: base, end: end)
    && !mmioRegions.overlaps(base: base, end: end)
}

/// Whether a share request names one existing confidential region and does not
/// collide with live shared or MMIO assignments. Removal of already populated
/// pages is the asynchronous host/TSM transition, not part of operand validity.
@_semantics("tarwin.context.any")
public func rvCoveGuestShareMemoryRegionValid(
  base: UInt64,
  length: UInt64,
  guestPhysicalBits: UInt8,
  confidentialRegions: RvCoveMemoryRegionTable,
  sharedRegions: RvCoveMemoryRegionTable,
  mmioRegions: RvCoveMemoryRegionTable
) -> Bool {
  guard rvCoveGuestPageRangeValid(
    base: base, length: length, guestPhysicalBits: guestPhysicalBits),
    let end = rvCoveGuestRangeEnd(base: base, length: length, bits: guestPhysicalBits),
    // Invariant: the three tables are caller-pinned for these read-only
    // evidence checks; neither the values nor backing references escape them.
    unsafe confidentialRegions.guestPhysicalBits == guestPhysicalBits,
    unsafe sharedRegions.guestPhysicalBits == guestPhysicalBits,
    unsafe mmioRegions.guestPhysicalBits == guestPhysicalBits,
    unsafe confidentialRegions.containsRange(base: base, end: end)
  else { return false }
  // Invariant: both tables are caller-pinned for this read-only overlap query;
  // no reference or backing pointer escapes it.
  return unsafe !sharedRegions.overlaps(base: base, end: end)
    && !mmioRegions.overlaps(base: base, end: end)
}

/// Whether an unshare request names one existing shared region and does not
/// collide with MMIO assignment. The destination confidential memory region is
/// machine composition evidence; this guest operand contract establishes only
/// the shared source the ABI itself names.
@_semantics("tarwin.context.any")
public func rvCoveGuestUnshareMemoryRegionValid(
  base: UInt64,
  length: UInt64,
  guestPhysicalBits: UInt8,
  sharedRegions: RvCoveMemoryRegionTable,
  mmioRegions: RvCoveMemoryRegionTable
) -> Bool {
  guard rvCoveGuestPageRangeValid(
    base: base, length: length, guestPhysicalBits: guestPhysicalBits),
    let end = rvCoveGuestRangeEnd(base: base, length: length, bits: guestPhysicalBits),
    // Invariant: both tables are caller-pinned for these read-only evidence
    // checks; neither the values nor backing references escape them.
    unsafe sharedRegions.guestPhysicalBits == guestPhysicalBits,
    unsafe mmioRegions.guestPhysicalBits == guestPhysicalBits,
    unsafe sharedRegions.containsRange(base: base, end: end)
  else { return false }
  // Invariant: the MMIO table is caller-pinned for this read-only overlap
  // query; no reference or backing pointer escapes it.
  return unsafe !mmioRegions.overlaps(base: base, end: end)
}

/// Whether an external-interrupt operand is valid. Identity zero is never a
/// wire identity and `UInt64.max` is the architectural all-interrupts wildcard;
/// every other identity must be within the positive implementation limit.
@_semantics("tarwin.context.any")
public func rvCoveGuestInterruptIDValid(
  _ interruptID: UInt64, maximumInterruptID: UInt64
) -> Bool {
  interruptID == UInt64.max || (interruptID != 0 && interruptID <= maximumInterruptID)
}

/// A COVG client for the calling TVM. It intentionally carries no supervisor
/// domain: the TSM/RDSM binds guest ECALLs to the domain that created the TVM.
/// Every method returns nil before the ECALL when operands are malformed or
/// unsupported by supplied machine evidence; a nonnil result is firmware's
/// exact error/value pair.
public struct RvCoveGuestInterface: Equatable, Sendable {
  @_semantics("tarwin.context.any")
  public init() {}

  /// Probe the COVG extension. This is live firmware evidence and is not
  /// inferred from the host-side COVH probe that created the TVM.
  @_semantics("tarwin.context.any")
  public func probeGuestSupport<M: RvCoveTransport>(machine: inout M) -> Bool {
    machine.probeExtension(RvCoveSBI.guestExtension)
  }

  @_semantics("tarwin.context.any")
  private func call<M: RvCoveTransport>(
    function: UInt32, arguments: RvCoveArguments, machine: inout M
  ) -> RvSBIReturn? {
    guard let selector = RvCoveGuestFunction.selector(function) else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.guestExtension, functionID: selector, arguments: arguments)
  }

  /// Mark a guest-physical range as emulated MMIO. Success is defined to exit
  /// to the host before execution resumes; this veneer only validates and
  /// transports the request.
  @_semantics("tarwin.context.any")
  public func addMMIORegion<M: RvCoveTransport>(
    base: UInt64,
    length: UInt64,
    guestPhysicalBits: UInt8,
    confidentialRegions: RvCoveMemoryRegionTable,
    sharedRegions: RvCoveMemoryRegionTable,
    mmioRegions: RvCoveMemoryRegionTable,
    machine: inout M
  ) -> RvSBIReturn? {
    // Invariant: the region tables are caller-pinned for validation, which
    // reads them without storing a reference or backing pointer.
    guard unsafe rvCoveGuestMMIOAdditionValid(
      base: base, length: length, guestPhysicalBits: guestPhysicalBits,
      confidentialRegions: confidentialRegions, sharedRegions: sharedRegions,
      mmioRegions: mmioRegions)
    else { return nil }
    return call(
      function: RvCoveGuestFunction.addMMIORegion,
      arguments: RvCoveArguments(base, length),
      machine: &machine)
  }

  /// Remove every MMIO region overlapping the requested range. Unlike add,
  /// exact overlap discovery is intentionally left to the TSM because the ABI
  /// defines removal over a range rather than one region identity.
  @_semantics("tarwin.context.any")
  public func removeMMIORegion<M: RvCoveTransport>(
    base: UInt64,
    length: UInt64,
    guestPhysicalBits: UInt8,
    machine: inout M
  ) -> RvSBIReturn? {
    guard rvCoveGuestPageRangeValid(
      base: base, length: length, guestPhysicalBits: guestPhysicalBits)
    else { return nil }
    return call(
      function: RvCoveGuestFunction.removeMMIORegion,
      arguments: RvCoveArguments(base, length),
      machine: &machine)
  }

  @_semantics("tarwin.context.any")
  public func shareMemoryRegion<M: RvCoveTransport>(
    base: UInt64,
    length: UInt64,
    guestPhysicalBits: UInt8,
    confidentialRegions: RvCoveMemoryRegionTable,
    sharedRegions: RvCoveMemoryRegionTable,
    mmioRegions: RvCoveMemoryRegionTable,
    machine: inout M
  ) -> RvSBIReturn? {
    // Invariant: the region tables are caller-pinned for validation, which
    // reads them without storing a reference or backing pointer.
    guard unsafe rvCoveGuestShareMemoryRegionValid(
      base: base, length: length, guestPhysicalBits: guestPhysicalBits,
      confidentialRegions: confidentialRegions, sharedRegions: sharedRegions,
      mmioRegions: mmioRegions)
    else { return nil }
    return call(
      function: RvCoveGuestFunction.shareMemoryRegion,
      arguments: RvCoveArguments(base, length),
      machine: &machine)
  }

  @_semantics("tarwin.context.any")
  public func unshareMemoryRegion<M: RvCoveTransport>(
    base: UInt64,
    length: UInt64,
    guestPhysicalBits: UInt8,
    sharedRegions: RvCoveMemoryRegionTable,
    mmioRegions: RvCoveMemoryRegionTable,
    machine: inout M
  ) -> RvSBIReturn? {
    // Invariant: the region tables are caller-pinned for validation, which
    // reads them without storing a reference or backing pointer.
    guard unsafe rvCoveGuestUnshareMemoryRegionValid(
      base: base, length: length, guestPhysicalBits: guestPhysicalBits,
      sharedRegions: sharedRegions, mmioRegions: mmioRegions)
    else { return nil }
    return call(
      function: RvCoveGuestFunction.unshareMemoryRegion,
      arguments: RvCoveArguments(base, length),
      machine: &machine)
  }

  @_semantics("tarwin.context.any")
  public func allowExternalInterrupt<M: RvCoveTransport>(
    interruptID: UInt64, maximumInterruptID: UInt64, machine: inout M
  ) -> RvSBIReturn? {
    guard rvCoveGuestInterruptIDValid(
      interruptID, maximumInterruptID: maximumInterruptID)
    else { return nil }
    return call(
      function: RvCoveGuestFunction.allowExternalInterrupt,
      arguments: RvCoveArguments(interruptID),
      machine: &machine)
  }

  @_semantics("tarwin.context.any")
  public func denyExternalInterrupt<M: RvCoveTransport>(
    interruptID: UInt64, maximumInterruptID: UInt64, machine: inout M
  ) -> RvSBIReturn? {
    guard rvCoveGuestInterruptIDValid(
      interruptID, maximumInterruptID: maximumInterruptID)
    else { return nil }
    return call(
      function: RvCoveGuestFunction.denyExternalInterrupt,
      arguments: RvCoveArguments(interruptID),
      machine: &machine)
  }

  /// Request the attestation-capabilities structure. The output extent is a
  /// page-aligned confidential memory range; validation does not assume it is
  /// exactly today's 336-byte structure because the ABI sizes the buffer in
  /// pages. The composition decodes exactly the current structure after the
  /// successful call.
  @_semantics("tarwin.context.any")
  public func getAttestationCapabilities<M: RvCoveTransport>(
    address: UInt64,
    size: UInt64,
    guestPhysicalBits: UInt8,
    confidentialRegions: RvCoveMemoryRegionTable,
    machine: inout M
  ) -> RvSBIReturn? {
    guard address & 4095 == 0, size & 4095 == 0,
      // Invariant: the confidential-region table is caller-pinned for this
      // read-only containment proof; no backing reference escapes it.
      unsafe rvCoveGuestRangeIsInRegion(
        base: address, length: size, guestPhysicalBits: guestPhysicalBits,
        regions: confidentialRegions)
    else { return nil }
    return call(
      function: RvCoveGuestFunction.getAttestationCapabilities,
      arguments: RvCoveArguments(address, size),
      machine: &machine)
  }

  /// Extend one runtime measurement with a digest produced by the advertised
  /// hash algorithm. The input length must be exactly that digest length; a
  /// shorter prefix or longer tail is not a measurement of the same value.
  @_semantics("tarwin.context.any")
  public func extendMeasurement<M: RvCoveTransport>(
    address: UInt64,
    length: UInt64,
    index: UInt64,
    capabilities: RvCoveGuestAttestationCapabilities,
    guestPhysicalBits: UInt8,
    confidentialRegions: RvCoveMemoryRegionTable,
    machine: inout M
  ) -> RvSBIReturn? {
    guard address & 4095 == 0,
      length == capabilities.hashAlgorithm.digestBytes,
      capabilities.measurementIndexIsRuntime(index),
      // Invariant: the confidential-region table is caller-pinned for this
      // read-only containment proof; no backing reference escapes it.
      unsafe rvCoveGuestRangeIsInRegion(
        base: address, length: length, guestPhysicalBits: guestPhysicalBits,
        regions: confidentialRegions)
    else { return nil }
    return call(
      function: RvCoveGuestFunction.extendMeasurement,
      arguments: RvCoveArguments(address, length, index),
      machine: &machine)
  }

  /// Request attestation evidence. Input key material, the challenge page and
  /// certificate output are all confidential extents at call time. The ABI
  /// carries no challenge length, so the containing page is the challenge
  /// extent; overlap ordering is the TSM implementation's behavior rather than
  /// an additional guest-ABI prohibition.
  @_semantics("tarwin.context.any")
  public func getEvidence<M: RvCoveTransport>(
    publicKeyAddress: UInt64,
    publicKeySize: UInt64,
    challengeAddress: UInt64,
    certificateFormat: UInt64,
    certificateAddress: UInt64,
    certificateSize: UInt64,
    capabilities: RvCoveGuestAttestationCapabilities,
    guestPhysicalBits: UInt8,
    confidentialRegions: RvCoveMemoryRegionTable,
    machine: inout M
  ) -> RvSBIReturn? {
    guard publicKeyAddress & 4095 == 0,
      challengeAddress & 4095 == 0,
      certificateAddress & 4095 == 0,
      capabilities.certificateFormats.containsExactlyOne(certificateFormat),
      // Invariant: the confidential-region table is caller-pinned for these
      // read-only containment proofs; no backing reference escapes them.
      unsafe rvCoveGuestRangeIsInRegion(
        base: publicKeyAddress, length: publicKeySize,
        guestPhysicalBits: guestPhysicalBits, regions: confidentialRegions),
      unsafe rvCoveGuestRangeIsInRegion(
        base: challengeAddress, length: 4096,
        guestPhysicalBits: guestPhysicalBits, regions: confidentialRegions),
      unsafe rvCoveGuestRangeIsInRegion(
        base: certificateAddress, length: certificateSize,
        guestPhysicalBits: guestPhysicalBits, regions: confidentialRegions)
    else { return nil }
    return call(
      function: RvCoveGuestFunction.getEvidence,
      arguments: RvCoveArguments(
        publicKeyAddress, publicKeySize, challengeAddress,
        certificateFormat, certificateAddress, certificateSize),
      machine: &machine)
  }

  /// Retrieve the local-attestation secret into a confidential buffer. The ABI
  /// bounds the buffer to one page but does not require its length to be page
  /// granular.
  @_semantics("tarwin.context.any")
  public func retrieveSecret<M: RvCoveTransport>(
    address: UInt64,
    size: UInt64,
    guestPhysicalBits: UInt8,
    confidentialRegions: RvCoveMemoryRegionTable,
    machine: inout M
  ) -> RvSBIReturn? {
    guard address & 4095 == 0, size <= 4096,
      // Invariant: the confidential-region table is caller-pinned for this
      // read-only containment proof; no backing reference escapes it.
      unsafe rvCoveGuestRangeIsInRegion(
        base: address, length: size, guestPhysicalBits: guestPhysicalBits,
        regions: confidentialRegions)
    else { return nil }
    return call(
      function: RvCoveGuestFunction.retrieveSecret,
      arguments: RvCoveArguments(address, size),
      machine: &machine)
  }

  /// Read one initial or runtime measurement. The output may be larger than
  /// the digest, but never smaller; the whole output extent must be inside
  /// confidential memory so no partially disclosed tail can be treated as a
  /// measurement byte.
  @_semantics("tarwin.context.any")
  public func readMeasurement<M: RvCoveTransport>(
    address: UInt64,
    size: UInt64,
    index: UInt64,
    capabilities: RvCoveGuestAttestationCapabilities,
    guestPhysicalBits: UInt8,
    confidentialRegions: RvCoveMemoryRegionTable,
    machine: inout M
  ) -> RvSBIReturn? {
    guard address & 4095 == 0,
      size >= capabilities.hashAlgorithm.digestBytes,
      capabilities.measurementIndexIsActive(index),
      // Invariant: the confidential-region table is caller-pinned for this
      // read-only containment proof; no backing reference escapes it.
      unsafe rvCoveGuestRangeIsInRegion(
        base: address, length: size, guestPhysicalBits: guestPhysicalBits,
        regions: confidentialRegions)
    else { return nil }
    return call(
      function: RvCoveGuestFunction.readMeasurement,
      arguments: RvCoveArguments(address, size, index),
      machine: &machine)
  }
}

/// CoVE interrupt virtualization evidence for AIA-capable confidential VMs.
///
/// COVI extends COVH only when both TSM and hardware advertise AIA support.
/// The architecture rules are exact: the virtual IMSIC address layout must be
/// a legal instance of the same group/hart/guest index scheme used for host
/// interrupt files, nested guest files require explicit implementation
/// evidence, interrupt identities come from the architectural IMSIC namespace
/// and bind masks carry no bit-zero or missing-file fiction.
public enum RvCoveAIAParametersLayout {
  public static let imsicBase = 0
  public static let groupIndexBits = 8
  public static let groupIndexShift = 12
  public static let hartIndexBits = 16
  public static let guestIndexBits = 20
  public static let guestsPerHart = 24
  public static let padding = 28
  public static let byteCount = 32
}

/// The validated contents of `tvm_aia_params`. Widths are architectural
/// address-layout facts, not implementation policy numbers. Validation uses
/// the same IMSIC target constructor as host AIA routing so overlapping or
/// impossible index fields cannot become a different virtual machine layout.
public struct RvCoveAIAParameters: Equatable, Sendable {
  public let imsicBase: UInt64
  public let groupIndexBits: UInt8
  public let groupIndexShift: UInt8
  public let hartIndexBits: UInt8
  public let guestIndexBits: UInt8
  public let guestsPerHart: UInt32

  @_semantics("tarwin.context.any")
  public init?(
    imsicBase: UInt64,
    groupIndexBits: UInt8,
    groupIndexShift: UInt8,
    hartIndexBits: UInt8,
    guestIndexBits: UInt8,
    guestsPerHart: UInt32,
    nestedIMSICVirtualization: Bool
  ) {
    guard groupIndexShift >= 24,
      guestsPerHart <= 63,
      guestsPerHart == 0 || nestedIMSICVirtualization
    else { return nil }

    // The total files are the supervisor file plus guests_per_hart. Find the
    // least guest-index width that can name that many file positions. This is
    // exact power-of-two arithmetic for counts bounded to 64.
    var requiredGuestBits: UInt8 = 0
    var capacity: UInt64 = 1
    let requiredPositions = UInt64(guestsPerHart) + 1
    while capacity < requiredPositions {
      requiredGuestBits += 1
      capacity <<= 1
    }
    guard guestIndexBits >= requiredGuestBits else { return nil }

    // Prove the base form and the widest representable group/hart/guest index
    // against the production IMSIC address-layout validator. This catches
    // overlaps between fields and addresses above the architectural input
    // range without duplicating that logic here.
    func widthLimit(_ bits: UInt8) -> UInt32 {
      bits == 0 || bits >= 32 ? 0 : (UInt32(1) << bits) - 1
    }
    guard RvIMSIC.interruptFileAddress(
      base: imsicBase,
      guestIndexBits: guestIndexBits,
      hartIndexBits: hartIndexBits,
      groupIndexBits: groupIndexBits,
      groupIndexShift: groupIndexShift,
      hartIndex: 0,
      guestIndex: 0,
      groupIndex: 0) != nil,
      RvIMSIC.interruptFileAddress(
        base: imsicBase,
        guestIndexBits: guestIndexBits,
        hartIndexBits: hartIndexBits,
        groupIndexBits: groupIndexBits,
        groupIndexShift: groupIndexShift,
        hartIndex: widthLimit(hartIndexBits),
        guestIndex: widthLimit(guestIndexBits),
        groupIndex: widthLimit(groupIndexBits)) != nil
    else { return nil }

    self.imsicBase = imsicBase
    self.groupIndexBits = groupIndexBits
    self.groupIndexShift = groupIndexShift
    self.hartIndexBits = hartIndexBits
    self.guestIndexBits = guestIndexBits
    self.guestsPerHart = guestsPerHart
  }

  /// Decode the exact 32-byte little-endian ABI structure. The trailing C
  /// structure padding is part of the image and must be zero; nonzero padding
  /// is malformed firmware/host input rather than future capability evidence.
  // Invariant: `image.count == byteCount` is proved before every typed load;
  // all constant offsets below are inside those 32 bytes.
  @_semantics("tarwin.context.any")
  public init?(from image: UnsafeRawBufferPointer, nestedIMSICVirtualization: Bool) {
    guard image.count == RvCoveAIAParametersLayout.byteCount,
      image.count >= RvCoveAIAParametersLayout.padding + 4
    else { return nil }
    let base = unsafe image.loadUnaligned(
      fromByteOffset: RvCoveAIAParametersLayout.imsicBase, as: UInt64.self)
    let groupBits32 = unsafe image.loadUnaligned(
      fromByteOffset: RvCoveAIAParametersLayout.groupIndexBits, as: UInt32.self)
    let groupShift32 = unsafe image.loadUnaligned(
      fromByteOffset: RvCoveAIAParametersLayout.groupIndexShift, as: UInt32.self)
    let hartBits32 = unsafe image.loadUnaligned(
      fromByteOffset: RvCoveAIAParametersLayout.hartIndexBits, as: UInt32.self)
    let guestBits32 = unsafe image.loadUnaligned(
      fromByteOffset: RvCoveAIAParametersLayout.guestIndexBits, as: UInt32.self)
    let guests = unsafe image.loadUnaligned(
      fromByteOffset: RvCoveAIAParametersLayout.guestsPerHart, as: UInt32.self)
    let padding = unsafe image.loadUnaligned(
      fromByteOffset: RvCoveAIAParametersLayout.padding, as: UInt32.self)
    guard padding == 0,
      groupBits32 <= UInt32(UInt8.max), groupShift32 <= UInt32(UInt8.max),
      hartBits32 <= UInt32(UInt8.max), guestBits32 <= UInt32(UInt8.max)
    else { return nil }
    self.init(
      imsicBase: base,
      groupIndexBits: UInt8(groupBits32),
      groupIndexShift: UInt8(groupShift32),
      hartIndexBits: UInt8(hartBits32),
      guestIndexBits: UInt8(guestBits32),
      guestsPerHart: guests,
      nestedIMSICVirtualization: nestedIMSICVirtualization)
  }
}

/// Validate a COVI bind/rebind IMSIC mask. Bit zero is always zero in the
/// hgeie/hgeip numbering form, and the number of set bits must equal the
/// supervisor file plus every configured guest file. The bits need not be
/// contiguous: the mask names concrete confidential interrupt files assigned
/// by the platform, not a virtual ordinal range.
@_semantics("tarwin.context.any")
public func rvCoveAIABindMaskValid(_ mask: UInt64, guestsPerHart: UInt32) -> Bool {
  guard mask & 1 == 0, guestsPerHart <= 63 else { return false }
  return UInt32(mask.nonzeroBitCount) == guestsPerHart + 1
}

/// Validate an injected external interrupt identity. Zero remains impossible
/// even though the COVI parameter is an unsigned long; the identity namespace
/// is the IMSIC's architectural one.
@_semantics("tarwin.context.any")
public func rvCoveInjectedInterruptValid(_ identity: UInt64) -> Bool {
  identity <= UInt64(RvIMSIC.maximumIdentity) && RvIMSIC.identityValid(UInt32(identity))
}

/// Validate a confidential IMSIC page address for conversion or reclamation.
/// Interrupt-file pages are naturally page-aligned host-physical objects.
@_semantics("tarwin.context.any")
public func rvCoveIMSICPageValid(_ address: UInt64, hostPhysicalBits: UInt8) -> Bool {
  address != 0 && address & 4095 == 0
    && rvCoveHostPageRunValid(base: address, pages: 1, hostPhysicalBits: hostPhysicalBits)
}

/// Exact host-visible state of one vCPU's confidential interrupt-file binding.
/// COVI's ordering constraints are physical-CPU constraints, not merely phase
/// bits: unbind operations run on the CPU to which the vCPU is bound, rebind
/// begins on the destination CPU, cloning runs on the old source CPU after
/// the TVM fence, and rebind ends on the same destination CPU that began it.
/// The old interrupt-file mask remains visible until the end transition;
/// storing the destination mask early would falsely describe the file still
/// owning the vCPU's live interrupt state.
public struct RvCoveInterruptBinding: Equatable, Sendable {
  public enum Phase: UInt8, Equatable, Sendable {
    case unbound = 0
    case bound = 1
    case unbinding = 2
    case rebindAwaitingClone = 3
    case rebindAwaitingEnd = 4
  }

  public private(set) var phase: Phase = .unbound
  /// Interrupt-file mask in force, or zero while unbound.
  public private(set) var mask: UInt64 = 0
  /// Dense logical processor to which the vCPU is bound, or `UInt64.max`.
  public private(set) var boundProcessor: UInt64 = .max
  /// Destination mask and processor of an in-progress rebind.
  public private(set) var pendingMask: UInt64 = 0
  public private(set) var rebindDestinationProcessor: UInt64 = .max
  /// Source processor whose old interrupt file must perform the clone.
  public private(set) var rebindSourceProcessor: UInt64 = .max

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  private static func processorValid(_ processor: UInt64) -> Bool {
    processor < RvLogicalProcessor.limit
  }

  @_semantics("tarwin.context.any")
  public func canBind(mask newMask: UInt64, guestsPerHart: UInt32, processor: UInt64) -> Bool {
    phase == .unbound && Self.processorValid(processor)
      && rvCoveAIABindMaskValid(newMask, guestsPerHart: guestsPerHart)
  }

  @_semantics("tarwin.context.any")
  public mutating func bind(mask newMask: UInt64, guestsPerHart: UInt32, processor: UInt64) -> Bool {
    guard canBind(mask: newMask, guestsPerHart: guestsPerHart, processor: processor)
    else { return false }
    mask = newMask
    boundProcessor = processor
    phase = .bound
    return true
  }

  @_semantics("tarwin.context.any")
  public func canBeginUnbind(processor: UInt64) -> Bool {
    phase == .bound && processor == boundProcessor
  }

  @_semantics("tarwin.context.any")
  public mutating func beginUnbind(processor: UInt64) -> Bool {
    guard canBeginUnbind(processor: processor) else { return false }
    phase = .unbinding
    return true
  }

  @_semantics("tarwin.context.any")
  public func canEndUnbind(processor: UInt64, tvmFenceCompleted: Bool) -> Bool {
    phase == .unbinding && processor == boundProcessor && tvmFenceCompleted
  }

  @_semantics("tarwin.context.any")
  public mutating func endUnbind(processor: UInt64, tvmFenceCompleted: Bool) -> Bool {
    guard canEndUnbind(processor: processor, tvmFenceCompleted: tvmFenceCompleted)
    else { return false }
    mask = 0
    boundProcessor = .max
    phase = .unbound
    return true
  }

  @_semantics("tarwin.context.any")
  public func canBeginRebind(
    mask newMask: UInt64, guestsPerHart: UInt32, processor: UInt64
  ) -> Bool {
    phase == .bound && Self.processorValid(processor)
      && rvCoveAIABindMaskValid(newMask, guestsPerHart: guestsPerHart)
  }

  /// Start a migration rebind on its destination logical processor. The live
  /// mask and bound processor intentionally remain the old ones until end.
  @_semantics("tarwin.context.any")
  public mutating func beginRebind(
    mask newMask: UInt64, guestsPerHart: UInt32, processor: UInt64
  ) -> Bool {
    guard canBeginRebind(mask: newMask, guestsPerHart: guestsPerHart, processor: processor)
    else { return false }
    pendingMask = newMask
    rebindDestinationProcessor = processor
    rebindSourceProcessor = boundProcessor
    phase = .rebindAwaitingClone
    return true
  }

  @_semantics("tarwin.context.any")
  public func canCloneAfterFence(processor: UInt64, tvmFenceCompleted: Bool) -> Bool {
    phase == .rebindAwaitingClone && tvmFenceCompleted
      && processor == rebindSourceProcessor
  }

  @_semantics("tarwin.context.any")
  public mutating func cloneAfterFence(processor: UInt64, tvmFenceCompleted: Bool) -> Bool {
    guard canCloneAfterFence(processor: processor, tvmFenceCompleted: tvmFenceCompleted)
    else { return false }
    phase = .rebindAwaitingEnd
    return true
  }

  @_semantics("tarwin.context.any")
  public func canEndRebind(processor: UInt64) -> Bool {
    phase == .rebindAwaitingEnd && processor == rebindDestinationProcessor
  }

  @_semantics("tarwin.context.any")
  public mutating func endRebind(processor: UInt64) -> Bool {
    guard canEndRebind(processor: processor) else { return false }
    mask = pendingMask
    boundProcessor = rebindDestinationProcessor
    pendingMask = 0
    rebindDestinationProcessor = .max
    rebindSourceProcessor = .max
    phase = .bound
    return true
  }
}

/// COVI function numbers in the base CoVE namespace.
public enum RvCoveInterruptFunction {
  public static let initializeTVMAIA: UInt32 = 0
  public static let setCPUIMSICAddress: UInt32 = 1
  public static let convertIMSIC: UInt32 = 2
  public static let reclaimIMSIC: UInt32 = 3
  public static let bindIMSIC: UInt32 = 4
  public static let unbindBegin: UInt32 = 5
  public static let unbindEnd: UInt32 = 6
  public static let injectCPU: UInt32 = 7
  public static let rebindBegin: UInt32 = 8
  public static let rebindClone: UInt32 = 9
  public static let rebindEnd: UInt32 = 10
}

/// Validate the exact vCPU-local IMSIC address form for hart zero/group zero.
/// CoVE permits configurations whose group or hart naming is machine-specific;
/// composition supplies the final group and hart index, while this primitive
/// proves the address is one legal result of the validated parameter block
/// rather than merely page-aligned memory.
@_semantics("tarwin.context.any")
public func rvCoveCPUIMSICAddressValid(
  _ address: UInt64,
  parameters: RvCoveAIAParameters,
  hartIndex: UInt32,
  groupIndex: UInt32,
  guestIndex: UInt32 = 0
) -> Bool {
  RvIMSIC.interruptFileAddress(
    base: parameters.imsicBase,
    guestIndexBits: parameters.guestIndexBits,
    hartIndexBits: parameters.hartIndexBits,
    groupIndexBits: parameters.groupIndexBits,
    groupIndexShift: parameters.groupIndexShift,
    hartIndex: hartIndex,
    guestIndex: guestIndex,
    groupIndex: groupIndex) == address
}

/// A domain-scoped COVI client. Construction requires both active-domain and
/// explicit AIA capability evidence. The methods update
/// `RvCoveInterruptBinding` only after a successful firmware transition, so a
/// rejected ECALL cannot leave local sequencing ahead of the TSM.
public struct RvCoveInterruptInterface: Equatable, Sendable {
  public let domain: UInt8

  @_semantics("tarwin.context.any")
  public init?(domain: UInt8, activeDomains: RvCoveActiveDomains, aiaCapable: Bool) {
    guard aiaCapable, activeDomains.contains(domain: domain) else { return nil }
    self.domain = domain
  }

  @_semantics("tarwin.context.any")
  private func packedFunction(_ function: UInt32) -> UInt32 {
    (UInt32(domain) << 26) | function
  }

  @_semantics("tarwin.context.any")
  public func probeSupport<M: RvCoveTransport>(machine: inout M) -> Bool {
    machine.probeExtension(RvCoveSBI.interruptExtension)
  }

  @_semantics("tarwin.context.any")
  public func initializeTVMAIA<M: RvCoveTransport>(
    guestID: UInt64, parametersPhysicalAddress: UInt64,
    parameters: RvCoveAIAParameters, machine: inout M
  ) -> RvSBIReturn? {
    // The parameter value is validated before the call. The physical memory
    // backing is owned by the composition; a null address is malformed here,
    // while the exact non-confidential ownership proof cannot be architectural
    // register evidence.
    guard parametersPhysicalAddress != 0 else { return nil }
    _ = parameters
    return machine.call(
      extensionID: RvCoveSBI.interruptExtension,
      functionID: packedFunction(RvCoveInterruptFunction.initializeTVMAIA),
      arguments: RvCoveArguments(
        guestID, parametersPhysicalAddress,
        UInt64(RvCoveAIAParametersLayout.byteCount)))
  }

  @_semantics("tarwin.context.any")
  public func setCPUIMSICAddress<M: RvCoveTransport>(
    guestID: UInt64, vcpuID: UInt64, address: UInt64,
    parameters: RvCoveAIAParameters, hartIndex: UInt32, groupIndex: UInt32,
    maximumVCPUs: UInt64, machine: inout M
  ) -> RvSBIReturn? {
    guard vcpuID < maximumVCPUs,
      rvCoveCPUIMSICAddressValid(
        address, parameters: parameters, hartIndex: hartIndex, groupIndex: groupIndex)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.interruptExtension,
      functionID: packedFunction(RvCoveInterruptFunction.setCPUIMSICAddress),
      arguments: RvCoveArguments(guestID, vcpuID, address))
  }

  /// Convert one confidential guest interrupt-file page. COVI explicitly
  /// requires the COVH global/local fence sequence before assignment, so the
  /// accepted conversion joins the same serialized batch as ordinary pages.
  @_semantics("tarwin.context.any")
  public func convertIMSIC<M: RvCoveTransport>(
    pageAddress: UInt64, hostPhysicalBits: UInt8,
    conversion: inout RvCovePageConversion, machine: inout M
  ) -> RvSBIReturn? {
    guard rvCoveIMSICPageValid(pageAddress, hostPhysicalBits: hostPhysicalBits),
      conversion.canBegin(base: pageAddress, pages: 1, hostPhysicalBits: hostPhysicalBits)
    else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.interruptExtension,
      functionID: packedFunction(RvCoveInterruptFunction.convertIMSIC),
      arguments: RvCoveArguments(pageAddress))
    if result.succeeded {
      precondition(conversion.begin(
        base: pageAddress, pages: 1, hostPhysicalBits: hostPhysicalBits))
    }
    return result
  }

  @_semantics("tarwin.context.any")
  public func reclaimIMSIC<M: RvCoveTransport>(
    pageAddress: UInt64, hostPhysicalBits: UInt8, machine: inout M
  ) -> RvSBIReturn? {
    guard rvCoveIMSICPageValid(pageAddress, hostPhysicalBits: hostPhysicalBits)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.interruptExtension,
      functionID: packedFunction(RvCoveInterruptFunction.reclaimIMSIC),
      arguments: RvCoveArguments(pageAddress))
  }

  @_semantics("tarwin.context.any")
  public func bind<M: RvCoveTransport>(
    guestID: UInt64, vcpuID: UInt64, mask: UInt64,
    guestsPerHart: UInt32, maximumVCPUs: UInt64, processor: UInt64,
    binding: inout RvCoveInterruptBinding, machine: inout M
  ) -> RvSBIReturn? {
    guard vcpuID < maximumVCPUs,
      binding.canBind(mask: mask, guestsPerHart: guestsPerHart, processor: processor)
    else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.interruptExtension,
      functionID: packedFunction(RvCoveInterruptFunction.bindIMSIC),
      arguments: RvCoveArguments(guestID, vcpuID, mask))
    if result.succeeded {
      precondition(binding.bind(mask: mask, guestsPerHart: guestsPerHart, processor: processor))
    }
    return result
  }

  @_semantics("tarwin.context.any")
  public func beginUnbind<M: RvCoveTransport>(
    guestID: UInt64, vcpuID: UInt64, maximumVCPUs: UInt64, processor: UInt64,
    binding: inout RvCoveInterruptBinding, machine: inout M
  ) -> RvSBIReturn? {
    guard vcpuID < maximumVCPUs, binding.canBeginUnbind(processor: processor) else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.interruptExtension,
      functionID: packedFunction(RvCoveInterruptFunction.unbindBegin),
      arguments: RvCoveArguments(guestID, vcpuID))
    if result.succeeded { precondition(binding.beginUnbind(processor: processor)) }
    return result
  }

  @_semantics("tarwin.context.any")
  public func endUnbind<M: RvCoveTransport>(
    guestID: UInt64, vcpuID: UInt64, maximumVCPUs: UInt64, processor: UInt64,
    tvmFenceCompleted: Bool,
    binding: inout RvCoveInterruptBinding, machine: inout M
  ) -> RvSBIReturn? {
    guard vcpuID < maximumVCPUs,
      binding.canEndUnbind(processor: processor, tvmFenceCompleted: tvmFenceCompleted)
    else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.interruptExtension,
      functionID: packedFunction(RvCoveInterruptFunction.unbindEnd),
      arguments: RvCoveArguments(guestID, vcpuID))
    if result.succeeded {
      precondition(binding.endUnbind(processor: processor, tvmFenceCompleted: true))
    }
    return result
  }

  @_semantics("tarwin.context.any")
  public func injectInterrupt<M: RvCoveTransport>(
    guestID: UInt64, vcpuID: UInt64, identity: UInt64, maximumVCPUs: UInt64,
    machine: inout M
  ) -> RvSBIReturn? {
    guard vcpuID < maximumVCPUs, rvCoveInjectedInterruptValid(identity)
    else { return nil }
    return machine.call(
      extensionID: RvCoveSBI.interruptExtension,
      functionID: packedFunction(RvCoveInterruptFunction.injectCPU),
      arguments: RvCoveArguments(guestID, vcpuID, identity))
  }

  @_semantics("tarwin.context.any")
  public func beginRebind<M: RvCoveTransport>(
    guestID: UInt64, vcpuID: UInt64, mask: UInt64,
    guestsPerHart: UInt32, maximumVCPUs: UInt64, processor: UInt64,
    binding: inout RvCoveInterruptBinding, machine: inout M
  ) -> RvSBIReturn? {
    guard vcpuID < maximumVCPUs,
      binding.canBeginRebind(mask: mask, guestsPerHart: guestsPerHart, processor: processor)
    else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.interruptExtension,
      functionID: packedFunction(RvCoveInterruptFunction.rebindBegin),
      arguments: RvCoveArguments(guestID, vcpuID, mask))
    if result.succeeded {
      precondition(binding.beginRebind(
        mask: mask, guestsPerHart: guestsPerHart, processor: processor))
    }
    return result
  }

  @_semantics("tarwin.context.any")
  public func cloneRebind<M: RvCoveTransport>(
    guestID: UInt64, vcpuID: UInt64, maximumVCPUs: UInt64, processor: UInt64,
    tvmFenceCompleted: Bool,
    binding: inout RvCoveInterruptBinding, machine: inout M
  ) -> RvSBIReturn? {
    guard vcpuID < maximumVCPUs,
      binding.canCloneAfterFence(processor: processor, tvmFenceCompleted: tvmFenceCompleted)
    else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.interruptExtension,
      functionID: packedFunction(RvCoveInterruptFunction.rebindClone),
      arguments: RvCoveArguments(guestID, vcpuID))
    if result.succeeded {
      precondition(binding.cloneAfterFence(processor: processor, tvmFenceCompleted: true))
    }
    return result
  }

  @_semantics("tarwin.context.any")
  public func endRebind<M: RvCoveTransport>(
    guestID: UInt64, vcpuID: UInt64, maximumVCPUs: UInt64, processor: UInt64,
    binding: inout RvCoveInterruptBinding, machine: inout M
  ) -> RvSBIReturn? {
    guard vcpuID < maximumVCPUs, binding.canEndRebind(processor: processor)
    else { return nil }
    let result = machine.call(
      extensionID: RvCoveSBI.interruptExtension,
      functionID: packedFunction(RvCoveInterruptFunction.rebindEnd),
      arguments: RvCoveArguments(guestID, vcpuID))
    if result.succeeded { precondition(binding.endRebind(processor: processor)) }
    return result
  }
}

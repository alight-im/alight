/// AMD Secure Nested Paging reverse-map-table machine primitives (Tarwin
/// §23.6). SEV-SNP evidence tells composition that the machine can protect a
/// guest; these are the exact host operations that bind guest ownership into
/// the CPU's reverse map table. They remain architecture-only primitives:
/// composition owns RMP activation and population, the direct-map split that
/// keeps host accesses from faulting across mixed ownership, ASID allocation,
/// guest launch, measurement and attestation.
///
/// Two representations are deliberately separated here. RMPUPDATE consumes a
/// canonical 16-byte request image. RMPREAD produces a 16-byte architectural
/// evidence image in a similar layout but with an additional huge-page region
/// status bit. The raw in-memory RMP entry format is processor-model-specific
/// on machines without RMPREAD and is not represented by this architecture
/// package: Tarwin uses RMPREAD machines for exact cross-model evidence
/// instead of guessing at a model-private table format.

/// Architectural RMP entry sizes implemented by current SEV-SNP hardware.
/// RMP entries describe either one 4 KiB system-physical page or one aligned
/// 2 MiB system-physical region. Larger RMP granules are not architectural
/// here merely because x64 paging has larger leaf sizes.
public enum X64RMPPageSize: UInt8, Equatable, Sendable {
  case page4KiB = 0
  case page2MiB = 1

  @_semantics("tarwin.context.any")
  public var bytes: UInt64 { self == .page2MiB ? 1 << 21 : 1 << 12 }

  /// Decode the input image's page-size byte. The byte is exactly zero or
  /// one in an RMPUPDATE image; RMPREAD's bit one is evidence for a different
  /// fact and is decoded by `X64RMPReadEntry` instead.
  @_semantics("tarwin.context.any")
  public init?(inputByte: UInt8) {
    switch inputByte {
    case 0: self = .page4KiB
    case 1: self = .page2MiB
    default: return nil
    }
  }
}

/// Numeric machine status values returned in EAX by the RMP instructions.
/// Unknown nonzero values remain exact failure evidence; they are never
/// folded into success or into another architecture-defined cause.
public enum X64RMPMachineStatus {
  public static let success: UInt32 = 0
  /// RMPUPDATE found both 4 KiB and 2 MiB ownership overlapping the region.
  public static let updateOverlap: UInt32 = 4
  /// PSMASH lost a concurrent-use race for the region.
  public static let smashInUse: UInt32 = 3
  /// RMPADJUST rejected malformed or architecturally inconsistent input.
  public static let adjustInput: UInt32 = 1
  /// RMPADJUST rejected an adjustment the current VMPL may not perform.
  public static let adjustPermission: UInt32 = 2
  /// RMPADJUST found a validation-state granule different from its input.
  public static let adjustSizeMismatch: UInt32 = 6
}

/// Numeric machine status values returned in EAX by PVALIDATE. Unknown
/// nonzero values remain exact failure evidence; the separate carry output
/// is never folded into this status space.
public enum X64PValidateMachineStatus {
  public static let success: UInt32 = 0
  /// The instruction rejected malformed or architecturally inconsistent input.
  public static let input: UInt32 = 1
  /// The supplied RMP granule does not match the validation state granule.
  public static let sizeMismatch: UInt32 = 6
}

/// Canonical RMPUPDATE request state. `systemPhysicalAddress` is not stored
/// in the image: it is the instruction's RAX input and is validated at the
/// operation boundary. The image instead describes the ownership the update
/// installs for that system-physical page or region.
///
/// A shared hypervisor-owned page has one canonical representation: not
/// assigned, zero guest physical address, not immutable and ASID zero. The
/// architecture requires composition to use that representation rather than
/// passing ignored nonzero fields whose machine meaning can change in a
/// later model. A guest-private page must have a naturally aligned guest
/// physical address and a nonzero ASID admitted by the machine's SVM ASID
/// evidence. ASID enumeration and allocation remain composition evidence;
/// `maximumASID` is supplied here so the primitive never guesses a limit.
public struct X64RMPUpdateState: Equatable, Sendable {
  public static let imageBytes = 16

  public let guestPhysicalAddress: UInt64
  public let assigned: Bool
  public let pageSize: X64RMPPageSize
  public let immutable: Bool
  public let asid: UInt32

  @_semantics("tarwin.context.any")
  private init(
    uncheckedGuestPhysicalAddress guestPhysicalAddress: UInt64,
    assigned: Bool,
    pageSize: X64RMPPageSize,
    immutable: Bool,
    asid: UInt32
  ) {
    self.guestPhysicalAddress = guestPhysicalAddress
    self.assigned = assigned
    self.pageSize = pageSize
    self.immutable = immutable
    self.asid = asid
  }

  @_semantics("tarwin.context.any")
  public init?(
    guestPhysicalAddress: UInt64,
    assigned: Bool,
    pageSize: X64RMPPageSize,
    immutable: Bool,
    asid: UInt32,
    maximumASID: UInt32
  ) {
    guard pageSize.bytes != 0, guestPhysicalAddress & (pageSize.bytes - 1) == 0
    else { return nil }
    if assigned {
      guard asid != 0, maximumASID != 0, asid <= maximumASID else { return nil }
    } else {
      guard guestPhysicalAddress == 0, !immutable, asid == 0 else { return nil }
    }
    self.init(
      uncheckedGuestPhysicalAddress: guestPhysicalAddress, assigned: assigned,
      pageSize: pageSize, immutable: immutable, asid: asid)
  }

  /// Canonical hypervisor-owned/shared state for one RMPUPDATE target. The
  /// page-size bit still matters: it selects whether this update covers one
  /// 4 KiB entry or an aligned 2 MiB region.
  @_semantics("tarwin.context.any")
  public static func hypervisorShared(pageSize: X64RMPPageSize) -> Self {
    Self(
      uncheckedGuestPhysicalAddress: 0, assigned: false, pageSize: pageSize,
      immutable: false, asid: 0)
  }

  /// Canonical guest-private state. `maximumASID` is machine evidence from
  /// the SVM ASID enumeration, not a policy count of currently free ASIDs.
  @_semantics("tarwin.context.any")
  public static func guestPrivate(
    guestPhysicalAddress: UInt64,
    asid: UInt32,
    immutable: Bool,
    pageSize: X64RMPPageSize,
    maximumASID: UInt32
  ) -> Self? {
    Self(
      guestPhysicalAddress: guestPhysicalAddress, assigned: true,
      pageSize: pageSize, immutable: immutable, asid: asid,
      maximumASID: maximumASID)
  }

  /// Serialize exactly the 16-byte architectural RMPUPDATE input image in
  /// little-endian order. Returns false without any store when the storage is
  /// not exactly one image or has no base address.
  // Invariant: The guard proved exactly 16 bytes at a non-nil base; every
  // byte store below uses a fixed offset below 16. No pointer escapes the
  // caller-owned storage.
  @_semantics("tarwin.context.any")
  public func writeImage(
    into storage: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard storage.count == Self.imageBytes, let base = storage.baseAddress else { return false }
    var value = guestPhysicalAddress
    var offset = 0
    while offset < 8 {
      unsafe base.storeBytes(of: UInt8(value & 0xff), toByteOffset: offset, as: UInt8.self)
      value >>= 8
      offset += 1
    }
    unsafe base.storeBytes(of: assigned ? 1 : 0, toByteOffset: 8, as: UInt8.self)
    unsafe base.storeBytes(of: pageSize.rawValue, toByteOffset: 9, as: UInt8.self)
    unsafe base.storeBytes(of: immutable ? 1 : 0, toByteOffset: 10, as: UInt8.self)
    unsafe base.storeBytes(of: 0, toByteOffset: 11, as: UInt8.self)
    var asidValue = asid
    offset = 12
    while offset < 16 {
      unsafe base.storeBytes(of: UInt8(asidValue & 0xff), toByteOffset: offset, as: UInt8.self)
      asidValue >>= 8
      offset += 1
    }
    return true
  }

  /// Decode and validate one RMPUPDATE input image. Reserved bytes and
  /// noncanonical boolean encodings are malformed rather than ignored because
  /// this package never passes state to hardware whose meaning it cannot
  /// prove. `maximumASID` is again machine evidence, not policy.
  // Invariant: The guard proved exactly 16 bytes at a non-nil base; every
  // byte load below uses a fixed offset below 16. No pointer escapes the
  // caller-owned image.
  @_semantics("tarwin.context.any")
  public init?(image: UnsafeRawBufferPointer, maximumASID: UInt32) {
    guard image.count == Self.imageBytes, let base = image.baseAddress else { return nil }
    var gpa: UInt64 = 0
    var offset = 0
    while offset < 8 {
      let byte = unsafe base.loadUnaligned(fromByteOffset: offset, as: UInt8.self)
      gpa |= UInt64(byte) << UInt64(offset * 8)
      offset += 1
    }
    let assignedByte = unsafe base.loadUnaligned(fromByteOffset: 8, as: UInt8.self)
    let sizeByte = unsafe base.loadUnaligned(fromByteOffset: 9, as: UInt8.self)
    let immutableByte = unsafe base.loadUnaligned(fromByteOffset: 10, as: UInt8.self)
    let reserved = unsafe base.loadUnaligned(fromByteOffset: 11, as: UInt8.self)
    guard assignedByte <= 1, immutableByte <= 1, reserved == 0,
      let pageSize = X64RMPPageSize(inputByte: sizeByte)
    else { return nil }
    var asid: UInt32 = 0
    offset = 12
    while offset < 16 {
      let byte = unsafe base.loadUnaligned(fromByteOffset: offset, as: UInt8.self)
      asid |= UInt32(byte) << UInt32((offset - 12) * 8)
      offset += 1
    }
    self.init(
      guestPhysicalAddress: gpa, assigned: assignedByte != 0,
      pageSize: pageSize, immutable: immutableByte != 0, asid: asid,
      maximumASID: maximumASID)
  }
}

/// Architectural evidence image returned by RMPREAD. The instruction writes
/// the guest physical address as a byte address, assigned/page-size/immutable
/// booleans as one-byte fields, the architectural two-megabyte region status
/// bit beside the page-size bit, and the owning ASID. Reserved bits must be zero
/// for this package to interpret the image; a future machine extension is
/// missing evidence, never silently truncated state.
public struct X64RMPReadEntry: Equatable, Sendable {
  public static let imageBytes = 16

  public let guestPhysicalAddress: UInt64
  public let assigned: Bool
  public let pageSize: X64RMPPageSize
  public let hugePageRegionStatus: Bool
  public let immutable: Bool
  public let asid: UInt32

  @_semantics("tarwin.context.any")
  public init(
    guestPhysicalAddress: UInt64,
    assigned: Bool,
    pageSize: X64RMPPageSize,
    hugePageRegionStatus: Bool,
    immutable: Bool,
    asid: UInt32
  ) {
    self.guestPhysicalAddress = guestPhysicalAddress
    self.assigned = assigned
    self.pageSize = pageSize
    self.hugePageRegionStatus = hugePageRegionStatus
    self.immutable = immutable
    self.asid = asid
  }

  // Invariant: The guard proved exactly 16 bytes at a non-nil base; every
  // byte load below uses a fixed offset below 16. No pointer escapes the
  // caller-owned image.
  @_semantics("tarwin.context.any")
  public init?(image: UnsafeRawBufferPointer) {
    guard image.count == Self.imageBytes, let base = image.baseAddress else { return nil }
    var gpa: UInt64 = 0
    var offset = 0
    while offset < 8 {
      let byte = unsafe base.loadUnaligned(fromByteOffset: offset, as: UInt8.self)
      gpa |= UInt64(byte) << UInt64(offset * 8)
      offset += 1
    }
    let assignedByte = unsafe base.loadUnaligned(fromByteOffset: 8, as: UInt8.self)
    let sizeAndRegion = unsafe base.loadUnaligned(fromByteOffset: 9, as: UInt8.self)
    let immutableByte = unsafe base.loadUnaligned(fromByteOffset: 10, as: UInt8.self)
    let reserved = unsafe base.loadUnaligned(fromByteOffset: 11, as: UInt8.self)
    guard assignedByte <= 1, immutableByte <= 1, reserved == 0,
      sizeAndRegion & 0xfc == 0,
      let pageSize = X64RMPPageSize(inputByte: sizeAndRegion & 1)
    else { return nil }
    var asid: UInt32 = 0
    offset = 12
    while offset < 16 {
      let byte = unsafe base.loadUnaligned(fromByteOffset: offset, as: UInt8.self)
      asid |= UInt32(byte) << UInt32((offset - 12) * 8)
      offset += 1
    }
    self.init(
      guestPhysicalAddress: gpa,
      assigned: assignedByte != 0,
      pageSize: pageSize,
      hugePageRegionStatus: sizeAndRegion & 2 != 0,
      immutable: immutableByte != 0,
      asid: asid)
  }
}

/// Whether `physicalAddress` names the complete RMP target of `pageSize`
/// inside a machine physical-address width. The primitive validates geometry
/// before executing the instruction so malformed input never reaches the
/// reverse map table. `physicalAddressBits` is exact machine evidence and is
/// bounded to Tarwin's supported x64 widths.
@_semantics("tarwin.context.any")
public func x64RMPTargetValid(
  _ physicalAddress: UInt64,
  pageSize: X64RMPPageSize,
  physicalAddressBits: UInt8
) -> Bool {
  guard (32...52).contains(physicalAddressBits) else { return false }
  let size = pageSize.bytes
  let limit = UInt64(1) << UInt64(physicalAddressBits)
  return physicalAddress & (size - 1) == 0
    && physicalAddress < limit
    && size <= limit - physicalAddress
}

/// Whether `virtualAddress` names the complete naturally aligned target of a
/// guest-side SNP page-state instruction inside the current canonical form.
/// This is architectural canonical geometry, not Tarwin's user-null or
/// kernel-half layout policy: both canonical halves are valid because a
/// guest kernel may validate either user or supervisor virtual memory.
@_semantics("tarwin.context.any")
public func x64SNPCanonicalPageTargetValid(
  _ virtualAddress: UInt64,
  pageSize: X64RMPPageSize,
  la57: Bool
) -> Bool {
  let lowLimit = UInt64(1) << UInt64(la57 ? 56 : 47)
  let size = pageSize.bytes
  guard virtualAddress & (size - 1) == 0 else { return false }
  if virtualAddress < lowLimit {
    return size <= lowLimit - virtualAddress
  }
  let highBase = ~(lowLimit - 1)
  return virtualAddress >= highBase && virtualAddress <= UInt64.max - (size - 1)
}

/// Canonical RMPADJUST attribute input. Bits 7...0 carry the target VMPL
/// number, bits 11...8 carry read/write/user-execute/supervisor-execute
/// permission and bit 16 marks a VMSA page. Every other bit is reserved. The
/// primitive validates encodability, not whether the current VMPL may make
/// the requested adjustment: permission is machine evidence returned in EAX.
public struct X64RMPAdjustAttributes: Equatable, Sendable {
  public let targetVMPL: UInt8
  public let read: Bool
  public let write: Bool
  public let executeUser: Bool
  public let executeSupervisor: Bool
  public let vmsaPage: Bool

  @_semantics("tarwin.context.any")
  public init?(
    targetVMPL: UInt8,
    read: Bool,
    write: Bool,
    executeUser: Bool,
    executeSupervisor: Bool,
    vmsaPage: Bool
  ) {
    guard targetVMPL <= 3 else { return nil }
    self.targetVMPL = targetVMPL
    self.read = read
    self.write = write
    self.executeUser = executeUser
    self.executeSupervisor = executeSupervisor
    self.vmsaPage = vmsaPage
  }

  @_semantics("tarwin.context.any")
  public var machineValue: UInt64 {
    UInt64(targetVMPL)
      | (read ? UInt64(1) << 8 : 0)
      | (write ? UInt64(1) << 9 : 0)
      | (executeUser ? UInt64(1) << 10 : 0)
      | (executeSupervisor ? UInt64(1) << 11 : 0)
      | (vmsaPage ? UInt64(1) << 16 : 0)
  }

  /// Decode exactly the representable architectural attribute bits. Reserved
  /// bits are malformed input rather than ignored future machine meaning.
  @_semantics("tarwin.context.any")
  public init?(machineValue: UInt64) {
    guard machineValue & ~(UInt64(0xff) | 0xf00 | (UInt64(1) << 16)) == 0
    else { return nil }
    self.init(
      targetVMPL: UInt8(machineValue & 0xff),
      read: machineValue & (1 << 8) != 0,
      write: machineValue & (1 << 9) != 0,
      executeUser: machineValue & (1 << 10) != 0,
      executeSupervisor: machineValue & (1 << 11) != 0,
      vmsaPage: machineValue & (1 << 16) != 0)
  }
}

/// Exact PVALIDATE completion evidence. EAX is the machine status. The carry
/// flag is separate architectural evidence that validation state was left
/// unchanged; folding it into a synthetic EAX value would erase the
/// distinction between two machine results.
public struct X64PValidateResult: Equatable, Sendable {
  public let status: UInt32
  public let validationUnchanged: Bool

  @_semantics("tarwin.context.any")
  public init(status: UInt32, validationUnchanged: Bool) {
    self.status = status
    self.validationUnchanged = validationUnchanged
  }

  @_semantics("tarwin.context.any")
  init(packedMachineValue: UInt64) {
    status = UInt32(packedMachineValue & 0xffff_ffff)
    validationUnchanged = packedMachineValue & (UInt64(1) << 32) != 0
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_rmpupdate")
  @_semantics("tarwin.context.any")
  private func machineRMPUpdate(_ targetPhysical: UInt64, _ stateImage: UInt64) -> UInt64

  @_extern(c, "tarwin_x64_rmpread")
  @_semantics("tarwin.context.any")
  private func machineRMPRead(_ targetPhysical: UInt64, _ outputImage: UInt64) -> UInt64

  @_extern(c, "tarwin_x64_psmash")
  @_semantics("tarwin.context.any")
  private func machinePSmash(_ targetPhysical: UInt64) -> UInt64

  @_extern(c, "tarwin_x64_pvalidate")
  @_semantics("tarwin.context.any")
  private func machinePValidate(_ targetVirtual: UInt64, _ pageSize: UInt64, _ validate: UInt64) -> UInt64

  @_extern(c, "tarwin_x64_rmpadjust")
  @_semantics("tarwin.context.any")
  private func machineRMPAdjust(_ targetVirtual: UInt64, _ pageSize: UInt64, _ attributes: UInt64) -> UInt64

  /// Execute one validated RMPUPDATE. `stateImage` must be a complete
  /// canonical image produced or accepted by `X64RMPUpdateState`; it is read
  /// by hardware and must remain pinned for the instruction. Nil means input
  /// validation failed before any machine access. Otherwise the result is the
  /// exact EAX status, including an architecture-defined or future nonzero
  /// failure value. The operation intentionally does not retry
  /// `X64RMPMachineStatus.updateOverlap`: overlap is cross-CPU serialization
  /// evidence and retry policy belongs to composition.
  // Invariant: Nothing is dereferenced in Swift. The count/base validation in
  // the image initializer proved the complete image at its base; only that
  // address is passed to the leaf instruction wrapper. The caller owns and
  // pins the image for the instruction.
  @_semantics("tarwin.context.any")
  @unsafe public func x64RMPUpdate(
    targetPhysical: UInt64,
    stateImage: UnsafeRawBufferPointer,
    physicalAddressBits: UInt8,
    maximumASID: UInt32
  ) -> UInt32? {
    guard let state = X64RMPUpdateState(image: stateImage, maximumASID: maximumASID),
      x64RMPTargetValid(
        targetPhysical, pageSize: state.pageSize, physicalAddressBits: physicalAddressBits),
      let base = stateImage.baseAddress
    else { return nil }
    return UInt32(machineRMPUpdate(targetPhysical, UInt64(UInt(bitPattern: base))))
  }

  /// Execute one RMPREAD of a 4 KiB system-physical entry into caller-owned
  /// output storage. The output is decoded separately with
  /// `X64RMPReadEntry(image:)` after a zero machine status; on a nonzero
  /// status the architecture gives no completed-entry guarantee and this
  /// wrapper does not reinterpret the bytes. Nil means validation failed
  /// before any machine access.
  // Invariant: The guard proved exactly 16 output bytes at a non-nil base;
  // only that address is passed to the leaf instruction wrapper, which may
  // write exactly that architectural image. No pointer escapes the caller.
  @_semantics("tarwin.context.any")
  @unsafe public func x64RMPRead(
    targetPhysical: UInt64,
    into outputImage: UnsafeMutableRawBufferPointer,
    physicalAddressBits: UInt8
  ) -> UInt32? {
    guard x64RMPTargetValid(
      targetPhysical, pageSize: .page4KiB, physicalAddressBits: physicalAddressBits),
      outputImage.count == X64RMPReadEntry.imageBytes,
      let base = outputImage.baseAddress
    else { return nil }
    return UInt32(machineRMPRead(targetPhysical, UInt64(UInt(bitPattern: base))))
  }

  /// Execute PSMASH for one naturally aligned 2 MiB system-physical region.
  /// Nil means the target geometry was invalid before machine access. A zero
  /// result means the reverse map now has independent 4 KiB entries while
  /// preserving validation state; a nonzero result is exact machine failure
  /// evidence and is never retried inside this primitive.
  @_semantics("tarwin.context.any")
  @unsafe public func x64RMPSmash(
    targetPhysical: UInt64,
    physicalAddressBits: UInt8
  ) -> UInt32? {
    guard x64RMPTargetValid(
      targetPhysical, pageSize: .page2MiB, physicalAddressBits: physicalAddressBits)
    else { return nil }
    return UInt32(machinePSmash(targetPhysical))
  }

  /// Execute guest-side PVALIDATE for one canonical aligned virtual target.
  /// `validate` selects validation rather than invalidation. The target is
  /// virtual because this is the guest's own page-state operation; proving
  /// that the virtual translation names memory the guest may transition is
  /// composition's ownership obligation. Nil means canonical or alignment
  /// validation failed before machine access. Otherwise both machine outputs
  /// are preserved exactly: EAX status and the carry flag's
  /// unchanged-validation evidence.
  @_semantics("tarwin.context.any")
  @unsafe public func x64PValidate(
    targetVirtual: UInt64,
    pageSize: X64RMPPageSize,
    validate: Bool,
    la57: Bool
  ) -> X64PValidateResult? {
    guard x64SNPCanonicalPageTargetValid(targetVirtual, pageSize: pageSize, la57: la57)
    else { return nil }
    return X64PValidateResult(
      packedMachineValue: machinePValidate(
        targetVirtual, UInt64(pageSize.rawValue), validate ? 1 : 0))
  }

  /// Execute guest-side RMPADJUST for one canonical aligned virtual target.
  /// The primitive validates target geometry and canonical attribute encoding
  /// before machine access, then returns exact EAX evidence. It does not
  /// pre-decide whether the executing VMPL may change the target VMPL's
  /// permissions: that authority check belongs to hardware and is reported by
  /// the machine status. Composition owns serialization, validation-state
  /// ordering and the security policy deciding which lower-VMPL permissions a
  /// page may receive.
  @_semantics("tarwin.context.any")
  @unsafe public func x64RMPAdjust(
    targetVirtual: UInt64,
    pageSize: X64RMPPageSize,
    attributes: X64RMPAdjustAttributes,
    la57: Bool
  ) -> UInt32? {
    guard x64SNPCanonicalPageTargetValid(targetVirtual, pageSize: pageSize, la57: la57)
    else { return nil }
    return UInt32(
      machineRMPAdjust(
        targetVirtual, UInt64(pageSize.rawValue), attributes.machineValue))
  }
#endif

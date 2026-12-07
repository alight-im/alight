import TarwinBoot
import TarwinImage
import TarwinSecurity

// Tarwin Appendix A.1 memory-map types. They are repeated here as names
// because the handoff validator's rules are stated in terms of them; the
// wire values themselves remain Appendix A.1's.
public enum KernelHandoffMemoryKind: UInt32, Equatable, Sendable {
  case usable = 0
  case reserved = 1
  case firmwareRuntimeCode = 2
  case firmwareRuntimeData = 3
  case acpiReclaimable = 4
  case acpiNVS = 5
  case persistent = 6
  case bootSet = 7
  case bootInformation = 8
  case panicRecord = 9
  case unusable = 10
}

/// Why the kernel-side structural proof of a boot information block fails.
/// These are structural rejections only: authentication, measurement, CPU
/// admission and the producing train's release-window check happen before
/// this validator is meaningful.
public enum KernelHandoffRejection: UInt8, Equatable, Sendable, Error {
  /// The block's fixed fields are not a valid revision-1 Appendix A.1 block,
  /// or its physical block address cannot hold the whole block.
  case invalidBootInformation = 0
  /// The virtual base is not one of the exact 2^18 positions of §7.6, or the
  /// image extent is not one every position can hold.
  case inadmissibleKernelVirtualBase = 1
  /// The physical base or extent is misaligned, empty, wrapping or too large.
  case inadmissibleKernelPhysicalBase = 2
  /// The 64-byte platform entropy seed is all zero. A conforming platform
  /// source cannot be distinguished from a never-filled seed in that state.
  case emptyEntropySeed = 3
  /// The framebuffer description is internally inconsistent: a zero base
  /// with nonzero dimensions, a nonzero base with no dimensions, a stride
  /// below the width, an unknown format, or a wrapping aperture.
  case malformedFramebuffer = 4
  /// The framebuffer aperture overlaps memory the map hands to the kernel
  /// allocator as usable. Aperture bytes in MMIO holes or non-usable map
  /// entries are not allocator memory and do not need a covering entry.
  case framebufferInUsableMemory = 5
  /// The event log extent is not covered by reserved or firmware-owned
  /// memory of the kinds the boot chain uses for it.
  case uncoveredEventLog = 6
  /// A nonzero previous-panic-record address is not the base of a memory-map
  /// extent of the panic-record kind.
  case uncoveredPanicRecord = 7
  /// The command-options word has a bit this train does not assign.
  case unassignedCommandOption = 8
  /// A debug-only command option appears without the debug-image security
  /// bit.
  case debugCommandOptionOnNonDebugImage = 9
  /// The memory-map sequence is absent, malformed, unsorted, overlapping,
  /// wrapping or of an unknown type.
  case malformedMemoryMap = 10
  /// The memory map does not describe the whole boot-set extent as boot-set
  /// memory.
  case uncoveredBootSet = 11
  /// The memory map does not describe the whole boot-information block as
  /// boot-information memory.
  case uncoveredBootInformationBlock = 12
  /// The memory map does not describe the whole memory-map byte extent as
  /// boot-information memory.
  case uncoveredMemoryMap = 13
  /// Reserved memory does not cover the whole exact measured kernel extent at
  /// the handed-off physical base. Coverage may be split at memory-map
  /// boundaries or merged with adjacent memory that was already reserved.
  case kernelMemoryNotReserved = 14
  /// Two physical extents the block names overlap. The block, map, boot set,
  /// kernel reservation, event log and framebuffer are independently owned.
  case overlappingHandoffExtents = 15
  /// RSDP, device tree or UEFI system table is nonzero inside memory the map
  /// hands to the kernel allocator as usable.
  case firmwareTableInUsableMemory = 16
  /// A UEFI handoff carries only half of its RSDP/system-table pair, or a
  /// firmware-table address violates the alignment or representable-extent
  /// rule of the table format it names.
  case malformedFirmwareTable = 17
  /// A nonzero firmware-table address is not backed for its structural
  /// prefix by readable memory that the map does not hand to another owner.
  case uncoveredFirmwareTable = 18
}

/// The result of the complete structural admission of one handoff.
public struct KernelHandoffAdmission: Equatable, Sendable {
  /// The decoded boot-chain facts and their kernel-visible behavioral
  /// consequences. Admission constructs this once so no later boot stage
  /// reinterprets the slot, security byte and option word independently.
  public let policy: KernelBootPolicy
  /// Index of the kernel virtual base in the §7.6 position set.
  public let kernelVirtualPosition: UInt64
  /// Byte length of the framebuffer aperture, or zero when there is none.
  public let framebufferBytes: UInt64

  /// The admitted command options, retained as a direct property for boot
  /// stages that need the raw decoded configuration rather than behavior.
  public var options: KernelBootOptions { policy.options }
  /// The boot image the chain selected.
  public var slot: KernelBootedSlot { policy.slot }
  /// The canonical security state established by the boot chain.
  public var security: BootSecurityState { policy.security }

  public init(
    policy: KernelBootPolicy, kernelVirtualPosition: UInt64, framebufferBytes: UInt64
  ) {
    self.policy = policy
    self.kernelVirtualPosition = kernelVirtualPosition
    self.framebufferBytes = framebufferBytes
  }
}

func handoffExtentValid(_ base: UInt64, _ length: UInt64) -> Bool {
  // Appendix A.1 entries use TarwinBoot's conservative representable-end
  // rule: the half-open end itself must fit in a UInt64.
  length != 0 && length <= UInt64.max - base
}

private func handoffOverlaps(
  _ aBase: UInt64, _ aLength: UInt64, _ bBase: UInt64, _ bLength: UInt64
) -> Bool {
  // Subtract in the direction of the later base: the test is correct even
  // for a caller-supplied kernel extent whose conceptual end is 2^64, and it
  // never relies on overflow-prone end arithmetic.
  if aBase == bBase { return true }
  return aBase < bBase ? bBase - aBase < aLength : aBase - bBase < bLength
}

private func handoffOverlapBytes(
  _ aBase: UInt64, _ aLength: UInt64, _ bBase: UInt64, _ bLength: UInt64
) -> UInt64 {
  // Both extents are validated before this helper is used, so their ends do
  // not wrap.
  guard handoffOverlaps(aBase, aLength, bBase, bLength) else { return 0 }
  let start = max(aBase, bBase)
  let end = min(aBase + aLength, bBase + bLength)
  return end - start
}

private func handoffPairDisjoint(
  _ aBase: UInt64, _ aLength: UInt64, _ bBase: UInt64, _ bLength: UInt64
) -> Bool {
  // A zero byte count is how this fixed-arity proof represents an absent
  // optional extent; validated extents themselves are never empty.
  aLength == 0 || bLength == 0 || !handoffOverlaps(aBase, aLength, bBase, bLength)
}

private func handoffAccumulatedBytes(current: UInt64, overlap: UInt64, needed: UInt64) -> UInt64 {
  // Coverage is a proof of a fixed extent, so saturated addition cannot
  // overflow even for a malformed indexed map view with implausibly many
  // entries; disjoint valid entries never count one byte twice.
  guard current < needed else { return needed }
  return current + min(overlap, needed - current)
}

// The structural prefix of a firmware table must be readable memory whose
// map ownership is not already assigned to the kernel image, the boot set,
// the handoff itself or the panic record. Runtime code is execution memory,
// not table storage; unusable memory is no backing at all. ACPI-reclaimable
// memory counts here because the kernel reads the tables before reclaiming
// it, exactly as the type's name provides.
private func handoffFirmwareBackingKind(_ kind: UInt32, attributes: UInt32) -> Bool {
  // EFI_MEMORY_RP (0x2000) makes the bytes unreadable however the map
  // classifies the region; the kernel cannot consume a table whose
  // structural prefix is backed by it. This is the same ownership fact
  // TarwinBoot's deep handoff admission proves.
  attributes & 0x2000 == 0
    && (kind == KernelHandoffMemoryKind.reserved.rawValue
      || kind == KernelHandoffMemoryKind.firmwareRuntimeData.rawValue
      || kind == KernelHandoffMemoryKind.acpiReclaimable.rawValue
      || kind == KernelHandoffMemoryKind.acpiNVS.rawValue
      || kind == KernelHandoffMemoryKind.persistent.rawValue)
}

// ACPI 6.4's extended RSDP is 36 bytes on a 16-byte boundary. A flattened
// device tree begins with its 40-byte header on an 8-byte boundary. The
// fixed 64-bit UEFI system table is 120 bytes and naturally 8-byte aligned.
// A device tree's total length and every ACPI/UEFI table reached through
// these roots remain the separate format validators' proofs; ownership of
// these prefixes is what the handoff itself can prove without dereferencing
// an untrusted physical address.
/// Bytes of the ACPI root system-description pointer whose ownership and
/// readability the handoff validator proves. The table's variable-length
/// contents remain firmware data after this fixed structural prefix.
public let kernelHandoffRSDPBytes: UInt64 = 36
/// Bytes of the fixed device-tree header whose ownership and readability the
/// handoff validator proves before the kernel parses the complete structure.
public let kernelHandoffDeviceTreeHeaderBytes: UInt64 = 40
/// Bytes of the fixed UEFI system-table prefix whose ownership and
/// readability the handoff validator proves before any runtime-table use.
public let kernelHandoffUEFISystemTableBytes: UInt64 = 120

func handoffFramebufferBytes(_ info: BootInfo) -> UInt64? {
  if info.framebuffer == 0 {
    return info.width == 0 && info.height == 0 && info.stride == 0 && info.format == 0 ? 0 : nil
  }
  guard info.width != 0, info.height != 0, info.stride >= info.width, info.format <= 1,
    info.framebuffer & 3 == 0
  else { return nil }
  let pixelsPerRow = UInt64(info.stride)
  let rows = UInt64(info.height)
  guard pixelsPerRow <= UInt64.max / rows else { return nil }
  let pixels = pixelsPerRow * rows
  guard pixels <= UInt64.max / 4 else { return nil }
  let bytes = pixels * 4
  return handoffExtentValid(info.framebuffer, bytes) ? bytes : nil
}

private func handoffDisjoint(
  info: BootInfo, imageBytes: UInt64, mapBytes: UInt64, framebufferBytes: UInt64,
  rsdpBytes: UInt64, deviceTreeBytes: UInt64, uefiBytes: UInt64, blockAddress: UInt64
) -> Bool {
  let blockLength: UInt64 = 4096
  func disjoint(_ aBase: UInt64, _ aLength: UInt64, _ bBase: UInt64, _ bLength: UInt64) -> Bool {
    handoffPairDisjoint(aBase, aLength, bBase, bLength)
  }
  // Every independently owned extent named by the block is pairwise
  // disjoint. The table extents are the structural prefixes whose backing
  // this validator proves; their complete format extents are validated by
  // the firmware parsers that later own them.
  return disjoint(blockAddress, blockLength, info.mapAddress, mapBytes)
    && disjoint(blockAddress, blockLength, info.bootSet, info.bootSetSize)
    && disjoint(blockAddress, blockLength, info.kernelPhysical, imageBytes)
    && disjoint(blockAddress, blockLength, info.framebuffer, framebufferBytes)
    && disjoint(blockAddress, blockLength, info.logAddress, info.logSize)
    && disjoint(blockAddress, blockLength, info.rsdp, rsdpBytes)
    && disjoint(blockAddress, blockLength, info.deviceTree, deviceTreeBytes)
    && disjoint(blockAddress, blockLength, info.uefiTable, uefiBytes)
    && disjoint(info.mapAddress, mapBytes, info.bootSet, info.bootSetSize)
    && disjoint(info.mapAddress, mapBytes, info.kernelPhysical, imageBytes)
    && disjoint(info.mapAddress, mapBytes, info.framebuffer, framebufferBytes)
    && disjoint(info.mapAddress, mapBytes, info.logAddress, info.logSize)
    && disjoint(info.mapAddress, mapBytes, info.rsdp, rsdpBytes)
    && disjoint(info.mapAddress, mapBytes, info.deviceTree, deviceTreeBytes)
    && disjoint(info.mapAddress, mapBytes, info.uefiTable, uefiBytes)
    && disjoint(info.bootSet, info.bootSetSize, info.kernelPhysical, imageBytes)
    && disjoint(info.bootSet, info.bootSetSize, info.framebuffer, framebufferBytes)
    && disjoint(info.bootSet, info.bootSetSize, info.logAddress, info.logSize)
    && disjoint(info.bootSet, info.bootSetSize, info.rsdp, rsdpBytes)
    && disjoint(info.bootSet, info.bootSetSize, info.deviceTree, deviceTreeBytes)
    && disjoint(info.bootSet, info.bootSetSize, info.uefiTable, uefiBytes)
    && disjoint(info.kernelPhysical, imageBytes, info.framebuffer, framebufferBytes)
    && disjoint(info.kernelPhysical, imageBytes, info.logAddress, info.logSize)
    && disjoint(info.kernelPhysical, imageBytes, info.rsdp, rsdpBytes)
    && disjoint(info.kernelPhysical, imageBytes, info.deviceTree, deviceTreeBytes)
    && disjoint(info.kernelPhysical, imageBytes, info.uefiTable, uefiBytes)
    && disjoint(info.framebuffer, framebufferBytes, info.logAddress, info.logSize)
    && disjoint(info.framebuffer, framebufferBytes, info.rsdp, rsdpBytes)
    && disjoint(info.framebuffer, framebufferBytes, info.deviceTree, deviceTreeBytes)
    && disjoint(info.framebuffer, framebufferBytes, info.uefiTable, uefiBytes)
    && disjoint(info.logAddress, info.logSize, info.rsdp, rsdpBytes)
    && disjoint(info.logAddress, info.logSize, info.deviceTree, deviceTreeBytes)
    && disjoint(info.logAddress, info.logSize, info.uefiTable, uefiBytes)
    && disjoint(info.rsdp, rsdpBytes, info.deviceTree, deviceTreeBytes)
    && disjoint(info.rsdp, rsdpBytes, info.uefiTable, uefiBytes)
    && disjoint(info.deviceTree, deviceTreeBytes, info.uefiTable, uefiBytes)
}

/// Validate the depth of one already decoded boot information block against
/// the memory-map entries it names.
///
/// `regionAt` is an indexed, allocation-free view of exactly `regionCount`
/// Appendix A.1 entries, each 32 bytes on the wire. The validator itself
/// re-proves ordering, disjointness, entry validity and ownership; callers
/// must still use TarwinBoot's byte decoder for magic, revision, reserved
/// bytes and the producing-train window before trusting `info`.
///
/// Entry attributes are part of ownership evidence. In particular, a
/// firmware-table structural prefix is backed only by memory the map both
/// assigns to an admissible firmware-table owner and leaves readable; EFI
/// read-protected memory never counts toward that backing.
///
/// `geometry` is the exact measured kernel-image geometry: its page-rounded
/// zero-based extent and strictest load alignment. Appendix A.1 revision 1
/// carries neither, so the boot chain's measured geometry is the only correct
/// source; a guessed length or page-only alignment is not a substitute.
/// `blockAddress` is the physical address at which the 4,096-byte block itself
/// was read.
///
/// The function allocates nothing and reads no memory.
public func validateKernelHandoffStructure(
  info: BootInfo,
  geometry: KernelImagePlacementGeometry,
  blockAddress: UInt64,
  regionCount: UInt64,
  regionAt: (UInt64) -> PhysicalRegion?
) -> Result<KernelHandoffAdmission, KernelHandoffRejection> {
  guard validBootInfo(info), bootBlockFits(blockAddress, capacity: 4096),
    regionCount == info.mapCount
  else { return .failure(.invalidBootInformation) }
  guard kernelVirtualBaseIsAdmissible(
    geometry.architecture, base: info.kernelVirtual, bytes: geometry.bytes),
    let position = kernelImagePositionIndex(geometry.architecture, base: info.kernelVirtual)
  else { return .failure(.inadmissibleKernelVirtualBase) }
  guard kernelPhysicalBaseIsAdmissible(
    geometry.architecture, base: info.kernelPhysical, bytes: geometry.bytes),
    info.kernelPhysical % geometry.alignment == 0
  else { return .failure(.inadmissibleKernelPhysicalBase) }

  let seedZero = (info.entropy0 | info.entropy1 | info.entropy2 | info.entropy3
    | info.entropy4 | info.entropy5 | info.entropy6 | info.entropy7) == 0
  guard !seedZero else { return .failure(.emptyEntropySeed) }

  guard let framebufferBytes = handoffFramebufferBytes(info)
  else { return .failure(.malformedFramebuffer) }

  // BO-037: a UEFI handoff is the RSDP and system-table pair, never one
  // without the other. The nonzero table addresses then carry their
  // format's alignment and enough representable bytes for the structural
  // prefix whose backing the memory-map pass proves below.
  guard (info.rsdp == 0) == (info.uefiTable == 0),
    info.rsdp == 0
      || (info.rsdp & 15 == 0 && handoffExtentValid(info.rsdp, kernelHandoffRSDPBytes)),
    info.deviceTree == 0
      || (info.deviceTree & 7 == 0
        && handoffExtentValid(info.deviceTree, kernelHandoffDeviceTreeHeaderBytes)),
    info.uefiTable == 0
      || (info.uefiTable & 7 == 0
        && handoffExtentValid(info.uefiTable, kernelHandoffUEFISystemTableBytes))
  else { return .failure(.malformedFirmwareTable) }

  let rsdpBytes = info.rsdp == 0 ? 0 : kernelHandoffRSDPBytes
  let deviceTreeBytes = info.deviceTree == 0 ? 0 : kernelHandoffDeviceTreeHeaderBytes
  let uefiBytes = info.uefiTable == 0 ? 0 : kernelHandoffUEFISystemTableBytes

  guard let security = BootSecurityState(byte: info.security),
    let slot = KernelBootedSlot(wireValue: info.slot)
  else { return .failure(.invalidBootInformation) }
  let decoded = decodeKernelBootOptions(info.options, debugImage: security.debugImage)
  let options: KernelBootOptions
  switch decoded {
  case .success(let value): options = value
  case .failure(.unassignedBit): return .failure(.unassignedCommandOption)
  case .failure(.debugBitOnNonDebugImage):
    return .failure(.debugCommandOptionOnNonDebugImage)
  }

  let mapBytes = info.mapCount * 32
  guard handoffDisjoint(
    info: info, imageBytes: geometry.bytes, mapBytes: mapBytes,
    framebufferBytes: framebufferBytes, rsdpBytes: rsdpBytes,
    deviceTreeBytes: deviceTreeBytes, uefiBytes: uefiBytes, blockAddress: blockAddress)
  else { return .failure(.overlappingHandoffExtents) }

  var sortedEnd: UInt64 = 0
  var firstRegion = true
  var bootSetCoveredBytes: UInt64 = 0
  var blockCoveredBytes: UInt64 = 0
  var mapCoveredBytes: UInt64 = 0
  var kernelReservedBytes: UInt64 = 0
  var logCoveredBytes: UInt64 = 0
  var panicCovered = info.panicRecord == 0
  var panicRecordLength: UInt64 = 0
  var rsdpBacked: UInt64 = 0
  var deviceTreeBacked: UInt64 = 0
  var uefiBacked: UInt64 = 0
  var rsdpInUsable = false
  var deviceTreeInUsable = false
  var uefiInUsable = false

  var framebufferInUsable = false

  var index: UInt64 = 0
  while index < regionCount {
    guard let region = regionAt(index), region.kind <= KernelHandoffMemoryKind.unusable.rawValue,
      handoffExtentValid(region.base, region.length)
    else { return .failure(.malformedMemoryMap) }
    if firstRegion {
      firstRegion = false
    } else if region.base < sortedEnd {
      return .failure(.malformedMemoryMap)
    }
    sortedEnd = region.base + region.length

    if region.kind == KernelHandoffMemoryKind.bootSet.rawValue {
      bootSetCoveredBytes = handoffAccumulatedBytes(
        current: bootSetCoveredBytes,
        overlap: handoffOverlapBytes(info.bootSet, info.bootSetSize, region.base, region.length),
        needed: info.bootSetSize)
    }
    if region.kind == KernelHandoffMemoryKind.bootInformation.rawValue {
      blockCoveredBytes = handoffAccumulatedBytes(
        current: blockCoveredBytes,
        overlap: handoffOverlapBytes(blockAddress, 4096, region.base, region.length),
        needed: 4096)
      mapCoveredBytes = handoffAccumulatedBytes(
        current: mapCoveredBytes,
        overlap: handoffOverlapBytes(info.mapAddress, mapBytes, region.base, region.length),
        needed: mapBytes)
    }
    if region.kind == KernelHandoffMemoryKind.reserved.rawValue
      && kernelReservedBytes < geometry.bytes
    {
      let overlap: UInt64
      if region.base < info.kernelPhysical {
        let end = region.base + region.length
        overlap = end <= info.kernelPhysical ? 0 : min(end - info.kernelPhysical, geometry.bytes)
      } else {
        let offset = region.base - info.kernelPhysical
        overlap = offset >= geometry.bytes ? 0 : min(region.length, geometry.bytes - offset)
      }
      // The image is at most 1 GiB, so saturating at its byte count cannot
      // wrap; disjoint map entries cannot count one kernel byte twice.
      kernelReservedBytes = min(geometry.bytes, kernelReservedBytes + overlap)
    }
    if info.logSize != 0
      && (region.kind == KernelHandoffMemoryKind.reserved.rawValue
        || region.kind == KernelHandoffMemoryKind.acpiReclaimable.rawValue
        || region.kind == KernelHandoffMemoryKind.acpiNVS.rawValue)
    {
      logCoveredBytes = handoffAccumulatedBytes(
        current: logCoveredBytes,
        overlap: handoffOverlapBytes(info.logAddress, info.logSize, region.base, region.length),
        needed: info.logSize)
    }
    if info.panicRecord != 0 && region.kind == KernelHandoffMemoryKind.panicRecord.rawValue {
      // BO-081: a nonzero offset-208 value is the panic-record region's own
      // base address, not merely some byte inside that region. Its length is
      // the map extent's, so the scan can also prove the framebuffer does
      // not overwrite the record the kernel is being handed.
      if region.base == info.panicRecord {
        panicCovered = true
        panicRecordLength = region.length
      }
    }
    if rsdpBytes != 0 {
      let overlap = handoffOverlapBytes(info.rsdp, rsdpBytes, region.base, region.length)
      if overlap != 0 {
        if region.kind == KernelHandoffMemoryKind.usable.rawValue { rsdpInUsable = true }
        if handoffFirmwareBackingKind(region.kind, attributes: region.attributes) { rsdpBacked += overlap }
      }
    }
    if deviceTreeBytes != 0 {
      let overlap = handoffOverlapBytes(
        info.deviceTree, deviceTreeBytes, region.base, region.length)
      if overlap != 0 {
        if region.kind == KernelHandoffMemoryKind.usable.rawValue { deviceTreeInUsable = true }
        if handoffFirmwareBackingKind(region.kind, attributes: region.attributes) { deviceTreeBacked += overlap }
      }
    }
    if uefiBytes != 0 {
      let overlap = handoffOverlapBytes(info.uefiTable, uefiBytes, region.base, region.length)
      if overlap != 0 {
        if region.kind == KernelHandoffMemoryKind.usable.rawValue { uefiInUsable = true }
        if handoffFirmwareBackingKind(region.kind, attributes: region.attributes) { uefiBacked += overlap }
      }
    }

    if framebufferBytes != 0 && region.kind == KernelHandoffMemoryKind.usable.rawValue
      && handoffOverlaps(info.framebuffer, framebufferBytes, region.base, region.length)
    {
      framebufferInUsable = true
    }
    index += 1
  }

  guard !firstRegion else { return .failure(.malformedMemoryMap) }
  guard bootSetCoveredBytes == info.bootSetSize else { return .failure(.uncoveredBootSet) }
  guard blockCoveredBytes == 4096 else { return .failure(.uncoveredBootInformationBlock) }
  guard mapCoveredBytes == mapBytes else { return .failure(.uncoveredMemoryMap) }
  guard kernelReservedBytes == geometry.bytes else { return .failure(.kernelMemoryNotReserved) }
  guard logCoveredBytes == info.logSize else { return .failure(.uncoveredEventLog) }
  guard panicCovered else { return .failure(.uncoveredPanicRecord) }
  // The panic record's length is known only after its owning memory-map
  // extent has been found, so its pairwise proof is completed here rather
  // than in `handoffDisjoint`. The whole extent is independently owned: it
  // may not share bytes with the block, map, boot set, measured kernel
  // reservation, framebuffer, event log or any firmware-table structural
  // prefix, exactly as BO-101 requires of every object the block names.
  guard info.panicRecord == 0
    || (handoffPairDisjoint(info.panicRecord, panicRecordLength, blockAddress, 4096)
      && handoffPairDisjoint(info.panicRecord, panicRecordLength, info.mapAddress, mapBytes)
      && handoffPairDisjoint(info.panicRecord, panicRecordLength, info.bootSet, info.bootSetSize)
      && handoffPairDisjoint(info.panicRecord, panicRecordLength, info.kernelPhysical, geometry.bytes)
      && handoffPairDisjoint(info.panicRecord, panicRecordLength, info.framebuffer, framebufferBytes)
      && handoffPairDisjoint(info.panicRecord, panicRecordLength, info.logAddress, info.logSize)
      && handoffPairDisjoint(info.panicRecord, panicRecordLength, info.rsdp, rsdpBytes)
      && handoffPairDisjoint(info.panicRecord, panicRecordLength, info.deviceTree, deviceTreeBytes)
      && handoffPairDisjoint(info.panicRecord, panicRecordLength, info.uefiTable, uefiBytes))
  else { return .failure(.overlappingHandoffExtents) }
  guard !rsdpInUsable && !deviceTreeInUsable && !uefiInUsable else {
    return .failure(.firmwareTableInUsableMemory)
  }
  guard rsdpBacked == rsdpBytes && deviceTreeBacked == deviceTreeBytes
    && uefiBacked == uefiBytes
  else { return .failure(.uncoveredFirmwareTable) }
  guard !framebufferInUsable else { return .failure(.framebufferInUsableMemory) }

  guard let policy = KernelBootPolicy(slot: slot, security: security, options: options)
  else { return .failure(.debugCommandOptionOnNonDebugImage) }
  return .success(
    KernelHandoffAdmission(
      policy: policy, kernelVirtualPosition: position, framebufferBytes: framebufferBytes))
}

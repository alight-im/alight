import TarwinBoot
import TarwinImage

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
  /// flattened device-tree address violates the format's 8-byte alignment.
  case malformedFirmwareTable = 17
}

/// The result of the complete structural admission of one handoff.
public struct KernelHandoffAdmission: Equatable, Sendable {
  public let options: KernelBootOptions
  /// Index of the kernel virtual base in the §7.6 position set.
  public let kernelVirtualPosition: UInt64
  /// Byte length of the framebuffer aperture, or zero when there is none.
  public let framebufferBytes: UInt64

  public init(
    options: KernelBootOptions, kernelVirtualPosition: UInt64, framebufferBytes: UInt64
  ) {
    self.options = options
    self.kernelVirtualPosition = kernelVirtualPosition
    self.framebufferBytes = framebufferBytes
  }
}

private func handoffExtentValid(_ base: UInt64, _ length: UInt64) -> Bool {
  // Appendix A.1 entries use TarwinBoot's conservative representable-end
  // rule: the half-open end itself must fit in a UInt64.
  length != 0 && length <= UInt64.max - base
}

private func handoffCovers(
  regionBase: UInt64, regionLength: UInt64, base: UInt64, length: UInt64
) -> Bool {
  guard base >= regionBase else { return false }
  let offset = base - regionBase
  return offset <= regionLength && length <= regionLength - offset
}

private func handoffContains(
  regionBase: UInt64, regionLength: UInt64, address: UInt64
) -> Bool {
  address >= regionBase && address - regionBase < regionLength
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

private func handoffFramebufferBytes(_ info: BootInfo) -> UInt64? {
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
  blockAddress: UInt64
) -> Bool {
  let blockLength: UInt64 = 4096
  func mandatoryDisjoint() -> Bool {
    !handoffOverlaps(blockAddress, blockLength, info.mapAddress, mapBytes)
      && !handoffOverlaps(blockAddress, blockLength, info.bootSet, info.bootSetSize)
      && !handoffOverlaps(blockAddress, blockLength, info.kernelPhysical, imageBytes)
      && !handoffOverlaps(info.mapAddress, mapBytes, info.bootSet, info.bootSetSize)
      && !handoffOverlaps(info.mapAddress, mapBytes, info.kernelPhysical, imageBytes)
      && !handoffOverlaps(info.bootSet, info.bootSetSize, info.kernelPhysical, imageBytes)
  }
  guard mandatoryDisjoint() else { return false }
  if framebufferBytes != 0 {
    guard !handoffOverlaps(info.framebuffer, framebufferBytes, blockAddress, blockLength),
      !handoffOverlaps(info.framebuffer, framebufferBytes, info.mapAddress, mapBytes),
      !handoffOverlaps(info.framebuffer, framebufferBytes, info.bootSet, info.bootSetSize),
      !handoffOverlaps(info.framebuffer, framebufferBytes, info.kernelPhysical, imageBytes)
    else { return false }
  }
  if info.logSize != 0 {
    guard !handoffOverlaps(info.logAddress, info.logSize, blockAddress, blockLength),
      !handoffOverlaps(info.logAddress, info.logSize, info.mapAddress, mapBytes),
      !handoffOverlaps(info.logAddress, info.logSize, info.bootSet, info.bootSetSize),
      !handoffOverlaps(info.logAddress, info.logSize, info.kernelPhysical, imageBytes)
    else { return false }
    if framebufferBytes != 0
      && handoffOverlaps(info.logAddress, info.logSize, info.framebuffer, framebufferBytes)
    {
      return false
    }
  }
  return true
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
  // without the other. BO-015: a flattened device tree's physical address
  // carries the format's required 8-byte alignment.
  guard (info.rsdp == 0) == (info.uefiTable == 0),
    info.deviceTree == 0 || info.deviceTree & 7 == 0
  else { return .failure(.malformedFirmwareTable) }

  let debugImage = info.security & 2 != 0
  let decoded = decodeKernelBootOptions(info.options, debugImage: debugImage)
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
    framebufferBytes: framebufferBytes, blockAddress: blockAddress)
  else { return .failure(.overlappingHandoffExtents) }

  var sortedEnd: UInt64 = 0
  var firstRegion = true
  var bootSetCovered = false
  var blockCovered = false
  var mapCovered = false
  var kernelReservedBytes: UInt64 = 0
  var logCovered = info.logSize == 0
  var panicCovered = info.panicRecord == 0
  var rsdpClear = info.rsdp == 0
  var deviceTreeClear = info.deviceTree == 0
  var uefiClear = info.uefiTable == 0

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
      bootSetCovered = bootSetCovered
        || handoffCovers(
          regionBase: region.base, regionLength: region.length,
          base: info.bootSet, length: info.bootSetSize)
    }
    if region.kind == KernelHandoffMemoryKind.bootInformation.rawValue {
      blockCovered = blockCovered
        || handoffCovers(
          regionBase: region.base, regionLength: region.length,
          base: blockAddress, length: 4096)
      mapCovered = mapCovered
        || handoffCovers(
          regionBase: region.base, regionLength: region.length,
          base: info.mapAddress, length: mapBytes)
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
      logCovered = logCovered
        || handoffCovers(
          regionBase: region.base, regionLength: region.length,
          base: info.logAddress, length: info.logSize)
    }
    if info.panicRecord != 0 && region.kind == KernelHandoffMemoryKind.panicRecord.rawValue {
      // BO-081: a nonzero offset-208 value is the panic-record region's own
      // base address, not merely some byte inside that region.
      panicCovered = panicCovered || region.base == info.panicRecord
    }
    if region.kind != KernelHandoffMemoryKind.usable.rawValue {
      if info.rsdp != 0 {
        rsdpClear = rsdpClear
          || handoffContains(regionBase: region.base, regionLength: region.length, address: info.rsdp)
      }
      if info.deviceTree != 0 {
        deviceTreeClear = deviceTreeClear
          || handoffContains(
            regionBase: region.base, regionLength: region.length, address: info.deviceTree)
      }
      if info.uefiTable != 0 {
        uefiClear = uefiClear
          || handoffContains(regionBase: region.base, regionLength: region.length, address: info.uefiTable)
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
  guard bootSetCovered else { return .failure(.uncoveredBootSet) }
  guard blockCovered else { return .failure(.uncoveredBootInformationBlock) }
  guard mapCovered else { return .failure(.uncoveredMemoryMap) }
  guard kernelReservedBytes == geometry.bytes else { return .failure(.kernelMemoryNotReserved) }
  guard logCovered else { return .failure(.uncoveredEventLog) }
  guard panicCovered else { return .failure(.uncoveredPanicRecord) }
  guard rsdpClear && deviceTreeClear && uefiClear else {
    return .failure(.firmwareTableInUsableMemory)
  }
  guard !framebufferInUsable else { return .failure(.framebufferInUsableMemory) }

  return .success(
    KernelHandoffAdmission(
      options: options, kernelVirtualPosition: position, framebufferBytes: framebufferBytes))
}

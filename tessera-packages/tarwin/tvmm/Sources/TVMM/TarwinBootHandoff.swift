import TarwinBoot

// Tarwin direct boot uses the byte protocol of Tarwin.md Appendix A.1. The
// virtual machine monitor owns placement of the guest-resident handoff and
// boot-set extents, but it never reinterprets either object as host memory:
// both are serialized byte by byte into pinned guest memory. This type is the
// safe hosted counterpart of tarboot's firmware-environment writer.

public enum TarwinBootArchitecture: Sendable {
  case aarch64, x64, rv64
}

/// The register arguments Tarwin.md §6.6 requires when control reaches the
/// guest kernel entry. Other entry-state facts (exception level, MMU state,
/// interrupt masking and secondary-CPU hold) are established by the vCPU and
/// machine backends; this value makes the architecture-specific argument
/// registers exact rather than implying those facts.
public enum TarwinBootEntryState: Equatable, Sendable {
  case aarch64(x0: UInt64)
  case x64(rdi: UInt64)
  case rv64(a0: UInt64, a1: UInt64)
}

public func tarwinBootEntryState(
  architecture: TarwinBootArchitecture, handoffAddress: UInt64, hart: UInt64 = 0
) -> TarwinBootEntryState {
  switch architecture {
  case .aarch64: return .aarch64(x0: handoffAddress)
  case .x64: return .x64(rdi: handoffAddress)
  case .rv64: return .rv64(a0: hart, a1: handoffAddress)
  }
}

private func bootExtentValid(_ base: UInt64, _ length: UInt64) -> Bool {
  length != 0 && length <= UInt64(0xffff_ffff_ffff_ffff) - base
}

private func bootExtentEnd(_ base: UInt64, _ length: UInt64) -> UInt64 {
  base + length
}

private func bootCovers(_ region: PhysicalRegion, _ base: UInt64, _ length: UInt64) -> Bool {
  guard bootExtentValid(base, length), base >= region.base else { return false }
  let offset = base - region.base
  return offset <= region.length && length <= region.length - offset
}

private func bootAligned(_ value: UInt64, _ alignment: UInt64) -> Bool {
  alignment != 0 && (alignment & (alignment - 1)) == 0 && value & (alignment - 1) == 0
}

private func bootMemoryMapValid(_ regions: [PhysicalRegion]) -> Bool {
  var end: UInt64 = 0
  for region in regions {
    guard bootExtentValid(region.base, region.length), region.kind <= 10, region.base >= end
    else { return false }
    end = bootExtentEnd(region.base, region.length)
  }
  return true
}

/// One complete, validated TBIB plus its physical memory map. Validation is
/// intentionally the producer-side mirror of TarwinBoot.readHandoff: entries
/// are ordered and disjoint, the boot-information type covers both the block
/// and the map backing, the boot-set type covers the archive extent, the
/// kernel's physical entry page is inside reserved memory, and a nonempty TCG
/// log is inside reserved or firmware-reclaimable memory. No partial writer
/// exists: a failure produces no guest-visible object.
public struct TarwinBootHandoff {
  public let address: UInt64
  public let info: BootInfo
  public let regions: [PhysicalRegion]

  public init?(address: UInt64, info: BootInfo, regions: [PhysicalRegion]) {
    guard bootBlockFits(address, capacity: 4096), validBootInfo(info),
      info.mapCount == UInt64(regions.count), bootMemoryMapValid(regions)
    else { return nil }

    let mapBytes = UInt64(regions.count) * 32
    var blockCovered = false
    var mapCovered = false
    var archiveCovered = false
    var kernelCovered = false
    var logCovered = info.logAddress == 0 && info.logSize == 0
    for region in regions {
      switch region.kind {
      case 1:
        kernelCovered = kernelCovered || bootCovers(region, info.kernelPhysical, 4096)
        if info.logSize != 0 && bootCovers(region, info.logAddress, info.logSize) {
          logCovered = true
        }
      case 4, 5:
        if info.logSize != 0 && bootCovers(region, info.logAddress, info.logSize) {
          logCovered = true
        }
      case 7:
        archiveCovered = archiveCovered || bootCovers(region, info.bootSet, info.bootSetSize)
      case 8:
        blockCovered = blockCovered || bootCovers(region, address, 4096)
        mapCovered = mapCovered || bootCovers(region, info.mapAddress, mapBytes)
      default:
        break
      }
    }
    guard blockCovered, mapCovered, archiveCovered, kernelCovered, logCovered else { return nil }
    self.address = address
    self.info = info
    self.regions = regions
  }

  /// The exact 4,096-byte TBIB image. Byte generation delegates to the shared
  /// TarwinBoot encoder so producer and kernel reader cannot drift apart.
  public func blockBytes() -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(4096)
    for offset in 0..<UInt64(4096) { bytes.append(bootInfoByte(info, offset: offset)) }
    return bytes
  }

  /// The exact sorted memory-map image, 32 bytes per descriptor.
  public func mapBytes() -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(regions.count * 32)
    for region in regions {
      for offset in 0..<UInt64(32) { bytes.append(regionByte(region, offset: offset)) }
    }
    return bytes
  }

  public func entryState(architecture: TarwinBootArchitecture, hart: UInt64 = 0)
    -> TarwinBootEntryState
  {
    tarwinBootEntryState(architecture: architecture, handoffAddress: address, hart: hart)
  }
}

public enum TarwinBootComposition {
  /// Compose the machine physical-memory map for one contiguous guest RAM
  /// aperture. `reservations` are firmware, MMIO, kernel-image, panic or
  /// persistent-memory extents owned by the machine composition. They may lie
  /// outside RAM, but they must be pairwise disjoint from each other and from
  /// the boot set and handoff. RAM outside every typed extent remains usable;
  /// no overlap-priority rule exists because overlapping claims are rejected.
  public static func memoryMap(
    ram: GuestAperture,
    bootSet: GuestAperture,
    handoff: GuestAperture,
    reservations: [PhysicalRegion]
  ) -> [PhysicalRegion]? {
    guard bootExtentValid(ram.base, ram.length), bootAligned(ram.base, 4096),
      bootAligned(ram.length, 4096), bootAligned(ram.gapBase, 4096),
      bootAligned(ram.gapLength, 4096), bootExtentValid(bootSet.base, bootSet.length),
      bootExtentValid(handoff.base, handoff.length), bootAligned(bootSet.base, 4096),
      bootAligned(bootSet.length, 4096), bootAligned(handoff.base, 4096),
      bootAligned(handoff.length, 4096), handoff.length >= 4096,
      containsSpan(ram, bootSet.base, bootSet.length),
      containsSpan(ram, handoff.base, handoff.length)
    else { return nil }

    var typed = reservations
    for region in typed {
      guard bootExtentValid(region.base, region.length), region.kind <= 10,
        region.kind != 0, region.kind != 7, region.kind != 8
      else { return nil }
    }
    typed.append(
      PhysicalRegion(base: bootSet.base, length: bootSet.length, kind: 7, attributes: 0))
    typed.append(
      PhysicalRegion(base: handoff.base, length: handoff.length, kind: 8, attributes: 0))
    typed.sort { left, right in
      if left.base != right.base { return left.base < right.base }
      return bootExtentEnd(left.base, left.length) < bootExtentEnd(right.base, right.length)
    }

    var previousEnd: UInt64 = 0
    var havePrevious = false
    for region in typed {
      let end = bootExtentEnd(region.base, region.length)
      if havePrevious && region.base < previousEnd { return nil }
      previousEnd = max(previousEnd, end)
      havePrevious = true
    }

    // RAM that no typed extent claims is usable; a gap in RAM is not RAM
    // and is named only by the typed extents that lie in it.
    var pieces: [PhysicalRegion] = typed
    func usable(_ start: UInt64, _ end: UInt64) {
      if start < end {
        pieces.append(PhysicalRegion(base: start, length: end - start, kind: 0, attributes: 0))
      }
    }
    for extent in ram.extents {
      let extentEnd = bootExtentEnd(extent.base, extent.length)
      var cursor = extent.base
      for region in typed {
        let regionEnd = bootExtentEnd(region.base, region.length)
        let clippedStart = max(region.base, extent.base)
        let clippedEnd = min(regionEnd, extentEnd)
        if clippedStart < clippedEnd {
          usable(cursor, clippedStart)
          cursor = max(cursor, clippedEnd)
        }
      }
      usable(cursor, extentEnd)
    }
    pieces.sort { $0.base < $1.base }
    return bootMemoryMapValid(pieces) ? pieces : nil
  }

  /// Compose a complete handoff for a Tarwin guest. The boot-set extent is
  /// page-rounded guest memory, while `bootSetBytes` is the exact archive byte
  /// count published in TBIB. The caller supplies all facts in `template` —
  /// train, kernel bases, entropy, security state, firmware-table addresses,
  /// framebuffer and options — after authenticating their provenance. This
  /// function validates placement and serialization only; it does not turn a
  /// guest-supplied claim into host authority.
  public static func handoff(
    ram: GuestAperture,
    bootSet: GuestAperture,
    bootSetBytes: UInt64,
    handoff: GuestAperture,
    reservations: [PhysicalRegion],
    template: BootInfo
  ) -> TarwinBootHandoff? {
    guard bootSetBytes != 0, bootSetBytes <= bootSet.length,
      let regions = memoryMap(
        ram: ram, bootSet: bootSet, handoff: handoff, reservations: reservations),
      UInt64(regions.count) <= (handoff.length - 4096) / 32
    else { return nil }
    var info = template
    info.bootSet = bootSet.base
    info.bootSetSize = bootSetBytes
    info.mapAddress = handoff.base + 4096
    info.mapCount = UInt64(regions.count)
    return TarwinBootHandoff(address: handoff.base, info: info, regions: regions)
  }
}

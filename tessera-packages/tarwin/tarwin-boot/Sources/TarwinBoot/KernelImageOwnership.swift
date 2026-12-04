import KCore

/// The physical extent of the measured kernel image reservation. Revision 1
/// of the boot-information block carries the image's physical base but not
/// its length; the kernel image supplies the exact measured extent as its
/// own boot evidence, and the immutable memory map must prove that extent is
/// reserved memory rather than allocator memory or another handoff object.
public struct KernelImageExtent: Equatable, Sendable {
  public let base: UInt64
  public let length: UInt64

  public init(base: UInt64, length: UInt64) {
    self.base = base
    self.length = length
  }

  public func contains(_ address: UInt64) -> Bool {
    address >= base && address - base < length
  }
}

/// The exact reason the immutable memory map cannot own the presented
/// measured-kernel extent. Structural handoff admission proves only the
/// first 4 KiB because the revision-1 block carries no length; these cases
/// concern every byte of the exact extent the kernel image measured.
public enum KernelImageOwnershipFailure: Error, Equatable {
  case memoryMapTruncated(requiredBytes: UInt64, providedBytes: UInt64)
  case malformedMemoryMap(entryIndex: Int)
  case incompleteMemoryMap
  /// Part of the measured kernel reservation lies in memory the map hands
  /// to the kernel allocator. Image memory and allocator frames cannot have
  /// two owners, and allocator memory is never a secondary-entry authority.
  case kernelImageInUsableMemory
  /// Part of the measured kernel reservation overlaps memory the immutable
  /// map assigns to firmware, the boot set, the handoff, the panic record or
  /// another non-reserved owner. The first such kind is exact evidence; a
  /// hole is instead incomplete coverage below.
  case kernelImageOverlapsNonReservedMemory(kind: UInt32)
  /// Reserved-memory entries do not cover the whole measured extent. They
  /// may be piecewise across sorted adjacent entries, but every byte must be
  /// present: a hole is not kernel image memory.
  case uncoveredKernelImageExtent(coveredBytes: UInt64, requiredBytes: UInt64)
}

/// Bind the complete measured-kernel extent to the immutable handoff memory
/// map. The input map is re-walked rather than trusted from an earlier
/// parse: malformed or incomplete bytes after handoff admission are exact
/// mutation evidence. Validation is one pass, allocation-free and changes no
/// machine state.
@_semantics("tarwin.context.any")
@unsafe func bindKernelImageOwnership(
  base: UInt64, length: UInt64,
  map: UnsafeRawBufferPointer, mapCount: UInt64
) -> Result<Void, KernelImageOwnershipFailure> {
  let (mapBytes, overflow) = mapCount.multipliedReportingOverflow(by: 32)
  guard !overflow, mapBytes <= UInt64(map.count) else {
    return .failure(
      .memoryMapTruncated(requiredBytes: mapBytes, providedBytes: UInt64(map.count)))
  }

  var cursor = beginMemoryMap(mapCount, available: UInt64(map.count))
  // Sorted non-overlapping entries make overlap bytes additive: if a hole
  // exists inside the measured span the disjoint pieces cannot sum to its
  // whole length, while exact coverage proves every byte measure-completely.
  var covered: UInt64 = 0
  var inUsable = false
  var firstNonReservedKind: UInt32?
  for index in 0..<Int(mapCount) {
    func word(_ offset: Int) -> UInt64 {
      UInt64(littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + offset, as: UInt64.self))
    }
    let entryBase = word(0)
    let entryLength = word(8)
    let flags = word(16)
    guard acceptRegion(
      &cursor, base: entryBase, length: entryLength, typeAndAttributes: flags,
      reserved: word(24))
    else { return .failure(.malformedMemoryMap(entryIndex: index)) }

    let overlap = bootOwnershipOverlap(base, length, entryBase, entryLength)
    guard overlap != 0 else { continue }
    let kind = UInt32(truncatingIfNeeded: flags)
    if kind == 0 {
      inUsable = true
    } else if kind == 1 {
      covered = bootOwnershipCoverage(current: covered, overlap: overlap, needed: length)
    } else if firstNonReservedKind == nil {
      firstNonReservedKind = kind
    }
  }
  guard completeMemoryMap(cursor) else { return .failure(.incompleteMemoryMap) }
  // Allocator overlap is ownership corruption before any coverage question,
  // exactly as the firmware-table ownership bindings order their evidence.
  if inUsable { return .failure(.kernelImageInUsableMemory) }
  if let firstNonReservedKind {
    return .failure(.kernelImageOverlapsNonReservedMemory(kind: firstNonReservedKind))
  }
  guard covered == length else {
    return .failure(
      .uncoveredKernelImageExtent(coveredBytes: covered, requiredBytes: length))
  }
  return .success(())
}

import KCore
import TarwinMM
import TarwinSecurity

/// The memory manager's physical-page role oracle for the protected
/// translation-table writer (Tarwin section 25.2.1). It answers only from
/// memory ownership: a whole-table frame inside the protected table region
/// is `.pageTable`; a resident frame of the memory-object space takes the
/// role of the object kind that owns it; everything else is unknown and
/// therefore refused by the gate.
///
/// File-pager leases are deliberately not guessed. Their frames belong to
/// the pager rather than to this object space, and this oracle has no
/// pager-owned reverse metadata yet, so they answer nil until that owner is
/// composed. Fail-closed unknown is correct there: a writable alias must
/// never be opened on a role inferred from the requested mapping.
@safe
public struct MemoryObjectPageRoles: ProtectedPhysicalPageRoles {
  public let objects: UnsafePointer<MemoryObjectSpace>
  public let frameBase: UInt64
  public let tableRegionBase: UInt64
  public let tableRegionBytes: UInt64
  private let frameBytes: UInt64
  private let frameCount: Int

  /// `objects` is pinned for the life of the kernel and read only under the
  /// memory lock or another serialization that excludes backing mutation.
  /// `frameBase` is the physical address of object frame zero (the same base
  /// translations publish). The protected table region is one contiguous
  /// physical extent. Nil when either extent overflows or they overlap.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<MemoryObjectSpace>, frameBase: UInt64,
    tableRegionBase: UInt64, tableRegionBytes: UInt64
  ) {
    let count = unsafe objects.pointee.frameCount
    let pageSize = UInt64(unsafe objects.pointee.pageSize)
    let (bytes, bytesOverflow) = UInt64(count).multipliedReportingOverflow(by: pageSize)
    guard count > 0, !bytesOverflow, bytes != 0,
      validExtent(frameBase, length: bytes),
      validExtent(tableRegionBase, length: tableRegionBytes),
      alignedTo(frameBase, alignment: pageSize), alignedTo(tableRegionBase, alignment: pageSize),
      tableRegionBytes % pageSize == 0
    else { return nil }
    let frameEnd = frameBase + bytes
    let tableEnd = tableRegionBase + tableRegionBytes
    guard frameEnd <= tableRegionBase || tableEnd <= frameBase else { return nil }
    unsafe self.objects = objects
    self.frameBase = frameBase
    self.tableRegionBase = tableRegionBase
    self.tableRegionBytes = tableRegionBytes
    frameBytes = bytes
    frameCount = count
  }

  private func contains(_ base: UInt64, _ bytes: UInt64, regionBase: UInt64, regionBytes: UInt64)
    -> Bool
  {
    base >= regionBase && bytes <= regionBytes && base - regionBase <= regionBytes - bytes
  }

  private func role(of ownership: ResidentFrameOwnership) -> PageRole? {
    switch ownership.kind {
    case .anonymous, .clone, .file:
      // A resident frame in a file object is its private anonymous copy;
      // shared file-cache leases are outside this frame space and unknown.
      return .anonymous
    case .contiguous:
      // Contiguous RAM is ordinary writable data memory with a fixed DMA
      // address. It is not MMIO merely because a driver may consume it.
      return .anonymous
    case .code:
      return .signedImageCode
    case .physical:
      switch ownership.physicalUse {
      case .mmioRange: return .deviceMemory
      case .firmwareTable: return .kernelData
      case nil: return nil
      }
    case .empty, .shared:
      return nil
    }
  }

  /// Answer the single role of exactly `[physicalAddress, +byteCount)`.
  /// Large leaves are checked over every base page they cover: their cost
  /// is the size of the leaf being validated, never the amount of memory in
  /// the machine, and mixed ownership can never be mistaken for one role.
  @_semantics("tarwin.context.any")
  public func pageRole(physicalAddress: UInt64, byteCount: UInt64) -> PageRole? {
    guard byteCount != 0, validExtent(physicalAddress, length: byteCount) else { return nil }

    if contains(physicalAddress, byteCount, regionBase: tableRegionBase, regionBytes: tableRegionBytes),
      byteCount == 4096 || byteCount == 16384,
      alignedTo(physicalAddress, alignment: byteCount)
    {
      return .pageTable
    }

    let pageSize = UInt64(unsafe objects.pointee.pageSize)
    guard contains(physicalAddress, byteCount, regionBase: frameBase, regionBytes: frameBytes),
      alignedTo(physicalAddress, alignment: pageSize), byteCount % pageSize == 0
    else { return nil }
    let first = Int((physicalAddress - frameBase) / pageSize)
    let count = Int(byteCount / pageSize)
    guard first < frameCount, count <= frameCount - first else { return nil }
    guard let firstOwnership = unsafe objects.pointee.residentFrameOwnership(first),
      let answer = role(of: firstOwnership)
    else { return nil }
    var frame = first + 1
    while frame < first + count {
      guard let ownership = unsafe objects.pointee.residentFrameOwnership(frame),
        role(of: ownership) == answer
      else { return nil }
      frame += 1
    }
    return answer
  }
}

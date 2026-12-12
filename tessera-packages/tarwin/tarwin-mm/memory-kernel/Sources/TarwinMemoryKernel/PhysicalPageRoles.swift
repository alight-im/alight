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
/// File-pager leases are answered from the memory manager's exact reverse
/// lease ownership rather than guessed from the requested mapping. The pager
/// owns the cache frame itself, but every live lease of it is owned by a
/// memory-object entry; only that ownership may open a mapping through the
/// gate. Frames with no such live owner remain unknown and fail closed.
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
  /// translations publish). When the object space has memory-node topology,
  /// it must be exactly the base topology classified; a mismatch would make
  /// first-touch placement and translation publication describe different
  /// physical memory. The protected table region is one contiguous physical
  /// extent. Nil when either extent overflows, they overlap, or the object
  /// space's installed base contradicts `frameBase`.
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
    if let installedBase = unsafe objects.pointee.framePhysicalBase(), installedBase != frameBase {
      return nil
    }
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

  /// Combine owner evidence into one physical role. A copy-on-write clone
  /// head does not make a shared code frame writable data: while any owner
  /// is a code object, the frame remains signed-image code for every owner.
  /// Ordinary anonymous, file-private, clone and contiguous owners all carry
  /// the anonymous-data role. Physical objects cannot be cloned, so a
  /// physical owner mixed with anything else is inconsistent ownership and
  /// fails closed.
  private func combinedRole(
    data: Bool, code: Bool, physical: Bool, physicalUse: PhysicalMemoryUse?,
    inconsistent: Bool
  ) -> PageRole? {
    guard !inconsistent else { return nil }
    if physical {
      guard !data, !code, let use = physicalUse else { return nil }
      switch use {
      case .mmioRange: return .deviceMemory
      case .firmwareTable: return .kernelData
      }
    }
    if code { return .signedImageCode }
    return data ? .anonymous : nil
  }

  /// Combine every backing owner of one resident frame into its single
  /// physical role.
  private func role(frame: Int) -> PageRole? {
    var data = false
    var code = false
    var physical = false
    var physicalUse: PhysicalMemoryUse?
    var inconsistent = false
    let valid = unsafe objects.pointee.forEachResidentFrameOwner(frame) { kind, use in  // Invariant: objects is the pinned memory-object space, alive for the kernel lifetime; the access is of its live state.
      switch kind {
      case .anonymous, .clone, .file, .contiguous:
        data = true
      case .code:
        code = true
      case .physical:
        if physical, physicalUse != use { inconsistent = true }
        physical = true
        physicalUse = use
      case .empty, .shared:
        inconsistent = true
      }
    }
    guard valid else { return nil }
    return combinedRole(
      data: data, code: code, physical: physical, physicalUse: physicalUse,
      inconsistent: inconsistent)
  }

  /// Combine every memory-object owner of one pager frame into its physical
  /// role. Independent leases of the same cache frame are all visited; a
  /// frame whose owners disagree about a physical-object use, or whose lease
  /// reverse metadata is inconsistent, fails closed.
  private func leaseRole(physicalAddress: UInt64) -> PageRole? {
    var data = false
    var code = false
    var physical = false
    var physicalUse: PhysicalMemoryUse?
    var inconsistent = false
    let valid = unsafe objects.pointee.forEachFileLeaseOwner(physicalAddress) { kind, use in  // Invariant: objects is the pinned memory-object space, alive for the kernel lifetime; the access is of its live state.
      switch kind {
      case .anonymous, .clone, .file, .contiguous:
        data = true
      case .code:
        code = true
      case .physical:
        if physical, physicalUse != use { inconsistent = true }
        physical = true
        physicalUse = use
      case .empty, .shared:
        inconsistent = true
      }
    }
    guard valid else { return nil }
    return combinedRole(
      data: data, code: code, physical: physical, physicalUse: physicalUse,
      inconsistent: inconsistent)
  }

  /// Answer the uniform lease-backed role of a whole page-aligned extent, or
  /// nil when any page is not live pager-backed memory owned by this space.
  private func leaseRangeRole(physicalAddress: UInt64, byteCount: UInt64, pageSize: UInt64) -> PageRole? {
    guard alignedTo(physicalAddress, alignment: pageSize), byteCount % pageSize == 0,
      byteCount / pageSize <= UInt64(Int.max)
    else { return nil }
    guard let answer = leaseRole(physicalAddress: physicalAddress) else { return nil }
    var page: UInt64 = 1
    let count = byteCount / pageSize
    while page < count {
      guard leaseRole(physicalAddress: physicalAddress + page * pageSize) == answer else { return nil }
      page += 1
    }
    return answer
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

    let pageSize = UInt64(unsafe objects.pointee.pageSize)  // Invariant: objects is the pinned memory-object space, alive for the kernel lifetime; the access is of its live state.
    if contains(physicalAddress, byteCount, regionBase: frameBase, regionBytes: frameBytes) {
      // A pager frame overlapping the object frame extent is inconsistent
      // ownership. It must fail closed here rather than being believed as a
      // lease merely because an entry names the same physical address.
      guard alignedTo(physicalAddress, alignment: pageSize), byteCount % pageSize == 0
      else { return nil }
      let first = Int((physicalAddress - frameBase) / pageSize)
      let count = Int(byteCount / pageSize)
      guard first < frameCount, count <= frameCount - first else { return nil }
      guard let answer = role(frame: first) else { return nil }
      var frame = first + 1
      while frame < first + count {
        guard role(frame: frame) == answer else { return nil }
        frame += 1
      }
      return answer
    }
    return leaseRangeRole(physicalAddress: physicalAddress, byteCount: byteCount, pageSize: pageSize)
  }

  /// Classify one physical page for the memory-health monitor's fatal-error
  /// boundary (section 18.5). Only memory whose exact reverse object owners
  /// are user visible backing — ordinary anonymous/file/clone/contiguous data
  /// or signed user image code — may enter the terminate-user-mappings path.
  /// Device memory, protected kernel memory, page tables, guest RAM, unknown
  /// extents and inconsistent ownership are all kernel-or-unknown evidence:
  /// inferring user ownership from any of them would turn kernel corruption
  /// into an ordinary process termination.
  ///
  /// The answer uses the same complete owner walk as the protected mapping
  /// oracle and costs exactly that frame or lease's ownership chain, never a
  /// scan of memory or objects.
  @_semantics("tarwin.context.any")
  public func memoryErrorUse(physicalAddress: UInt64) -> FrameUse {
    let pageSize = UInt64(unsafe objects.pointee.pageSize)  // Invariant: objects is the pinned memory-object space, alive for the kernel lifetime; the access is of its live state.
    guard let role = pageRole(physicalAddress: physicalAddress, byteCount: pageSize)
    else { return .kernelOrUnknown }
    switch role {
    case .anonymous, .signedImageCode:
      return .userMappingsOnly
    case .sealedCompileCode, .kernelCode, .kernelData, .pageTable, .protectedRecord,
      .guestRam, .deviceMemory:
      return .kernelOrUnknown
    }
  }
}

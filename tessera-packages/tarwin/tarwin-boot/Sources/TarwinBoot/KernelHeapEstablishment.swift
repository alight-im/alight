import KCore

/// The exact reason the boot heap's virtual layout cannot be planned.
/// The layout is a proof object: no page is mapped and no frame is consumed
/// here, but every extent it names is page-aligned, inside the separately
/// randomized allocator range and ordered before any device mapping.
public enum KernelHeapLayoutFailure: Error, Equatable {
  case invalidPageSize(UInt64)
  case zeroUsableMemory
  case misalignedUsableMemory(bytes: UInt64, pageSize: UInt64)
  case invalidAllocatorRangeBase(UInt64)
  case invalidAllocatorRangeLength(UInt64)
  case allocatorRangeOverflow
  case allocatorRangeTooSmall(requiredBytes: UInt64, providedBytes: UInt64)
}

/// One half-open virtual extent in the kernel's allocator range.
public struct BootVirtualExtent: Equatable, Sendable {
  public let base: UInt64
  public let length: UInt64

  public var end: UInt64 { base + length }

  init(base: UInt64, length: UInt64) {
    self.base = base
    self.length = length
  }
}

/// The boot heap's placement inside the separately randomized allocator
/// range. The heap object and the architecture port's view of the large
/// allocation range occupy one page each before the heap extent. Each is
/// surrounded by unmapped guard pages; the guard after the port view is also
/// the guard immediately before the heap extent:
///
/// guard, heap object, guard, large-range port view, guard, heap extent.
///
/// Device mappings are placed downward from the end of the allocator range
/// by `BootDeviceMappingPlanner` and never cross `heapExtent.end`.
public struct KernelHeapLayout: Equatable, Sendable {
  public let allocatorRange: BootVirtualExtent
  public let heapObjectPage: BootVirtualExtent
  public let largePortPage: BootVirtualExtent
  public let heapExtent: BootVirtualExtent
  public let pageSize: UInt64

  private init(
    allocatorRange: BootVirtualExtent,
    heapObjectPage: BootVirtualExtent,
    largePortPage: BootVirtualExtent,
    heapExtent: BootVirtualExtent,
    pageSize: UInt64
  ) {
    self.allocatorRange = allocatorRange
    self.heapObjectPage = heapObjectPage
    self.largePortPage = largePortPage
    self.heapExtent = heapExtent
    self.pageSize = pageSize
  }

  /// The size policy of the kernel composition: one sixteenth of usable
  /// memory, clamped to 4 MiB through 512 MiB and rounded up to a whole
  /// page because the extent is established through page mappings. The caller
  /// has already validated `pageSize` through `plan`.
  static func heapExtentBytes(usableMemoryBytes: UInt64, pageSize: UInt64) -> UInt64 {
    let sixteenth = usableMemoryBytes / 16 + (usableMemoryBytes % 16 == 0 ? 0 : 1)
    let clamped = min(max(sixteenth, UInt64(4) << 20), UInt64(512) << 20)
    return (clamped + pageSize - 1) / pageSize * pageSize
  }

  /// Plan the layout with exact failure evidence. `allocatorRangeBase` is
  /// already randomized by the kernel's virtual-memory composition; this
  /// validates that it is an upper-half page boundary and never chooses a
  /// replacement address, because doing so would destroy the layout draw's
  /// provenance.
  public static func plan(
    usableMemoryBytes: UInt64,
    allocatorRangeBase: UInt64,
    allocatorRangeLength: UInt64,
    pageSize: UInt64
  ) -> Result<Self, KernelHeapLayoutFailure> {
    guard pageSize == 4096 || pageSize == 16_384 else {
      return .failure(.invalidPageSize(pageSize))
    }
    guard usableMemoryBytes != 0 else { return .failure(.zeroUsableMemory) }
    guard alignedTo(usableMemoryBytes, alignment: pageSize) else {
      return .failure(.misalignedUsableMemory(bytes: usableMemoryBytes, pageSize: pageSize))
    }
    guard allocatorRangeBase & (UInt64(1) << 63) != 0,
      alignedTo(allocatorRangeBase, alignment: pageSize)
    else { return .failure(.invalidAllocatorRangeBase(allocatorRangeBase)) }
    guard allocatorRangeLength != 0,
      alignedTo(allocatorRangeLength, alignment: pageSize)
    else { return .failure(.invalidAllocatorRangeLength(allocatorRangeLength)) }
    guard validExtent(allocatorRangeBase, length: allocatorRangeLength) else {
      return .failure(.allocatorRangeOverflow)
    }

    let heapBytes = heapExtentBytes(usableMemoryBytes: usableMemoryBytes, pageSize: pageSize)
    let metadataBytes = 5 * pageSize
    let requiredBytes = metadataBytes + heapBytes
    guard requiredBytes <= allocatorRangeLength else {
      return .failure(
        .allocatorRangeTooSmall(requiredBytes: requiredBytes, providedBytes: allocatorRangeLength))
    }

    let heapObjectPage = BootVirtualExtent(base: allocatorRangeBase + pageSize, length: pageSize)
    let largePortPage = BootVirtualExtent(base: allocatorRangeBase + 3 * pageSize, length: pageSize)
    let heapExtent = BootVirtualExtent(base: allocatorRangeBase + metadataBytes, length: heapBytes)
    return .success(Self(
      allocatorRange: BootVirtualExtent(base: allocatorRangeBase, length: allocatorRangeLength),
      heapObjectPage: heapObjectPage,
      largePortPage: largePortPage,
      heapExtent: heapExtent,
      pageSize: pageSize))
  }

  /// Optional form for compositions that already collapse every refusal into
  /// the terminal bad-boot path.
  public init?(
    usableMemoryBytes: UInt64,
    allocatorRangeBase: UInt64,
    allocatorRangeLength: UInt64,
    pageSize: UInt64
  ) {
    guard case .success(let layout) = Self.plan(
      usableMemoryBytes: usableMemoryBytes,
      allocatorRangeBase: allocatorRangeBase,
      allocatorRangeLength: allocatorRangeLength,
      pageSize: pageSize)
    else { return nil }
    self = layout
  }
}

/// The exact reason a downward device-register mapping cannot be placed.
public enum BootDeviceMappingFailure: Error, Equatable {
  case emptyMapping
  case misalignedMappingLength(length: UInt64, pageSize: UInt64)
  case allocatorRangeExhausted(requiredBytes: UInt64, availableBytes: UInt64)
}

/// Places boot-time device-register mappings downward from the end of the
/// allocator range. One unmapped page is reserved beneath every mapping
/// before the next lower mapping is considered; no mapping may cross the end
/// of the heap extent, and the lowest mapping must still keep its unmapped
/// page beneath it, so a mapping can never sit its base on the heap end.
/// That lowest guard page is also the heap extent's only upward separation:
/// the layout carries a guard immediately before the heap extent and none
/// after it, because the space above belongs to descending device mappings
/// and their guards. The planner owns no memory and performs no mapping:
/// it is the allocation-order evidence consumed by architecture code.
public struct BootDeviceMappingPlanner {
  public let layout: KernelHeapLayout
  private var nextEnd: UInt64

  public init(layout: KernelHeapLayout) {
    self.layout = layout
    nextEnd = layout.allocatorRange.end
  }

  public var heapEnd: UInt64 { layout.heapExtent.end }

  public mutating func place(length: UInt64) -> Result<BootVirtualExtent, BootDeviceMappingFailure> {
    guard length != 0 else { return .failure(.emptyMapping) }
    guard alignedTo(length, alignment: layout.pageSize) else {
      return .failure(.misalignedMappingLength(length: length, pageSize: layout.pageSize))
    }
    // The unmapped page beneath every mapping is unconditional, so the space
    // above the heap end is not all placeable: one page of it is the lowest
    // mapping's guard. A mapping whose base would land on the heap end has
    // no unmapped page beneath it at all, which adjacency evidence can never
    // repair because the heap extent has no guard of its own above it.
    let spaceAboveHeap = nextEnd > heapEnd ? nextEnd - heapEnd : 0
    let available = spaceAboveHeap > layout.pageSize ? spaceAboveHeap - layout.pageSize : 0
    guard length <= available else {
      return .failure(.allocatorRangeExhausted(requiredBytes: length, availableBytes: available))
    }
    let base = nextEnd - length
    let extent = BootVirtualExtent(base: base, length: length)
    nextEnd = base >= layout.pageSize ? base - layout.pageSize : 0
    return .success(extent)
  }
}

/// The exact boot-order refusal when the kernel heap cannot yet be
/// established. The order is IM-044's machine-wide rule: the structural
/// handoff and physical memory inventory exist first, every processor has
/// published its evidence and entered before machine security is activated,
/// and only then may the heap's backing be established.
public enum KernelHeapEstablishmentFailure: Error, Equatable {
  case handoffAlreadyAdmitted
  case handoffNotAdmitted
  case memoryInventoryAlreadyEstablished
  case memoryInventoryNotEstablished
  case processorPopulationAlreadyPublished
  case processorPopulationNotPublished
  case machineSecurityAlreadyActivated
  case machineSecurityNotActivated
  case heapAlreadyEstablished
  case invalidHeapLayout(KernelHeapLayoutFailure)
}

/// One-shot early-boot ordering evidence for heap establishment. The caller
/// performs the architecture and memory-management work named by each
/// transition; this object makes the order and one-shot consumption explicit
/// in fixed storage. A refused transition changes no state.
public struct KernelHeapEstablishment {
  private enum Phase: UInt8 {
    case entry
    case handoffAdmitted
    case memoryInventoryEstablished
    case processorPopulationPublished
    case machineSecurityActivated
    case heapEstablished
  }

  private var phase = Phase.entry

  public init() {}

  public var heapEstablished: Bool { phase == .heapEstablished }

  /// The ordering refusal `establishHeap` would produce before looking at
  /// the layout. Composition code needs the same preflight because it proves
  /// the draw's virtual ownership after layout validation but before the
  /// one-shot heap phase may be consumed.
  var heapOrderingFailure: KernelHeapEstablishmentFailure? {
    switch phase {
    case .entry:
      return .handoffNotAdmitted
    case .handoffAdmitted:
      return .memoryInventoryNotEstablished
    case .memoryInventoryEstablished:
      return .processorPopulationNotPublished
    case .processorPopulationPublished:
      return .machineSecurityNotActivated
    case .heapEstablished:
      return .heapAlreadyEstablished
    case .machineSecurityActivated:
      return nil
    }
  }

  public mutating func admitHandoff() -> Result<Void, KernelHeapEstablishmentFailure> {
    guard phase == .entry else { return .failure(.handoffAlreadyAdmitted) }
    phase = .handoffAdmitted
    return .success(())
  }

  public mutating func establishMemoryInventory() -> Result<Void, KernelHeapEstablishmentFailure> {
    switch phase {
    case .entry:
      return .failure(.handoffNotAdmitted)
    case .handoffAdmitted:
      phase = .memoryInventoryEstablished
      return .success(())
    case .memoryInventoryEstablished, .processorPopulationPublished,
      .machineSecurityActivated, .heapEstablished:
      return .failure(.memoryInventoryAlreadyEstablished)
    }
  }

  public mutating func publishProcessorPopulation() -> Result<Void, KernelHeapEstablishmentFailure> {
    switch phase {
    case .entry:
      return .failure(.handoffNotAdmitted)
    case .handoffAdmitted:
      return .failure(.memoryInventoryNotEstablished)
    case .memoryInventoryEstablished:
      phase = .processorPopulationPublished
      return .success(())
    case .processorPopulationPublished, .machineSecurityActivated, .heapEstablished:
      return .failure(.processorPopulationAlreadyPublished)
    }
  }

  public mutating func activateMachineSecurity() -> Result<Void, KernelHeapEstablishmentFailure> {
    switch phase {
    case .entry:
      return .failure(.handoffNotAdmitted)
    case .handoffAdmitted:
      return .failure(.memoryInventoryNotEstablished)
    case .memoryInventoryEstablished:
      return .failure(.processorPopulationNotPublished)
    case .processorPopulationPublished:
      phase = .machineSecurityActivated
      return .success(())
    case .machineSecurityActivated, .heapEstablished:
      return .failure(.machineSecurityAlreadyActivated)
    }
  }

  /// Plan and admit the heap layout only after every machine-wide processor
  /// and security prerequisite. Layout failure is exact and leaves the
  /// ordering state unchanged; in a real boot it is terminal evidence rather
  /// than an invitation to retry with a different layout draw.
  public mutating func establishHeap(
    usableMemoryBytes: UInt64,
    allocatorRangeBase: UInt64,
    allocatorRangeLength: UInt64,
    pageSize: UInt64
  ) -> Result<KernelHeapLayout, KernelHeapEstablishmentFailure> {
    if let refusal = heapOrderingFailure { return .failure(refusal) }

    switch KernelHeapLayout.plan(
      usableMemoryBytes: usableMemoryBytes,
      allocatorRangeBase: allocatorRangeBase,
      allocatorRangeLength: allocatorRangeLength,
      pageSize: pageSize)
    {
    case .success(let layout):
      phase = .heapEstablished
      return .success(layout)
    case .failure(let failure):
      return .failure(.invalidHeapLayout(failure))
    }
  }
}

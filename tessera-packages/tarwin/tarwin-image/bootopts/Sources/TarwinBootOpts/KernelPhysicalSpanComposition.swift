import TarwinBoot
import TarwinImage

// Canonical physical-span composition for §7.6 placement. The draw itself
// consumes one normalized suitable-memory inventory and one normalized
// exclusion inventory. Boot firmware, tarboot and a soft-rebooting kernel do
// not naturally hold ownership evidence in that shape: memory nodes,
// firmware reservations, the incoming boot set, the handoff block and map,
// firmware tables, trampolines and update-slot extents are discovered as
// separate streams. These operations compose those streams without heap
// storage or a second interpretation of overlap arithmetic. The caller owns
// the fixed output storage behind `writeSpan`, exactly as it owns the memory
// the placement draw later reserves.

/// Why span composition cannot produce normalized placement evidence.
public enum KernelPhysicalSpanCompositionRejection: UInt8, Equatable, Sendable, Error {
  /// An input stream is unsorted, overlapping, empty-extent or has wrapping
  /// arithmetic. Normalization is evidence validation, not repair of hostile
  /// or corrupt memory inventory bytes.
  case malformedInput = 0
  /// The caller's fixed output storage rejected a span. Composition stops at
  /// once; no partially written output count is reported as evidence.
  case outputCapacityExhausted = 1
}

/// Whether `spanAt` is an indexed normalized span stream: every span valid,
/// sorted by base and non-overlapping. Adjacent spans are normalized because
/// memory firmware often reports adjacent nodes separately; union composition
/// coalesces them where one contiguous extent is the semantic result.
///
/// The function allocates nothing and reads every indexed entry once.
public func kernelPhysicalSpansAreNormalized(
  count: UInt64, spanAt: (UInt64) -> KernelPhysicalMemorySpan?
) -> Bool {
  var first = true
  var end: UInt64 = 0
  var index: UInt64 = 0
  while index < count {
    guard let span = spanAt(index), span.valid else { return false }
    if !first && span.base < end { return false }
    end = span.end
    first = false
    index += 1
  }
  return true
}

private func spanCompositionWrite(
  _ index: inout UInt64, _ span: KernelPhysicalMemorySpan,
  _ writeSpan: (UInt64, KernelPhysicalMemorySpan) -> Bool
) -> Bool {
  guard writeSpan(index, span) else { return false }
  index += 1
  return true
}

/// Merge two normalized span streams into their canonical union.
///
/// Overlapping and adjacent input spans become one output span. Inputs remain
/// evidence streams: neither is copied or sorted here, and malformed input is
/// rejected rather than repaired. `writeSpan` receives output spans at dense
/// zero-based indexes in ascending order and returns whether its fixed storage
/// accepted the span. Storage for `firstCount + secondCount` spans is always
/// sufficient. On success the result is the output count. The scan is
/// linear in the two input counts and allocates nothing.
///
/// This is the canonical way to combine independently discovered exclusion
/// inventories before calling `chooseKernelPhysicalPlacement` or
/// `stageKernelImagePlacement`. It must not be used to union suitable-memory
/// banks with exclusions: banks and exclusions are different evidence planes.
public func mergeKernelPhysicalSpans(
  firstCount: UInt64, firstAt: (UInt64) -> KernelPhysicalMemorySpan?,
  secondCount: UInt64, secondAt: (UInt64) -> KernelPhysicalMemorySpan?,
  writeSpan: (UInt64, KernelPhysicalMemorySpan) -> Bool
) -> Result<UInt64, KernelPhysicalSpanCompositionRejection> {
  guard kernelPhysicalSpansAreNormalized(count: firstCount, spanAt: firstAt),
    kernelPhysicalSpansAreNormalized(count: secondCount, spanAt: secondAt)
  else { return .failure(.malformedInput) }

  var firstIndex: UInt64 = 0
  var secondIndex: UInt64 = 0
  var outputCount: UInt64 = 0
  var pending: KernelPhysicalMemorySpan?

  func emit(_ span: KernelPhysicalMemorySpan) -> Bool {
    guard let current = pending else {
      pending = span
      return true
    }
    // Adjacency is one continuous physical extent. Valid input ends do not
    // wrap, so the union end cannot wrap either.
    if span.base <= current.end {
      if span.end > current.end {
        pending = KernelPhysicalMemorySpan(
          base: current.base, length: span.end - current.base)
      }
      return true
    }
    guard spanCompositionWrite(&outputCount, current, writeSpan) else { return false }
    pending = span
    return true
  }

  while firstIndex < firstCount || secondIndex < secondCount {
    let first = firstIndex < firstCount ? firstAt(firstIndex) : nil
    let second = secondIndex < secondCount ? secondAt(secondIndex) : nil
    let next: KernelPhysicalMemorySpan
    if let first, let second {
      if first.base < second.base || (first.base == second.base && first.end <= second.end) {
        next = first
        firstIndex += 1
      } else {
        next = second
        secondIndex += 1
      }
    } else if let first {
      next = first
      firstIndex += 1
    } else if let second {
      next = second
      secondIndex += 1
    } else {
      return .failure(.malformedInput)
    }
    guard emit(next) else { return .failure(.outputCapacityExhausted) }
  }
  if let pending,
    !spanCompositionWrite(&outputCount, pending, writeSpan)
  {
    return .failure(.outputCapacityExhausted)
  }
  return .success(outputCount)
}

/// Subtract normalized exclusion spans from normalized memory-bank spans.
///
/// The output is every maximal free extent of the banks in ascending order.
/// Exclusions may cross bank boundaries and may lie outside every bank; bytes
/// outside a bank simply have no effect. This operation is not required by
/// the placement draw, which subtracts exclusions internally, but is the
/// canonical evidence transformation for a boot path that must publish or
/// reserve the resulting free inventory itself. It is linear in the input
/// counts, writes through caller-owned fixed storage and allocates nothing.
/// Storage for `bankCount + exclusionCount` spans is always sufficient.
public func subtractKernelPhysicalSpans(
  bankCount: UInt64, bankAt: (UInt64) -> KernelPhysicalMemorySpan?,
  exclusionCount: UInt64, exclusionAt: (UInt64) -> KernelPhysicalMemorySpan?,
  writeSpan: (UInt64, KernelPhysicalMemorySpan) -> Bool
) -> Result<UInt64, KernelPhysicalSpanCompositionRejection> {
  guard kernelPhysicalSpansAreNormalized(count: bankCount, spanAt: bankAt),
    kernelPhysicalSpansAreNormalized(count: exclusionCount, spanAt: exclusionAt)
  else { return .failure(.malformedInput) }

  var outputCount: UInt64 = 0
  var pending: KernelPhysicalMemorySpan?
  var exclusionIndex: UInt64 = 0
  var bankIndex: UInt64 = 0

  func emit(_ span: KernelPhysicalMemorySpan) -> Bool {
    guard let current = pending else {
      pending = span
      return true
    }
    // Adjacent memory banks are one contiguous physical extent; a boundary
    // with no byte excluded must not split the published free inventory.
    if span.base <= current.end {
      if span.end > current.end {
        pending = KernelPhysicalMemorySpan(
          base: current.base, length: span.end - current.base)
      }
      return true
    }
    guard spanCompositionWrite(&outputCount, current, writeSpan) else { return false }
    pending = span
    return true
  }

  while bankIndex < bankCount {
    guard let bank = bankAt(bankIndex) else { return .failure(.malformedInput) }
    while exclusionIndex < exclusionCount {
      guard let exclusion = exclusionAt(exclusionIndex) else { return .failure(.malformedInput) }
      if exclusion.end > bank.base { break }
      exclusionIndex += 1
    }

    var freeStart = bank.base
    var scanIndex = exclusionIndex
    while scanIndex < exclusionCount {
      guard let exclusion = exclusionAt(scanIndex) else { return .failure(.malformedInput) }
      if exclusion.base >= bank.end { break }
      let cutStart = max(exclusion.base, bank.base)
      let cutEnd = min(exclusion.end, bank.end)
      if cutStart > freeStart {
        guard emit(KernelPhysicalMemorySpan(base: freeStart, length: cutStart - freeStart))
        else { return .failure(.outputCapacityExhausted) }
      }
      if cutEnd > freeStart { freeStart = cutEnd }
      if freeStart >= bank.end { break }
      scanIndex += 1
    }
    if freeStart < bank.end {
      guard emit(KernelPhysicalMemorySpan(base: freeStart, length: bank.end - freeStart))
      else { return .failure(.outputCapacityExhausted) }
    }
    bankIndex += 1
  }
  if let pending,
    !spanCompositionWrite(&outputCount, pending, writeSpan)
  {
    return .failure(.outputCapacityExhausted)
  }
  return .success(outputCount)
}

/// Maximum number of independently owned physical extents a revision-1
/// handoff names: block, memory map, boot set, kernel image, framebuffer,
/// event log, RSDP prefix, device-tree header prefix, UEFI system-table
/// prefix and panic record.
public let kernelHandoffOwnedExtentLimit: Int = 10

/// Why the physical extents a handoff names cannot become placement
/// exclusions.
public enum KernelHandoffPlacementEvidenceRejection: UInt8, Equatable, Sendable, Error {
  /// Required boot-set, memory-map or kernel extents are absent, empty,
  /// wrapping or otherwise not representable physical evidence.
  case invalidBootInformation = 0
  /// The framebuffer description is internally inconsistent or wraps.
  case malformedFramebuffer = 1
  /// A firmware-table address violates its format alignment or the UEFI
  /// RSDP/system-table pair is only half present.
  case malformedFirmwareTable = 2
  /// Two independently owned extents overlap. They cannot be merged without
  /// hiding ownership corruption the depth validator must reject.
  case overlappingHandoffExtents = 3
  /// A memory map supplied to derive the panic-record extent is malformed or
  /// does not contain the record under the panic-record ownership kind.
  case malformedMemoryMap = 4
}

/// Sorted normalized inventory of every independently owned physical extent
/// a handoff names. The value is fixed storage: constructing, copying or
/// querying it never allocates. Use it as the boot-chain exclusion plane of
/// a §7.6 placement draw, merged through `mergeKernelPhysicalSpans` when the
/// boot path also owns trampoline, update-slot or firmware extents the
/// handoff itself does not name.
public struct KernelHandoffExclusionInventory: Equatable, Sendable {
  private var spans: InlineArray<10, KernelPhysicalMemorySpan>
  public private(set) var count: Int

  init(spans: InlineArray<10, KernelPhysicalMemorySpan>, count: Int) {
    self.spans = spans
    self.count = count
  }

  /// Inventories are equal when their populated sorted spans are equal;
  /// unused fixed-storage slots are representation detail, not evidence.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.count == rhs.count else { return false }
    var index = 0
    while index < lhs.count {
      if lhs.spans[index] != rhs.spans[index] { return false }
      index += 1
    }
    return true
  }

  /// Span `index`, or nil outside `0..<count`. Indexes are dense and sorted
  /// by physical base, so the closure form can be passed directly to the
  /// placement and span-composition APIs.
  public func span(at index: UInt64) -> KernelPhysicalMemorySpan? {
    guard index < UInt64(count) else { return nil }
    return spans[Int(index)]
  }
}

private func insertionSortHandoffSpan(
  _ span: KernelPhysicalMemorySpan,
  into spans: inout InlineArray<10, KernelPhysicalMemorySpan>, count: inout Int
) {
  var position = count
  while position > 0 && spans[position - 1].base > span.base {
    if position < kernelHandoffOwnedExtentLimit { spans[position] = spans[position - 1] }
    position -= 1
  }
  spans[position] = span
  count += 1
}

private func appendHandoffSpan(
  _ span: KernelPhysicalMemorySpan?,
  into spans: inout InlineArray<10, KernelPhysicalMemorySpan>, count: inout Int
) -> Bool {
  guard let span else { return true }
  guard span.valid, count < kernelHandoffOwnedExtentLimit else { return false }
  insertionSortHandoffSpan(span, into: &spans, count: &count)
  return true
}

/// Derive the exact physical extents excluded by one proposed or decoded
/// revision-1 handoff.
///
/// `info` uses the same field meanings as `validateKernelHandoffStructure`;
/// `geometry` is the authenticated kernel image's measured extent and
/// strictest load alignment. `panicRecordBytes` is the length of the reserved
/// panic-record extent when `info.panicRecord` is nonzero, because revision 1
/// carries the record's base but not its length. The function proves field
/// shape and pairwise ownership disjointness, then returns a sorted fixed
/// inventory suitable as placement exclusions. It does not dereference any
/// physical address and does not replace complete handoff validation.
///
/// Keeping this derivation in the boot-options package removes the unsafe
/// alternative in which tarboot and soft reboot each transcribe the same ten
/// fields with different boundary rules. A placement drawn against these
/// exclusions cannot collide with the objects that the kernel-side depth
/// validator will later require to be independent.
public func kernelHandoffExclusionInventory(
  info: BootInfo, geometry: KernelImagePlacementGeometry,
  blockAddress: UInt64, panicRecordBytes: UInt64 = 0
) -> Result<KernelHandoffExclusionInventory, KernelHandoffPlacementEvidenceRejection> {
  guard bootBlockFits(blockAddress, capacity: 4096), info.bootSet != 0,
    handoffExtentValid(info.bootSet, info.bootSetSize),
    info.mapAddress != 0, info.mapCount != 0
  else { return .failure(.invalidBootInformation) }
  let (mapBytes, mapOverflow) = info.mapCount.multipliedReportingOverflow(by: 32)
  guard !mapOverflow, handoffExtentValid(info.mapAddress, mapBytes),
    handoffExtentValid(info.kernelPhysical, geometry.bytes)
  else { return .failure(.invalidBootInformation) }

  guard let framebufferBytes = handoffFramebufferBytes(info)
  else { return .failure(.malformedFramebuffer) }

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

  guard (info.logAddress == 0) == (info.logSize == 0)
  else { return .failure(.invalidBootInformation) }
  if info.logSize != 0 {
    guard handoffExtentValid(info.logAddress, info.logSize)
    else { return .failure(.invalidBootInformation) }
  }
  if info.panicRecord != 0 {
    guard handoffExtentValid(info.panicRecord, panicRecordBytes)
    else { return .failure(.invalidBootInformation) }
  } else if panicRecordBytes != 0 {
    return .failure(.invalidBootInformation)
  }

  var spans = InlineArray<10, KernelPhysicalMemorySpan>(
    repeating: KernelPhysicalMemorySpan(base: 0, length: 0))
  var count = 0
  guard
    appendHandoffSpan(
      KernelPhysicalMemorySpan(base: blockAddress, length: 4096), into: &spans, count: &count),
    appendHandoffSpan(
      KernelPhysicalMemorySpan(base: info.mapAddress, length: mapBytes), into: &spans,
      count: &count),
    appendHandoffSpan(
      KernelPhysicalMemorySpan(base: info.bootSet, length: info.bootSetSize), into: &spans,
      count: &count),
    appendHandoffSpan(
      KernelPhysicalMemorySpan(base: info.kernelPhysical, length: geometry.bytes), into: &spans,
      count: &count)
  else { return .failure(.invalidBootInformation) }
  if framebufferBytes != 0,
    !appendHandoffSpan(
      KernelPhysicalMemorySpan(base: info.framebuffer, length: framebufferBytes),
      into: &spans, count: &count)
  { return .failure(.invalidBootInformation) }
  if info.logSize != 0,
    !appendHandoffSpan(
      KernelPhysicalMemorySpan(base: info.logAddress, length: info.logSize),
      into: &spans, count: &count)
  { return .failure(.invalidBootInformation) }
  if info.rsdp != 0,
    !appendHandoffSpan(
      KernelPhysicalMemorySpan(base: info.rsdp, length: kernelHandoffRSDPBytes),
      into: &spans, count: &count)
  { return .failure(.invalidBootInformation) }
  if info.deviceTree != 0,
    !appendHandoffSpan(
      KernelPhysicalMemorySpan(
        base: info.deviceTree, length: kernelHandoffDeviceTreeHeaderBytes),
      into: &spans, count: &count)
  { return .failure(.invalidBootInformation) }
  if info.uefiTable != 0,
    !appendHandoffSpan(
      KernelPhysicalMemorySpan(base: info.uefiTable, length: kernelHandoffUEFISystemTableBytes),
      into: &spans, count: &count)
  { return .failure(.invalidBootInformation) }
  if info.panicRecord != 0,
    !appendHandoffSpan(
      KernelPhysicalMemorySpan(base: info.panicRecord, length: panicRecordBytes),
      into: &spans, count: &count)
  { return .failure(.invalidBootInformation) }

  guard count != 0 else { return .failure(.invalidBootInformation) }
  var index = 1
  while index < count {
    if spans[index].base < spans[index - 1].end {
      return .failure(.overlappingHandoffExtents)
    }
    index += 1
  }
  return .success(KernelHandoffExclusionInventory(spans: spans, count: count))
}

/// Derive handoff placement exclusions, using the memory map itself to prove
/// the panic-record length absent from the revision-1 handoff fields.
///
/// The scan is allocation-free and linear in `regionCount`. Regions must be
/// valid, sorted and non-overlapping, matching the ownership evidence shape
/// consumed by `validateKernelHandoffStructure`; a panic record must begin a
/// region of kind `panicRecord`. Other ownership coverage remains the job of
/// complete handoff validation. This overload prevents every soft-reboot
/// caller from developing a second interpretation of where panic-record
/// length evidence lives.
public func kernelHandoffExclusionInventory(
  info: BootInfo, geometry: KernelImagePlacementGeometry,
  blockAddress: UInt64,
  regionCount: UInt64, regionAt: (UInt64) -> PhysicalRegion?
) -> Result<KernelHandoffExclusionInventory, KernelHandoffPlacementEvidenceRejection> {
  guard regionCount == info.mapCount else { return .failure(.malformedMemoryMap) }
  var panicRecordBytes: UInt64 = 0
  var sortedEnd: UInt64 = 0
  var first = true
  var foundPanic = false
  var index: UInt64 = 0
  while index < regionCount {
    guard let region = regionAt(index), handoffExtentValid(region.base, region.length),
      region.kind <= KernelHandoffMemoryKind.unusable.rawValue
    else { return .failure(.malformedMemoryMap) }
    if first {
      first = false
    } else if region.base < sortedEnd {
      return .failure(.malformedMemoryMap)
    }
    sortedEnd = region.base + region.length
    if !foundPanic && region.kind == KernelHandoffMemoryKind.panicRecord.rawValue
      && region.base == info.panicRecord
    {
      panicRecordBytes = region.length
      foundPanic = true
    }
    index += 1
  }
  if info.panicRecord != 0 {
    guard foundPanic else { return .failure(.malformedMemoryMap) }
  }
  return kernelHandoffExclusionInventory(
    info: info, geometry: geometry, blockAddress: blockAddress,
    panicRecordBytes: panicRecordBytes)
}

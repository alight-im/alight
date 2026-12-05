import KCore

/// The outcome of one unbiased raw-payload physical-placement draw.
public enum SoCPhysicalPlacement: Equatable, Sendable {
  /// The selected aligned physical base. The caller must still pin this exact
  /// extent in the memory map before using it.
  case placement(UInt64)
  /// The random word fell in the rejection tail for the number of suitable
  /// positions. Draw a fresh word; do not round, mask or retry the same word.
  case drawAgain
  /// No usable memory position can hold the requested extent.
  case unavailable
}

private func validSoCSpan(_ span: SoCMemorySpan) -> Bool {
  validExtent(span.base, length: span.length)
}

private func endOfSoCSpan(_ span: SoCMemorySpan) -> UInt64 {
  span.base + span.length
}

private func normalizedSoCSpans(_ spans: UnsafeBufferPointer<SoCMemorySpan>) -> Bool {
  var first = true
  var end: UInt64 = 0
  for span in spans {
    guard validSoCSpan(span) else { return false }
    if !first { guard span.base >= end else { return false } }
    end = endOfSoCSpan(span)
    first = false
  }
  return true
}

private func alignSoCUp(_ value: UInt64, alignment: UInt64) -> UInt64? {
  let mask = alignment - 1
  guard value <= UInt64.max - mask else { return nil }
  return (value + mask) & ~mask
}

private func siftPlacementCuts(_ cuts: UnsafeMutableBufferPointer<UInt64>, count: Int, root: Int) {
  var parent = root
  while true {
    let left = parent * 2 + 1
    let right = left + 1
    var largest = parent
    if left < count && cuts[largest] < cuts[left] { largest = left }
    if right < count && cuts[largest] < cuts[right] { largest = right }
    if largest == parent { return }
    let value = cuts[parent]
    cuts[parent] = cuts[largest]
    cuts[largest] = value
    parent = largest
  }
}

private func sortPlacementCuts(_ cuts: UnsafeMutableBufferPointer<UInt64>, count: Int) {
  if count < 2 { return }
  var root = count / 2
  while root > 0 {
    root -= 1
    siftPlacementCuts(cuts, count: count, root: root)
  }
  var end = count
  while end > 1 {
    end -= 1
    let value = cuts[0]
    cuts[0] = cuts[end]
    cuts[end] = value
    siftPlacementCuts(cuts, count: end, root: 0)
  }
}

private func addPlacementCut(
  _ cuts: UnsafeMutableBufferPointer<UInt64>, count: inout Int, value: UInt64
) -> Bool {
  guard count < cuts.count else { return false }
  cuts[count] = value
  count += 1
  return true
}

private func addExclusionCuts(
  _ spans: UnsafeBufferPointer<SoCMemorySpan>, cuts: UnsafeMutableBufferPointer<UInt64>,
  count: inout Int, bankStart: UInt64, bankEnd: UInt64
) -> Bool {
  for span in spans {
    let end = endOfSoCSpan(span)
    if end <= bankStart { continue }
    if span.base >= bankEnd { break }
    let start = max(span.base, bankStart)
    let clippedEnd = min(end, bankEnd)
    guard addPlacementCut(cuts, count: &count, value: start),
      addPlacementCut(cuts, count: &count, value: clippedEnd)
    else { return false }
  }
  return true
}

private func firstExclusionEndingAfter(
  _ spans: UnsafeBufferPointer<SoCMemorySpan>, start: UInt64
) -> Int {
  var low = 0
  var high = spans.count
  while low < high {
    let middle = low + (high - low) / 2
    if endOfSoCSpan(spans[middle]) <= start { low = middle + 1 } else { high = middle }
  }
  return low
}

private func sortedExclusionIntersects(
  _ spans: UnsafeBufferPointer<SoCMemorySpan>, start: UInt64, end: UInt64
) -> Bool {
  let index = firstExclusionEndingAfter(spans, start: start)
  return index < spans.count && spans[index].base < end
}

private func segmentIsFree(
  reservations: UnsafeBufferPointer<SoCMemorySpan>, pinned: UnsafeBufferPointer<SoCMemorySpan>,
  start: UInt64, end: UInt64
) -> Bool {
  !sortedExclusionIntersects(reservations, start: start, end: end)
    && !sortedExclusionIntersects(pinned, start: start, end: end)
}

private func placementCount(
  start: UInt64, end: UInt64, bytes: UInt64, alignment: UInt64
) -> UInt64 {
  guard let first = alignSoCUp(start, alignment: alignment), first < end,
    bytes <= end - first
  else { return 0 }
  return 1 + (end - first - bytes) / alignment
}

/// Count or select uniformly among all aligned physical positions available
/// to a raw SoC payload.
///
/// `memoryBanks` is the normalized usable memory inventory. `reservations`
/// and `pinned` are normalized exclusion inventories: static reserved memory,
/// the outward-rounded device tree, the incoming boot-set pin, the boot-info
/// reservation and every other extent already owned by firmware or tarboot.
/// Normalized means valid, sorted by base and non-overlapping; adjacent spans
/// are accepted. Exclusions may lie outside memory banks and the two exclusion
/// lists may overlap one another, but entries inside each list may not.
///
/// `bytes` need not be aligned. A candidate start must be aligned to
/// `alignment` and the complete half-open extent must fit before the next
/// exclusion or usable-bank end. Bank edges are rounded inward to
/// `pageSize` first, exactly as `writeSoCMemoryMap` publishes them: bytes
/// in a partial outer page are not placement candidates, and two adjacent
/// memory nodes join only when their shared edge is itself page-aligned.
/// All suitable starts in all banks have equal weight; there is no per-bank
/// or per-descriptor bias. `cuts` is caller-owned scratch whose contents are
/// not meaningful on return. Its capacity must be at least
/// `2 * (reservations.count + pinned.count + 1)`.
///
/// The function inspects memory evidence only. It neither writes memory nor
/// publishes the selected extent; composition must pin the exact result in
/// the Appendix A.1 memory map before installing image bytes there.
public func chooseSoCPhysicalPlacement(
  memoryBanks: UnsafeBufferPointer<SoCMemorySpan>,
  reservations: UnsafeBufferPointer<SoCMemorySpan>,
  pinned: UnsafeBufferPointer<SoCMemorySpan>,
  pageSize: UInt64,
  bytes: UInt64,
  alignment: UInt64,
  randomWord: UInt64,
  cuts: UnsafeMutableBufferPointer<UInt64>
) -> SoCPhysicalPlacement? {
  let maxExclusions = Int.max / 2 - 1
  guard !memoryBanks.isEmpty, bytes > 0, isPowerOfTwo(pageSize), pageSize >= 4096,
    isPowerOfTwo(alignment), alignment >= 4096,
    normalizedSoCSpans(memoryBanks), normalizedSoCSpans(reservations),
    normalizedSoCSpans(pinned),
    pinned.count <= maxExclusions,
    reservations.count <= maxExclusions - pinned.count,
    cuts.count >= 2 * (reservations.count + pinned.count + 1)
  else { return nil }

  func pass(select rank: inout UInt64?) -> UInt64? {
    var total: UInt64 = 0
    var bankIndex = 0
    while bankIndex < memoryBanks.count {
      guard let firstStart = alignSoCUp(memoryBanks[bankIndex].base, alignment: pageSize)
      else { return nil }
      let firstEnd = endOfSoCSpan(memoryBanks[bankIndex]) & ~(pageSize - 1)
      bankIndex += 1
      if firstStart >= firstEnd { continue }
      let bankStart = firstStart
      var bankEnd = firstEnd
      // Adjacent memory nodes are one physical extent only when inward
      // rounding leaves no partial-page hole at their shared edge. An
      // unaligned edge is a hole in the publishable map, never memory the
      // kernel may receive simply because the hardware rows touch there.
      while bankIndex < memoryBanks.count {
        guard let nextStart = alignSoCUp(memoryBanks[bankIndex].base, alignment: pageSize)
        else { return nil }
        let nextEnd = endOfSoCSpan(memoryBanks[bankIndex]) & ~(pageSize - 1)
        guard nextStart < nextEnd, nextStart == bankEnd else { break }
        bankEnd = nextEnd
        bankIndex += 1
      }
      var cutCount = 0
      guard addPlacementCut(cuts, count: &cutCount, value: bankStart),
        addPlacementCut(cuts, count: &cutCount, value: bankEnd),
        addExclusionCuts(
          reservations, cuts: cuts, count: &cutCount, bankStart: bankStart, bankEnd: bankEnd),
        addExclusionCuts(
          pinned, cuts: cuts, count: &cutCount, bankStart: bankStart, bankEnd: bankEnd)
      else { return nil }
      sortPlacementCuts(cuts, count: cutCount)
      var position = 0
      while position + 1 < cutCount {
        let start = cuts[position]
        var next = position + 1
        while next < cutCount && cuts[next] == start { next += 1 }
        guard next < cutCount else { break }
        let end = cuts[next]
        if start < end
          && segmentIsFree(reservations: reservations, pinned: pinned, start: start, end: end)
        {
          let countHere = placementCount(start: start, end: end, bytes: bytes, alignment: alignment)
          if rank != nil {
            if rank! < countHere {
              return firstAlignedPlacement(start: start, alignment: alignment, rank: rank!)
            }
            rank! -= countHere
          } else {
            // Disjoint aligned positions in disjoint segments cannot overflow:
            // alignment is at least 4096, so even the entire address space has
            // at most 2^52 positions.
            total += countHere
          }
        }
        position = next
      }
    }
    return total
  }

  var noSelection: UInt64?
  guard let total = pass(select: &noSelection) else { return nil }
  guard total != 0 else { return .unavailable }
  guard randomWord >= (0 &- total) % total else { return .drawAgain }
  var rank: UInt64? = randomWord % total
  guard let selected = pass(select: &rank) else { return nil }
  return .placement(selected)
}

private func firstAlignedPlacement(start: UInt64, alignment: UInt64, rank: UInt64) -> UInt64 {
  // The caller reaches this helper only after `placementCount` proved that the
  // aligned first position exists and rank is inside that segment.
  ((start + alignment - 1) & ~(alignment - 1)) + rank * alignment
}

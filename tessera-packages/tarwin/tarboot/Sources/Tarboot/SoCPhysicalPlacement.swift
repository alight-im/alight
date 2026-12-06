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

private func placementCount(
  start: UInt64, end: UInt64, bytes: UInt64, alignment: UInt64
) -> UInt64 {
  guard let first = alignSoCUp(start, alignment: alignment), first < end,
    bytes <= end - first
  else { return 0 }
  return 1 + (end - first - bytes) / alignment
}

private func firstAlignedPlacement(start: UInt64, alignment: UInt64, rank: UInt64) -> UInt64 {
  // The caller reaches this helper only after `placementCount` proved that the
  // aligned first position exists and rank is inside that segment.
  ((start + alignment - 1) & ~(alignment - 1)) + rank * alignment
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
/// exclusion or usable-bank end. `alignment` must be at least `pageSize`, so
/// every candidate is independently page-owned. Adjacent memory nodes are one
/// contiguous physical extent before their outer edges are rounded inward to
/// `pageSize`, exactly as `writeSoCMemoryMap` publishes them: bytes in a
/// partial page at the outside of a contiguous run are not placement
/// candidates, but an unaligned edge shared by two adjacent nodes is interior
/// memory. All suitable starts in all banks have equal weight; there is no
/// per-bank or per-descriptor bias.
///
/// The walk is a two-pass linear sweep over the already sorted banks and the
/// union of the two sorted exclusion inventories. It performs no allocation,
/// cut sorting or quadratic rescanning: one pass counts the uniform position
/// space and the second selects the sampled rank. Because both passes use the
/// same immutable evidence, a rank selected in the first pass's count is the
/// same physical position in the second pass.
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
  randomWord: UInt64
) -> SoCPhysicalPlacement? {
  guard !memoryBanks.isEmpty, bytes > 0, isPowerOfTwo(pageSize), pageSize >= 4096,
    isPowerOfTwo(alignment), alignment >= pageSize,
    normalizedSoCSpans(memoryBanks), normalizedSoCSpans(reservations),
    normalizedSoCSpans(pinned)
  else { return nil }

  func pass(select rank: inout UInt64?) -> UInt64? {
    var total: UInt64 = 0
    var bankIndex = 0
    var reservationIndex = 0
    var pinnedIndex = 0

    func account(start: UInt64, end: UInt64) -> UInt64? {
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
      return nil
    }

    func nextExclusion() -> (span: SoCMemorySpan, pinnedList: Bool)? {
      let haveReservation = reservationIndex < reservations.count
      let havePinned = pinnedIndex < pinned.count
      if haveReservation, havePinned {
        let reservation = reservations[reservationIndex]
        let pin = pinned[pinnedIndex]
        return pin.base < reservation.base
          ? (pin, true) : (reservation, false)
      }
      if haveReservation { return (reservations[reservationIndex], false) }
      if havePinned { return (pinned[pinnedIndex], true) }
      return nil
    }

    while bankIndex < memoryBanks.count {
      let rawStart = memoryBanks[bankIndex].base
      var rawEnd = endOfSoCSpan(memoryBanks[bankIndex])
      bankIndex += 1
      // Adjacent device-tree memory nodes are one contiguous physical extent.
      // Join them before page rounding so their shared edge, aligned or not,
      // is never mistaken for the outer edge of usable memory.
      while bankIndex < memoryBanks.count && memoryBanks[bankIndex].base == rawEnd {
        rawEnd = endOfSoCSpan(memoryBanks[bankIndex])
        bankIndex += 1
      }
      guard let bankStart = alignSoCUp(rawStart, alignment: pageSize) else { return nil }
      let bankEnd = rawEnd & ~(pageSize - 1)
      if bankStart >= bankEnd { continue }

      while reservationIndex < reservations.count
        && endOfSoCSpan(reservations[reservationIndex]) <= bankStart
      { reservationIndex += 1 }
      while pinnedIndex < pinned.count && endOfSoCSpan(pinned[pinnedIndex]) <= bankStart {
        pinnedIndex += 1
      }

      var freeStart = bankStart
      sweep: while freeStart < bankEnd {
        guard let next = nextExclusion() else { break }
        let span = next.span
        if span.base >= bankEnd { break }
        let spanEnd = endOfSoCSpan(span)
        let clippedStart = max(span.base, bankStart)
        let clippedEnd = min(spanEnd, bankEnd)

        if clippedEnd <= freeStart {
          // The exclusion is wholly behind the current free cursor. It cannot
          // straddle this bank's end in that state, so consuming it is exact.
          if next.pinnedList { pinnedIndex += 1 } else { reservationIndex += 1 }
          continue
        }

        if clippedStart > freeStart,
          let selected = account(start: freeStart, end: clippedStart)
        { return selected }

        freeStart = max(freeStart, clippedEnd)
        if spanEnd > bankEnd {
          // A span reaching past this bank may also cover the next bank. Leave
          // its index in place; because it closes the rest of this bank, the
          // sweep can continue there without rescanning earlier evidence.
          freeStart = bankEnd
          break sweep
        }
        if next.pinnedList { pinnedIndex += 1 } else { reservationIndex += 1 }
      }

      if freeStart < bankEnd,
        let selected = account(start: freeStart, end: bankEnd)
      { return selected }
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

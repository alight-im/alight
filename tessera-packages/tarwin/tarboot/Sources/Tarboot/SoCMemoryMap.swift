import KCore
import TarwinBoot

/// A physical byte extent discovered by a SoC boot chain.
///
/// The value is evidence, not ownership: `writeSoCMemoryMap` validates the
/// complete inventory before emitting any Appendix A.1 descriptor.
public struct SoCMemorySpan: Equatable, Sendable {
  public var base: UInt64
  public var length: UInt64

  public init(base: UInt64, length: UInt64) {
    self.base = base
    self.length = length
  }
}

/// Expand one valid physical byte extent outward to whole units of
/// `alignment`, or refuse when the alignment is not a power of two or the
/// expanded end cannot be represented. This is the ownership form used for
/// memory handed to the kernel: no arithmetic may wrap, because wraparound
/// would turn the smallest page extent into ownership of the whole physical
/// address space.
public func soCMemorySpanRoundedOutward(
  _ span: SoCMemorySpan, alignment: UInt64
) -> SoCMemorySpan? {
  guard validExtent(span.base, length: span.length), isPowerOfTwo(alignment)
  else { return nil }
  let mask = alignment - 1
  let base = span.base & ~mask
  let end = span.base + span.length
  let roundedEnd: UInt64
  if end & mask == 0 {
    roundedEnd = end
  } else {
    guard end <= UInt64(0xffff_ffff_ffff_ffff) - mask else { return nil }
    roundedEnd = (end + mask) & ~mask
  }
  return SoCMemorySpan(base: base, length: roundedEnd - base)
}

private func spanEnd(_ span: SoCMemorySpan) -> UInt64 {
  return span.base + span.length
}

private func validSpan(_ span: SoCMemorySpan) -> Bool {
  return validExtent(span.base, length: span.length)
}

private func alignDown(_ value: UInt64, alignment: UInt64) -> UInt64 {
  return value & ~(alignment - 1)
}

private func alignUp(_ value: UInt64, alignment: UInt64) -> UInt64? {
  let mask = alignment - 1
  guard value <= UInt64(0xffff_ffff_ffff_ffff) - mask else { return nil }
  return (value + mask) & ~mask
}

private func spansIntersect(_ a: SoCMemorySpan, _ b: SoCMemorySpan) -> Bool {
  return a.base < spanEnd(b) && b.base < spanEnd(a)
}

private func spanContains(_ outer: SoCMemorySpan, _ inner: SoCMemorySpan) -> Bool {
  return inner.base >= outer.base && spanEnd(inner) <= spanEnd(outer)
}

private func beforeSpan(_ a: SoCMemorySpan, _ b: SoCMemorySpan) -> Bool {
  return a.base < b.base || (a.base == b.base && a.length < b.length)
}

private func siftSpans(_ spans: UnsafeMutableBufferPointer<SoCMemorySpan>, count: Int, root: Int) {
  var parent = root
  while true {
    let left = parent * 2 + 1
    let right = left + 1
    var largest = parent
    if left < count && beforeSpan(spans[largest], spans[left]) { largest = left }
    if right < count && beforeSpan(spans[largest], spans[right]) { largest = right }
    if largest == parent { return }
    let value = spans[parent]
    spans[parent] = spans[largest]
    spans[largest] = value
    parent = largest
  }
}

/// Sort by base and length in place, without allocating. The input count is
/// bounded by the caller-owned buffer used to discover the inventory.
private func sortSpans(_ spans: UnsafeMutableBufferPointer<SoCMemorySpan>, count: Int) {
  if count < 2 { return }
  var root = count / 2
  while root > 0 {
    root -= 1
    siftSpans(spans, count: count, root: root)
  }
  var end = count
  while end > 1 {
    end -= 1
    let value = spans[0]
    spans[0] = spans[end]
    spans[end] = value
    siftSpans(spans, count: end, root: 0)
  }
}

/// Validate sorted disjoint banks, merging adjacent banks into one extent.
/// Overlapping banks are ambiguous firmware evidence and reject the inventory.
private func normalizeBanks(_ spans: UnsafeMutableBufferPointer<SoCMemorySpan>, count: Int) -> Int? {
  sortSpans(spans, count: count)
  var out = 0
  var index = 0
  while index < count {
    let span = spans[index]
    guard validSpan(span) else { return nil }
    if out == 0 {
      spans[out] = span
      out += 1
    } else {
      let last = spans[out - 1]
      let lastEnd = spanEnd(last)
      guard span.base >= lastEnd else { return nil }
      if span.base == lastEnd {
        spans[out - 1].length = spanEnd(span) - last.base
      } else {
        spans[out] = span
        out += 1
      }
    }
    index += 1
  }
  return out
}

/// Validate sorted disjoint reservations, merging overlapping and adjacent
/// extents. Static reservations all have the same Appendix A.1 reserved type;
/// boot-set and boot-information extents are classified separately later.
private func normalizeReservations(_ spans: UnsafeMutableBufferPointer<SoCMemorySpan>, count: Int)
  -> Int?
{
  sortSpans(spans, count: count)
  var out = 0
  var index = 0
  while index < count {
    let span = spans[index]
    guard validSpan(span) else { return nil }
    if out == 0 {
      spans[out] = span
      out += 1
    } else {
      let last = spans[out - 1]
      let lastEnd = spanEnd(last)
      if span.base <= lastEnd {
        if spanEnd(span) > lastEnd { spans[out - 1].length = spanEnd(span) - last.base }
      } else {
        spans[out] = span
        out += 1
      }
    }
    index += 1
  }
  return out
}

private func validateNormalized(_ spans: UnsafeBufferPointer<SoCMemorySpan>) -> Bool {
  if spans.isEmpty { return true }
  var end: UInt64 = 0
  var first = true
  for span in spans {
    guard validSpan(span) else { return false }
    if !first { guard span.base >= end else { return false } }
    end = spanEnd(span)
    first = false
  }
  return true
}

private func firstReservationIntersecting(
  _ reservations: UnsafeBufferPointer<SoCMemorySpan>, start: UInt64
) -> Int {
  // Normalized reservations are sorted and disjoint, so their ends are
  // monotonic and one binary search locates the first candidate.
  var low = 0
  var high = reservations.count
  while low < high {
    let middle = low + (high - low) / 2
    if spanEnd(reservations[middle]) <= start { low = middle + 1 } else { high = middle }
  }
  return low
}

private func reservationIntersects(
  _ reservations: UnsafeBufferPointer<SoCMemorySpan>, start: UInt64, end: UInt64
) -> Bool {
  let index = firstReservationIntersecting(reservations, start: start)
  return index < reservations.count && reservations[index].base < end
}

private func emitSoCRegion(
  _ output: UnsafeMutableRawBufferPointer, index: Int, base: UInt64, end: UInt64,
  kind: UInt32, write: Bool
) -> Bool {
  guard base < end, index < output.count / 32 else { return false }
  if write {
    let region = PhysicalRegion(base: base, length: end - base, kind: kind, attributes: 0)
    for byte in 0..<32 { output[index * 32 + byte] = regionByte(region, offset: UInt64(byte)) }
  }
  return true
}

private func addCut(
  _ cuts: UnsafeMutableBufferPointer<UInt64>, count: inout Int, value: UInt64
) -> Bool {
  guard count < cuts.count else { return false }
  cuts[count] = value
  count += 1
  return true
}

private func siftCuts(_ cuts: UnsafeMutableBufferPointer<UInt64>, count: Int, root: Int) {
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

private func sortCuts(_ cuts: UnsafeMutableBufferPointer<UInt64>, count: Int) {
  if count < 2 { return }
  var root = count / 2
  while root > 0 {
    root -= 1
    siftCuts(cuts, count: count, root: root)
  }
  var end = count
  while end > 1 {
    end -= 1
    let value = cuts[0]
    cuts[0] = cuts[end]
    cuts[end] = value
    siftCuts(cuts, count: end, root: 0)
  }
}

private func addClippedCuts(
  _ cuts: UnsafeMutableBufferPointer<UInt64>, count: inout Int, span: SoCMemorySpan,
  bankStart: UInt64, bankEnd: UInt64
) -> Bool {
  let start = max(span.base, bankStart)
  let end = min(spanEnd(span), bankEnd)
  guard start < end else { return true }
  return addCut(cuts, count: &count, value: start) && addCut(cuts, count: &count, value: end)
}

/// Compose the Appendix A.1 physical memory map for a raw SoC payload.
///
/// `memoryBanks` is the authoritative device-tree memory inventory, sorted by
/// base and free of overlaps. Adjacent memory nodes form one contiguous
/// physical extent before page rounding. `reservations` is the normalized
/// static reserved inventory, sorted, disjoint and already expanded outward to
/// `pageSize`. The boot-set and boot-information extents are whole pinned
/// pages: their bases and lengths are `pageSize` multiples even when the
/// archive payload is shorter. The device-tree, boot-set and boot-information
/// extents must be pairwise disjoint and wholly contained in usable memory
/// after the outer edges of each contiguous bank run are rounded inward to
/// `pageSize`. The pinned boot-set and boot-
/// information extents must also be disjoint from every static reservation.
/// When `kernel` is present it is the exact whole-page randomized kernel
/// extent returned by `placeMeasuredKernelOnSoC`; it is disjoint from every
/// other reservation and is published as reserved memory, never usable RAM.
///
/// Usable fragments are rounded inward; reservations are rounded outward.
/// Bytes in a partial page at the outside of a contiguous bank run are omitted
/// rather than released, while an unaligned edge shared by adjacent nodes is
/// interior memory and remains owned.
/// `panicRecord`, when present, is the panic record region (decision
/// BO-081): whole pages inside the static reservations and disjoint from
/// every extent above, published with the type "panic record".
/// `cuts` is caller-owned scratch with capacity at least
/// `2 * (reservations.count + 3) + 2` for each memory bank, plus two when a
/// kernel extent is present and two when a panic record region is. The output is written only after a complete
/// counting pass proves that it fits.
public func writeSoCMemoryMap(
  memoryBanks: UnsafeBufferPointer<SoCMemorySpan>,
  reservations: UnsafeBufferPointer<SoCMemorySpan>,
  deviceTree: SoCMemorySpan,
  bootSet: SoCMemorySpan,
  bootInformation: SoCMemorySpan,
  pageSize: UInt64,
  kernel: SoCMemorySpan? = nil,
  panicRecord: SoCMemorySpan? = nil,
  cuts: UnsafeMutableBufferPointer<UInt64>,
  output: UnsafeMutableRawBufferPointer
) -> Int? {
  if let panicRecord {
    guard validSpan(panicRecord), alignedTo(panicRecord.base, alignment: pageSize),
      alignedTo(panicRecord.length, alignment: pageSize),
      !spansIntersect(panicRecord, bootSet), !spansIntersect(panicRecord, bootInformation),
      kernel == nil || !spansIntersect(panicRecord, kernel!),
      validateNormalized(reservations)
    else { return nil }
    var reserved = false
    for reservation in reservations where spanContains(reservation, panicRecord) { reserved = true }
    guard reserved else { return nil }
  }
  guard !memoryBanks.isEmpty, validSpan(deviceTree), validSpan(bootSet), validSpan(bootInformation),
    alignedTo(deviceTree.base, alignment: 8), isPowerOfTwo(pageSize), pageSize >= 4096,
    !spansIntersect(deviceTree, bootSet), !spansIntersect(deviceTree, bootInformation),
    !spansIntersect(bootSet, bootInformation),
    validateNormalized(memoryBanks), validateNormalized(reservations)
  else { return nil }
  if let kernel {
    guard validSpan(kernel), !spansIntersect(kernel, deviceTree),
      !spansIntersect(kernel, bootSet), !spansIntersect(kernel, bootInformation)
    else { return nil }
  }

  for reservation in reservations {
    guard alignedTo(reservation.base, alignment: pageSize),
      alignedTo(reservation.length, alignment: pageSize),
      !spansIntersect(reservation, bootSet), !spansIntersect(reservation, bootInformation),
      kernel == nil || !spansIntersect(reservation, kernel!)
    else { return nil }
  }
  guard alignedTo(bootSet.base, alignment: pageSize), alignedTo(bootSet.length, alignment: pageSize),
    alignedTo(bootInformation.base, alignment: pageSize),
    alignedTo(bootInformation.length, alignment: pageSize),
    kernel == nil
      || (alignedTo(kernel!.base, alignment: pageSize)
        && alignedTo(kernel!.length, alignment: pageSize))
  else { return nil }

  let treeBase = alignDown(deviceTree.base, alignment: pageSize)
  guard let treeEnd = alignUp(spanEnd(deviceTree), alignment: pageSize) else { return nil }
  let treeReservation = SoCMemorySpan(base: treeBase, length: treeEnd - treeBase)
  guard !spansIntersect(treeReservation, bootSet),
    !spansIntersect(treeReservation, bootInformation)
  else { return nil }
  if let kernel, spansIntersect(kernel, treeReservation) { return nil }
  if let panicRecord, spansIntersect(panicRecord, treeReservation) { return nil }

  // Validate containment against inward-rounded contiguous memory runs. The
  // loop also rejects a run whose own rounding wraps; an empty outer fragment
  // is simply omitted when another run remains usable.
  var anyUsable = false
  var usableIndex = 0
  while usableIndex < memoryBanks.count {
    let rawStart = memoryBanks[usableIndex].base
    var rawEnd = spanEnd(memoryBanks[usableIndex])
    usableIndex += 1
    while usableIndex < memoryBanks.count && memoryBanks[usableIndex].base == rawEnd {
      rawEnd = spanEnd(memoryBanks[usableIndex])
      usableIndex += 1
    }
    guard let start = alignUp(rawStart, alignment: pageSize) else { return nil }
    let end = alignDown(rawEnd, alignment: pageSize)
    if start < end { anyUsable = true }
  }
  guard anyUsable else { return nil }

  func usableBankContaining(_ span: SoCMemorySpan) -> Bool {
    var index = 0
    while index < memoryBanks.count {
      let rawStart = memoryBanks[index].base
      var rawEnd = spanEnd(memoryBanks[index])
      index += 1
      while index < memoryBanks.count && memoryBanks[index].base == rawEnd {
        rawEnd = spanEnd(memoryBanks[index])
        index += 1
      }
      guard let start = alignUp(rawStart, alignment: pageSize) else { return false }
      let end = alignDown(rawEnd, alignment: pageSize)
      if start < end && spanContains(SoCMemorySpan(base: start, length: end - start), span) {
        return true
      }
    }
    return false
  }
  guard usableBankContaining(deviceTree), usableBankContaining(bootSet),
    usableBankContaining(bootInformation),
    kernel == nil || usableBankContaining(kernel!),
    panicRecord == nil || usableBankContaining(panicRecord!)
  else { return nil }

  func pass(write: Bool) -> Int? {
    var emitted = 0
    var bankIndex = 0
    while bankIndex < memoryBanks.count {
      let rawStart = memoryBanks[bankIndex].base
      var rawEnd = spanEnd(memoryBanks[bankIndex])
      bankIndex += 1
      // Contiguous nodes are rounded as one extent. Rounding each node first
      // would drop the complementary halves of the page containing their
      // shared unaligned edge even though no hole exists there.
      while bankIndex < memoryBanks.count && memoryBanks[bankIndex].base == rawEnd {
        rawEnd = spanEnd(memoryBanks[bankIndex])
        bankIndex += 1
      }
      guard let bankStart = alignUp(rawStart, alignment: pageSize) else { return nil }
      let bankEnd = alignDown(rawEnd, alignment: pageSize)
      if bankStart >= bankEnd { continue }
      var cutCount = 0
      guard addCut(cuts, count: &cutCount, value: bankStart),
        addCut(cuts, count: &cutCount, value: bankEnd),
        addClippedCuts(
          cuts, count: &cutCount, span: treeReservation, bankStart: bankStart, bankEnd: bankEnd),
        addClippedCuts(cuts, count: &cutCount, span: bootSet, bankStart: bankStart, bankEnd: bankEnd),
        addClippedCuts(
          cuts, count: &cutCount, span: bootInformation, bankStart: bankStart, bankEnd: bankEnd),
        kernel == nil
          || addClippedCuts(cuts, count: &cutCount, span: kernel!, bankStart: bankStart, bankEnd: bankEnd),
        panicRecord == nil
          || addClippedCuts(
            cuts, count: &cutCount, span: panicRecord!, bankStart: bankStart, bankEnd: bankEnd)
      else { return nil }
      var reservationIndex = firstReservationIntersecting(reservations, start: bankStart)
      while reservationIndex < reservations.count && reservations[reservationIndex].base < bankEnd {
        guard addClippedCuts(
          cuts, count: &cutCount, span: reservations[reservationIndex],
          bankStart: bankStart, bankEnd: bankEnd)
        else { return nil }
        reservationIndex += 1
      }
      sortCuts(cuts, count: cutCount)
      var position = 0
      while position + 1 < cutCount {
        let start = cuts[position]
        var next = position + 1
        while next < cutCount && cuts[next] == start { next += 1 }
        guard next < cutCount else { break }
        let end = cuts[next]
        if start < end {
          let segment = SoCMemorySpan(base: start, length: end - start)
          var kind: UInt32 = 0
          if spanContains(bootSet, segment) {
            kind = 7
          } else if spanContains(bootInformation, segment) {
            kind = 8
          } else if panicRecord != nil && spanContains(panicRecord!, segment) {
            kind = 9
          } else if spanContains(treeReservation, segment)
            || (kernel != nil && spanContains(kernel!, segment))
            || reservationIntersects(reservations, start: start, end: end)
          {
            kind = 1
          }
          guard emitSoCRegion(output, index: emitted, base: start, end: end, kind: kind, write: write)
          else { return nil }
          emitted += 1
        }
        position = next
      }
    }
    return emitted
  }

  guard let count = pass(write: false), pass(write: true) == count else { return nil }
  return count
}

private struct FixedSoCBankSink: MemoryBankSink {
  var banks: UnsafeMutableBufferPointer<SoCMemorySpan>
  var reservations: UnsafeMutableBufferPointer<SoCMemorySpan>
  var bankCount: Int = 0
  var reservationCount: Int = 0

  mutating func bank(_ base: UInt64, length: UInt64) -> Bool {
    guard bankCount < banks.count else { return false }
    banks[bankCount] = SoCMemorySpan(base: base, length: length)
    bankCount += 1
    return true
  }

  mutating func reserve(_ base: UInt64, length: UInt64) -> Bool {
    guard reservationCount < reservations.count else { return false }
    reservations[reservationCount] = SoCMemorySpan(base: base, length: length)
    reservationCount += 1
    return true
  }
}

/// Discover and compose a raw-payload memory map from an immutable flattened
/// device tree. `banks` and `reservations` are caller-owned discovery storage;
/// their capacities bound the inventory. `deviceTreePhysicalBase` is the
/// physical address at which the verified boot chain supplied exactly
/// `tree.byteCount()` bytes. The tree is fully validated before any output is
/// written. This primitive does not authenticate or load the boot set: the
/// caller supplies the already pinned extents it will pass to later boot-set
/// authentication.
public func writeSoCMemoryMap<S: ByteSource>(
  deviceTree tree: S,
  deviceTreePhysicalBase: UInt64,
  bootSet: SoCMemorySpan,
  bootInformation: SoCMemorySpan,
  pageSize: UInt64,
  kernel: SoCMemorySpan? = nil,
  panicRecord: SoCMemorySpan? = nil,
  banks: UnsafeMutableBufferPointer<SoCMemorySpan>,
  reservations: UnsafeMutableBufferPointer<SoCMemorySpan>,
  cuts: UnsafeMutableBufferPointer<UInt64>,
  output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard tree.byteCount() > 0, tree.byteCount() <= UInt64(Int.max),
    validExtent(deviceTreePhysicalBase, length: tree.byteCount()),
    isPowerOfTwo(pageSize), pageSize >= 4096
  else { return nil }
  var sink = FixedSoCBankSink(banks: banks, reservations: reservations)
  guard stageMemoryBanks(tree, sink: &sink), sink.bankCount > 0,
    let bankCount = normalizeBanks(banks, count: sink.bankCount)
  else { return nil }
  for index in 0..<sink.reservationCount {
    let span = reservations[index]
    guard validSpan(span) else { return nil }
    let base = alignDown(span.base, alignment: pageSize)
    guard let end = alignUp(spanEnd(span), alignment: pageSize), validExtent(base, length: end - base)
    else { return nil }
    reservations[index] = SoCMemorySpan(base: base, length: end - base)
  }
  guard let reservationCount = normalizeReservations(reservations, count: sink.reservationCount)
  else { return nil }
  let bankInput = UnsafeBufferPointer(rebasing: banks[..<bankCount])
  let reservationInput = UnsafeBufferPointer(rebasing: reservations[..<reservationCount])
  return writeSoCMemoryMap(
    memoryBanks: bankInput,
    reservations: reservationInput,
    deviceTree: SoCMemorySpan(base: deviceTreePhysicalBase, length: tree.byteCount()),
    bootSet: bootSet,
    bootInformation: bootInformation,
    pageSize: pageSize,
    kernel: kernel,
    panicRecord: panicRecord,
    cuts: cuts,
    output: output)
}

/// The normalized physical inventory of a device tree: `banks` sorted and
/// merged, `reservations` sorted, merged and rounded outward to `pageSize`.
public struct SoCMemoryInventory: Equatable, Sendable {
  public let bankCount: Int
  public let reservationCount: Int
}

/// Discover the memory banks and static reservations of an immutable
/// flattened device tree into caller-owned storage, in the normalized form
/// `SoCBootMemoryLayout`, `chooseSoCPhysicalPlacement` and
/// `writeSoCMemoryMap` require. The whole tree is validated first; the
/// storage capacities bound the inventory. Nil means the tree is malformed,
/// names no memory or does not fit, and the storage contents are then
/// meaningless.
public func discoverSoCMemoryInventory<S: ByteSource>(
  deviceTree tree: S,
  pageSize: UInt64,
  banks: UnsafeMutableBufferPointer<SoCMemorySpan>,
  reservations: UnsafeMutableBufferPointer<SoCMemorySpan>
) -> SoCMemoryInventory? {
  guard tree.byteCount() > 0, isPowerOfTwo(pageSize), pageSize >= 4096 else { return nil }
  var sink = FixedSoCBankSink(banks: banks, reservations: reservations)
  guard stageMemoryBanks(tree, sink: &sink), sink.bankCount > 0,
    let bankCount = normalizeBanks(banks, count: sink.bankCount)
  else { return nil }
  for index in 0..<sink.reservationCount {
    let span = reservations[index]
    guard validSpan(span) else { return nil }
    let base = alignDown(span.base, alignment: pageSize)
    guard let end = alignUp(spanEnd(span), alignment: pageSize),
      validExtent(base, length: end - base)
    else { return nil }
    reservations[index] = SoCMemorySpan(base: base, length: end - base)
  }
  guard let reservationCount = normalizeReservations(reservations, count: sink.reservationCount)
  else { return nil }
  return SoCMemoryInventory(bankCount: bankCount, reservationCount: reservationCount)
}

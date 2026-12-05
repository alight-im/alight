import KCore
import TarwinBoot

// Exact ownership of every physical object a raw-SoC handoff names. The
// memory-map writer proves page placement; this proof runs before the first
// handoff byte is written and binds the TBIB fields to the objects the chain
// actually pinned. It is deliberately stricter than the kernel's cross-train
// admission reader: byte overlap between any two produced objects is invalid
// even when one broad reserved descriptor backs both.

private func soCHandoffSpansIntersect(_ a: SoCMemorySpan, _ b: SoCMemorySpan) -> Bool {
  a.base < b.base + b.length && b.base < a.base + a.length
}

private func addSoCHandoffObject(
  _ object: SoCMemorySpan,
  into objects: inout InlineArray<9, SoCMemorySpan>,
  count: inout Int
) -> Bool {
  guard validExtent(object.base, length: object.length), count < 9 else { return false }
  for index in 0..<count where soCHandoffSpansIntersect(object, objects[index]) {
    return false
  }
  objects[count] = object
  count += 1
  return true
}

private func soCSpanEnd(_ span: SoCMemorySpan) -> UInt64 {
  span.base + span.length
}

private func soCSpanContains(_ outer: SoCMemorySpan, _ inner: SoCMemorySpan) -> Bool {
  inner.base >= outer.base && soCSpanEnd(inner) <= soCSpanEnd(outer)
}

private func soCInwardRoundedUsableContains(
  _ object: SoCMemorySpan,
  banks: UnsafeBufferPointer<SoCMemorySpan>,
  pageSize: UInt64
) -> Bool {
  var inRun = false
  var runStart: UInt64 = 0
  var runEnd: UInt64 = 0
  let mask = pageSize - 1
  for bank in banks {
    guard bank.base <= UInt64.max - mask else { return false }
    let start = (bank.base + mask) & ~mask
    let end = soCSpanEnd(bank) & ~mask
    guard start < end else {
      if inRun, soCSpanContains(SoCMemorySpan(base: runStart, length: runEnd - runStart), object) {
        return true
      }
      inRun = false
      continue
    }
    if inRun && start == runEnd {
      runEnd = end
    } else {
      if inRun, soCSpanContains(SoCMemorySpan(base: runStart, length: runEnd - runStart), object) {
        return true
      }
      runStart = start
      runEnd = end
      inRun = true
    }
  }
  return inRun && soCSpanContains(SoCMemorySpan(base: runStart, length: runEnd - runStart), object)
}

private func soCReservationsCover(
  _ object: SoCMemorySpan,
  reservations: UnsafeBufferPointer<SoCMemorySpan>
) -> Bool {
  guard validExtent(object.base, length: object.length) else { return false }
  var position = object.base
  let end = soCSpanEnd(object)
  for reservation in reservations {
    guard validExtent(reservation.base, length: reservation.length) else { return false }
    let reservationEnd = soCSpanEnd(reservation)
    if reservationEnd <= position { continue }
    // Normalized reservations are sorted and disjoint, so a base beyond the
    // position is a hole in the cover.
    guard reservation.base <= position else { return false }
    position = reservationEnd
    if position >= end { return true }
  }
  return false
}

private func soCReservedRAMBacking(
  _ object: SoCMemorySpan,
  layout: SoCBootMemoryLayout
) -> Bool {
  validExtent(object.base, length: object.length)
    && soCInwardRoundedUsableContains(
      object, banks: layout.memoryBanks, pageSize: layout.pageSize)
    && soCReservationsCover(object, reservations: layout.reservations)
}

private func soCFramebufferBacking(
  _ object: SoCMemorySpan,
  layout: SoCBootMemoryLayout
) -> Bool {
  guard validExtent(object.base, length: object.length) else { return false }
  // A linear framebuffer may be an MMIO aperture outside RAM. Every byte that
  // does lie in a memory bank must be covered piecewise by normalized static
  // reservations; otherwise the memory map could later release part of the
  // aperture as usable memory.
  let objectEnd = soCSpanEnd(object)
  for bank in layout.memoryBanks {
    guard validExtent(bank.base, length: bank.length) else { return false }
    let low = max(object.base, bank.base)
    let high = min(objectEnd, soCSpanEnd(bank))
    guard low < high else { continue }
    let overlap = SoCMemorySpan(base: low, length: high - low)
    guard soCReservationsCover(overlap, reservations: layout.reservations) else { return false }
  }
  return true
}

/// Validate the produced raw-SoC TBIB's named physical objects before any
/// handoff output byte is written. `info` need not have its memory-map fields
/// yet; those are produced by this composition. The device tree must be the
/// loader-owned copy named by `layout`, the panic record statement must match
/// the region the map publishes, and byte-granular framebuffer, event-log,
/// ACPI and UEFI-table objects must be disjoint from every page pinned for
/// another handoff purpose. Table and log bytes must be backed by reserved
/// RAM; a framebuffer may instead lie wholly outside RAM as an MMIO aperture.
func validProducedSoCHandoffObjects(
  _ info: BootInfo,
  layout: SoCBootMemoryLayout,
  kernel: SoCMemorySpan
) -> Bool {
  guard info.deviceTree == layout.deviceTree.base,
    validExtent(layout.deviceTree.base, length: layout.deviceTree.length),
    layout.deviceTree.length >= 40,
    validExtent(kernel.base, length: kernel.length)
  else { return false }

  if let record = layout.panicRecord {
    guard info.panicRecord == 0 || info.panicRecord == record.base else { return false }
  } else if info.panicRecord != 0 { return false }

  var objects = InlineArray<9, SoCMemorySpan>(repeating: SoCMemorySpan(base: 0, length: 1))
  var count = 0
  let treeMask = layout.pageSize - 1
  let treeBase = layout.deviceTree.base & ~treeMask
  guard layout.deviceTree.base + layout.deviceTree.length <= UInt64.max - treeMask else {
    return false
  }
  let treeEnd = (layout.deviceTree.base + layout.deviceTree.length + treeMask) & ~treeMask
  let ownedTree = SoCMemorySpan(base: treeBase, length: treeEnd - treeBase)
  guard addSoCHandoffObject(layout.bootSet, into: &objects, count: &count),
    addSoCHandoffObject(layout.bootInformation, into: &objects, count: &count),
    addSoCHandoffObject(ownedTree, into: &objects, count: &count),
    addSoCHandoffObject(kernel, into: &objects, count: &count)
  else { return false }
  if let record = layout.panicRecord,
    !addSoCHandoffObject(record, into: &objects, count: &count)
  { return false }

  if info.logSize == 0 {
    guard info.logAddress == 0 else { return false }
  } else {
    let log = SoCMemorySpan(base: info.logAddress, length: info.logSize)
    guard soCReservedRAMBacking(log, layout: layout),
      addSoCHandoffObject(log, into: &objects, count: &count)
    else { return false }
  }

  if info.framebuffer == 0 {
    guard info.width == 0, info.height == 0, info.stride == 0, info.format == 0
    else { return false }
  } else {
    guard let framebuffer = describedFramebuffer(info) else { return false }
    let aperture = SoCMemorySpan(
      base: framebuffer.base, length: UInt64(framebuffer.mode.byteCount))
    guard soCFramebufferBacking(aperture, layout: layout),
      addSoCHandoffObject(aperture, into: &objects, count: &count)
    else { return false }
  }

  if info.rsdp != 0 {
    let table = SoCMemorySpan(base: info.rsdp, length: 36)
    guard alignedTo(info.rsdp, alignment: 16), soCReservedRAMBacking(table, layout: layout),
      addSoCHandoffObject(table, into: &objects, count: &count)
    else { return false }
  }
  if info.uefiTable != 0 {
    let table = SoCMemorySpan(base: info.uefiTable, length: 120)
    guard alignedTo(info.uefiTable, alignment: 8), soCReservedRAMBacking(table, layout: layout),
      addSoCHandoffObject(table, into: &objects, count: &count)
    else { return false }
  }
  return true
}

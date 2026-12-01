// §27.4 manifest matching. A probe may carry at most 64 declared maps: the
// specification bounds each map, not their count, so attachment uses this fixed
// implementation limit to keep verification itself bounded (docs/decisions.md).
public func sameProbeMap(_ a: ProbeMapShape, _ b: ProbeMapShape) -> Bool {
  return a.kind == b.kind && a.capacity == b.capacity && a.elementSize == b.elementSize
}

// The module declaration is authenticated with the image; the attachment list
// names already resolved kernel map objects. Both sides must be exactly the
// same shapes in the same order, and their combined copies must fit the map
// memory quota selected by composition.
public func probeMapsMatch(
  _ count: UInt64,
  _ declaredMap: (UInt64) -> ProbeMapShape?,
  _ attachmentMap: (UInt64) -> ProbeMapShape?,
  _ cpus: UInt64,
  _ byteQuota: UInt64
) -> Bool {
  if count > 64 || cpus == 0 || cpus > 4096 { return false }
  var total: UInt64 = 0
  var index: UInt64 = 0
  while index < count {
    guard let declared = declaredMap(index), let attachment = attachmentMap(index),
      sameProbeMap(declared, attachment), validMap(declared, cpus, byteQuota)
    else { return false }
    let copies = declared.kind == .perCpu ? cpus : UInt64(1)
    let entries = declared.capacity * copies
    if entries != 0 && declared.elementSize > (0xffff_ffff_ffff_ffff - total) / entries {
      return false
    }
    total += entries * declared.elementSize
    if total > byteQuota { return false }
    index += 1
  }
  return true
}

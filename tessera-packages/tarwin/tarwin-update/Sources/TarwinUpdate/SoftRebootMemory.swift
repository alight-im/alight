import TarwinBoot

// Tarwin §29.3 steps 2 and 3: the memory reserved for soft reboot and the
// memory map the new kernel receives. The reserved range holds, in address
// order, the trampoline page, the boot information block with its memory map
// (and, on x64, the identity translation tables), the boot set, and the new
// kernel image. Nothing here allocates; every function is linear in the
// number of map entries.

/// A range of physical memory.
public struct PhysicalExtent: Equatable, Sendable {
  public var base: UInt64
  public var length: UInt64

  public init(base: UInt64, length: UInt64) {
    self.base = base
    self.length = length
  }

  /// One past the last byte; valid only when the extent does not wrap.
  public var end: UInt64 { base &+ length }
  public var wraps: Bool { length > UInt64.max - base }

  public func contains(_ other: PhysicalExtent) -> Bool {
    !wraps && !other.wraps && other.base >= base && other.end <= end
  }

  public func overlaps(_ other: PhysicalExtent) -> Bool {
    length != 0 && other.length != 0 && !wraps && !other.wraps && base < other.end
      && other.base < end
  }
}

/// Memory map entry types of Appendix A.1.
public enum MemoryKind {
  public static var usable: UInt32 { 0 }
  public static var reserved: UInt32 { 1 }
  public static var bootSet: UInt32 { 7 }
  public static var bootInformation: UInt32 { 8 }
}

/// Where each part of a soft reboot lives inside the reserved range.
public struct SoftRebootLayout: Equatable, Sendable {
  /// The page the trampoline's code is copied to. The new kernel receives it
  /// as usable memory.
  public let trampoline: PhysicalExtent
  /// The boot information block (its first 4096 bytes), then the memory map,
  /// then `translationBytes` of translation tables.
  public let bootData: PhysicalExtent
  public let mapEntries: UInt64
  public let translation: PhysicalExtent
  public let bootSet: PhysicalExtent
  /// Where the new kernel image may be placed.
  public let kernelSpace: PhysicalExtent

  public var blockAddress: UInt64 { bootData.base }
  public var mapAddress: UInt64 { bootData.base + 4096 }

  /// Divide `reserved` for a boot set of `bootSetSize` bytes and a memory
  /// map of up to `mapEntries` entries. `pageSize` is the kernel's page size
  /// (a power of two, at least 4096); `translationPages` pages are kept for
  /// translation tables that must outlive the jump (x64). Nil when the range
  /// is misaligned or too small to leave any room for a kernel.
  public init?(
    reserved: PhysicalExtent, bootSetSize: UInt64, mapEntries: UInt64, pageSize: UInt64,
    translationPages: UInt64 = 0
  ) {
    guard pageSize >= 4096, pageSize & (pageSize - 1) == 0, !reserved.wraps,
      reserved.base != 0, reserved.base & (pageSize - 1) == 0,
      reserved.length & (pageSize - 1) == 0, bootSetSize != 0, mapEntries != 0,
      mapEntries <= 1 << 32, translationPages <= 1 << 20
    else { return nil }
    let mask = pageSize - 1
    guard bootSetSize <= UInt64.max - mask else { return nil }
    // The block is 4096 bytes whatever the page size; the map follows it
    // directly so one boot-information entry covers both. Every rounded or
    // multiplied size is checked: a composition's impossible page geometry
    // is no layout, never a trapped kernel arithmetic overflow.
    let mapPayload = 4096 + mapEntries * 32
    guard mapPayload <= UInt64.max - mask else { return nil }
    let mapBytes = (mapPayload + mask) & ~mask
    let (tables, tablesOverflow) = translationPages.multipliedReportingOverflow(by: pageSize)
    guard !tablesOverflow else { return nil }
    let set = (bootSetSize + mask) & ~mask
    let (withMap, mapOverflow) = pageSize.addingReportingOverflow(mapBytes)
    let (fixed, fixedOverflow) = withMap.addingReportingOverflow(tables)
    guard !mapOverflow, !fixedOverflow,
      fixed < reserved.length, set < reserved.length - fixed
    else { return nil }
    var at = reserved.base
    trampoline = PhysicalExtent(base: at, length: pageSize)
    at += pageSize
    bootData = PhysicalExtent(base: at, length: mapBytes + tables)
    translation = PhysicalExtent(base: at + mapBytes, length: tables)
    self.mapEntries = (mapBytes - 4096) / 32
    at += mapBytes + tables
    bootSet = PhysicalExtent(base: at, length: bootSetSize)
    at += set
    kernelSpace = PhysicalExtent(base: at, length: reserved.end - at)
  }

  /// Choose where a kernel image of `size` bytes goes. `alignment` is the
  /// image's required physical alignment (a power of two, at least 4096).
  /// `slide` picks among the aligned positions that fit, so a fresh random
  /// value gives a fresh physical base (§6.6). Nil when the image does not
  /// fit.
  public func placingKernel(size: UInt64, alignment: UInt64, slide: UInt64) -> PhysicalExtent? {
    guard size != 0, alignment >= 4096, alignment & (alignment - 1) == 0,
      kernelSpace.base <= UInt64.max - (alignment - 1)
    else { return nil }
    let first = (kernelSpace.base + alignment - 1) & ~(alignment - 1)
    guard first < kernelSpace.end, size <= kernelSpace.end - first else { return nil }
    let positions = (kernelSpace.end - first - size) / alignment + 1
    return PhysicalExtent(base: first + (slide % positions) * alignment, length: size)
  }
}

/// One change to a memory map: `extent` becomes `kind`. Every byte of the
/// extent must lie in entries whose type is in `from` (bit n set allows
/// type n).
public struct MemoryMapEdit: Sendable {
  public var extent: PhysicalExtent
  public var kind: UInt32
  public var attributes: UInt32
  public var from: UInt32

  public init(extent: PhysicalExtent, kind: UInt32, attributes: UInt32 = 0, from: UInt32) {
    self.extent = extent
    self.kind = kind
    self.attributes = attributes
    self.from = from
  }
}

private struct MapWriter {
  let output: UnsafeMutableRawBufferPointer
  var count: UInt64 = 0
  var base: UInt64 = 0
  var length: UInt64 = 0
  var tag: UInt64 = 0
  var failed = false

  mutating func flush() {
    guard length != 0 else { return }
    guard (count + 1) * 32 <= UInt64(output.count) else {
      failed = true
      return
    }
    let at = Int(count) * 32
    output.storeBytes(of: base.littleEndian, toByteOffset: at, as: UInt64.self)
    output.storeBytes(of: length.littleEndian, toByteOffset: at + 8, as: UInt64.self)
    output.storeBytes(of: tag.littleEndian, toByteOffset: at + 16, as: UInt64.self)
    output.storeBytes(of: UInt64(0), toByteOffset: at + 24, as: UInt64.self)
    count += 1
    length = 0
  }

  mutating func emit(base newBase: UInt64, length newLength: UInt64, tag newTag: UInt64) {
    guard newLength != 0 else { return }
    if length != 0 && tag == newTag && base + length == newBase {
      length += newLength
      return
    }
    flush()
    base = newBase
    length = newLength
    tag = newTag
  }
}

/// Write the memory map the new kernel receives.
///
/// `old` is the map this kernel was booted with (`count` 32-byte entries in
/// physical order). Its boot set and boot information entries describe the
/// running kernel's own handoff, which is dead once the new kernel runs, so
/// they become usable. Then `edits` are applied: sorted by address, disjoint,
/// each lying entirely in entries of a type it allows. Adjacent entries of
/// equal type and attributes are merged. Returns the number of entries
/// written to `output`, or nil (with `output` in an unspecified state) when
/// the old map is malformed, an edit does not apply or `output` is too small.
public func rewriteMemoryMap(
  old: UnsafeRawBufferPointer, count: UInt64, edits: UnsafeBufferPointer<MemoryMapEdit>,
  into output: UnsafeMutableRawBufferPointer
) -> UInt64? {
  guard count != 0, count <= UInt64(old.count / 32) else { return nil }
  var previousEnd: UInt64 = 0
  for i in edits.indices {
    let edit = edits[i]
    guard edit.extent.length != 0, !edit.extent.wraps, edit.extent.base >= previousEnd,
      edit.kind <= 10
    else { return nil }
    previousEnd = edit.extent.end
  }
  var cursor = beginMemoryMap(count, available: UInt64(old.count))
  var writer = MapWriter(output: output)
  var next = 0
  // Bytes of edits[next] already matched by earlier entries.
  var matched: UInt64 = 0
  for i in 0..<Int(count) {
    func word(_ offset: Int) -> UInt64 {
      UInt64(littleEndian: old.loadUnaligned(fromByteOffset: i * 32 + offset, as: UInt64.self))
    }
    let base = word(0)
    let length = word(8)
    var tag = word(16)
    guard acceptRegion(&cursor, base: base, length: length, typeAndAttributes: tag,
      reserved: word(24))
    else { return nil }
    var kind = UInt32(truncatingIfNeeded: tag)
    if kind == MemoryKind.bootSet || kind == MemoryKind.bootInformation {
      kind = MemoryKind.usable
      tag = 0
    }
    var at = base
    let end = base + length
    while at < end {
      guard next < edits.count, edits[next].extent.base + matched < end else {
        writer.emit(base: at, length: end - at, tag: tag)
        break
      }
      let edit = edits[next]
      let start = edit.extent.base + matched
      // An edit may not begin in a hole before this entry.
      guard start >= at else { return nil }
      writer.emit(base: at, length: start - at, tag: tag)
      guard edit.from & (UInt32(1) << kind) != 0 else { return nil }
      let stop = edit.extent.end < end ? edit.extent.end : end
      writer.emit(
        base: start, length: stop - start,
        tag: UInt64(edit.kind) | UInt64(edit.attributes) << 32)
      at = stop
      if stop == edit.extent.end {
        next += 1
        matched = 0
      } else {
        // The edit continues in the next entry, which must be contiguous.
        matched = stop - edit.extent.base
        if i + 1 < Int(count) {
          let following = UInt64(
            littleEndian: old.loadUnaligned(fromByteOffset: (i + 1) * 32, as: UInt64.self))
          guard following == end else { return nil }
        }
      }
    }
  }
  writer.flush()
  guard completeMemoryMap(cursor), next == edits.count, !writer.failed else { return nil }
  return writer.count
}

/// The edits a soft reboot makes for `layout` with the new kernel at
/// `kernel`: the boot set, the kernel image and the block with its map are
/// carved out of usable memory. Returns how many of `edits` were filled, in
/// address order.
public func softRebootMapEdits(
  layout: SoftRebootLayout, kernel: PhysicalExtent, pageSize: UInt64,
  into edits: UnsafeMutableBufferPointer<MemoryMapEdit>
) -> Int? {
  guard edits.count >= 3, pageSize >= 4096, pageSize & (pageSize - 1) == 0,
    layout.kernelSpace.contains(kernel), kernel.base & (pageSize - 1) == 0,
    kernel.length <= UInt64.max - (pageSize - 1)
  else { return nil }
  let usable = UInt32(1) << MemoryKind.usable
  let mask = pageSize - 1
  edits[0] = MemoryMapEdit(extent: layout.bootData, kind: MemoryKind.bootInformation, from: usable)
  edits[1] = MemoryMapEdit(
    extent: PhysicalExtent(base: layout.bootSet.base, length: (layout.bootSet.length + mask) & ~mask),
    kind: MemoryKind.bootSet, from: usable)
  edits[2] = MemoryMapEdit(
    extent: PhysicalExtent(base: kernel.base, length: (kernel.length + mask) & ~mask),
    kind: MemoryKind.reserved, from: usable)
  return 3
}

/// Describe the machine for the new kernel inside the reserved range:
/// write the new memory map after the block and return the handoff
/// `softReboot` turns into the boot information block.
///
/// `reserved` is the reserved range as the running kernel maps it (its
/// first byte is `layout.trampoline.base`). `oldMap` and `oldCount` are the
/// map this kernel received. `kernel` is where the new image was placed
/// (`placingKernel`), `kernelVirtual` its fresh randomized virtual base.
/// `released` is the running kernel's own image, page-aligned and outside
/// the reserved range: the new kernel receives it as usable memory, so a
/// soft reboot does not lose the old image's pages.
public func composeSoftRebootHandoff(
  reserved: UnsafeMutableRawBufferPointer, layout: SoftRebootLayout,
  oldMap: UnsafeRawBufferPointer, oldCount: UInt64, kernel: PhysicalExtent,
  released: PhysicalExtent, kernelVirtual: UInt64, pageSize: UInt64, options: UInt64, logAddress: UInt64,
  logSize: UInt64, entropy: InlineArray<8, UInt64>
) -> SoftRebootHandoff? {
  let base = layout.trampoline.base
  let whole = PhysicalExtent(base: base, length: layout.kernelSpace.end - base)
  guard UInt64(reserved.count) >= whole.length, released.length != 0, !released.wraps,
    (released.base | released.length) & (pageSize - 1) == 0, !released.overlaps(whole)
  else { return nil }
  var edits = InlineArray<4, MemoryMapEdit>(
    repeating: MemoryMapEdit(extent: PhysicalExtent(base: 0, length: 0), kind: 0, from: 0))
  let mapOffset = Int(layout.mapAddress - base)
  let mapCapacity = Int(layout.mapEntries) * 32
  let blockOffset = Int(layout.blockAddress - base)
  var span = edits.mutableSpan
  let count: UInt64? = span.withUnsafeMutableBufferPointer { buffer in
    guard var filled = softRebootMapEdits(
      layout: layout, kernel: kernel, pageSize: pageSize, into: buffer)
    else { return nil }
    // The old image lies wholly below or above the reserved range.
    let release = MemoryMapEdit(
      extent: released, kind: MemoryKind.usable, from: 1 << MemoryKind.reserved)
    if released.base < base {
      var i = filled
      while i > 0 {
        buffer[i] = buffer[i - 1]
        i -= 1
      }
      buffer[0] = release
    } else {
      buffer[filled] = release
    }
    filled += 1
    return rewriteMemoryMap(
      old: oldMap, count: oldCount,
      edits: UnsafeBufferPointer(rebasing: UnsafeBufferPointer(buffer)[0..<filled]),
      into: UnsafeMutableRawBufferPointer(
        rebasing: reserved[mapOffset..<(mapOffset + mapCapacity)]))
  }
  guard let count else { return nil }
  return SoftRebootHandoff(
    mapAddress: layout.mapAddress, mapCount: count, bootSetAddress: layout.bootSet.base,
    kernelVirtual: kernelVirtual, kernelPhysical: kernel.base, options: options,
    logAddress: logAddress, logSize: logSize, entropy: entropy,
    block: UnsafeMutableRawBufferPointer(rebasing: reserved[blockOffset..<(blockOffset + 4096)]),
    blockAddress: layout.blockAddress)
}

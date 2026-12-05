import KCore
import TarwinBoot

// The panic record region (Tarwin.md sections 6.6 and 28.4, Appendix A.1;
// decision BO-081): RAM a kernel writes its panic record to, kept where the
// next boot finds it. tarboot names the region in the memory map it hands
// over (type "panic record") and states at offset 208 of the boot
// information block whether the previous kernel left a record there.

/// What a panic record region holds, as far as a boot loader may tell.
///
/// A record's layout belongs to the train that wrote it, which need not be
/// the train of this tarboot. What every train keeps is the first byte: it
/// is written last, with this value, once the record is whole. The reader
/// (the kernel, the logger service) validates the rest by the record's own
/// version.
public func panicRecordIsCommitted(firstByte: UInt8) -> Bool {
  firstByte == 0xa5
}

/// The value of offset 208 of the boot information block for a region at
/// `base` whose first byte is `firstByte`: the region's address when the
/// previous kernel committed a record there, zero otherwise.
public func previousPanicRecordAddress(region base: UInt64, firstByte: UInt8) -> UInt64 {
  panicRecordIsCommitted(firstByte: firstByte) ? base : 0
}

/// The panic record region a SoC boot chain declares in its device tree.
public enum SoCPanicRecordDeclaration: Equatable, Sendable {
  /// The chain keeps no memory across a warm reset for Tarwin.
  case none
  /// The region: whole 4 KiB pages the chain neither uses nor clears on a
  /// warm reset.
  case region(SoCMemorySpan)
  /// The tree is damaged, declares more than one region, or declares one
  /// that is disabled, has no single `reg` entry of two address and two size
  /// cells, is empty, wraps or is not whole pages.
  case malformed
}

/// Find the panic record region of a device tree: the child of
/// `/reserved-memory` whose `compatible` list holds `tarwin,panic-record`.
///
/// Being a static reservation, the region is already kept out of usable
/// memory by `discoverSoCMemoryInventory`; this names which reservation it
/// is. The whole tree is consumed first.
public func socPanicRecordRegion<S: ByteSource>(_ tree: S) -> SoCPanicRecordDeclaration {
  var cursor = openTree(tree)
  var addressCells: UInt64 = 0, sizeCells: UInt64 = 0
  var inParent = false, inNode = false
  var nodeMatches = false, nodeEnabled = true, nodeRegions = 0
  var nodeWindow: SoCMemorySpan?
  var matched = 0
  var found: SoCMemorySpan?
  var malformed = false
  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return .malformed }
    if item.token == 1, cursor.depth == 2 {
      inParent = treeName(tree, at: item.nameAt, length: item.nameLength, "reserved-memory")
      addressCells = 0
      sizeCells = 0
    }
    if item.token == 2, cursor.depth == 1 { inParent = false }
    if item.token == 1, cursor.depth == 3, inParent {
      inNode = true
      nodeMatches = false
      nodeEnabled = true
      nodeRegions = 0
      nodeWindow = nil
    }
    if item.token == 2, cursor.depth == 2, inNode {
      inNode = false
      if nodeMatches {
        matched += 1
        if nodeEnabled, nodeRegions == 1, addressCells == 2, sizeCells == 2 {
          found = nodeWindow
        } else {
          malformed = true
        }
      }
    }
    guard item.token == 3, inParent else { continue }
    func name(_ key: StaticString) -> Bool {
      treeName(tree, at: item.nameAt, length: item.nameLength, key)
    }
    if cursor.depth == 2 {
      if name("#address-cells"), item.valueLength == 4 {
        addressCells = treeBig(tree, at: item.valueAt, bytes: 4)
      } else if name("#size-cells"), item.valueLength == 4 {
        sizeCells = treeBig(tree, at: item.valueAt, bytes: 4)
      }
    } else if cursor.depth == 3, inNode {
      if name("compatible") {
        let limit = item.valueAt + item.valueLength
        var position = item.valueAt
        while position < limit {
          var end = position
          while end < limit, tree.byteAt(end) != 0 { end += 1 }
          guard end < limit else { return .malformed }
          if treeName(tree, at: position, length: end - position, "tarwin,panic-record") {
            nodeMatches = true
          }
          position = end + 1
        }
      } else if name("status") {
        nodeEnabled =
          item.valueLength == 5 && treeName(tree, at: item.valueAt, length: 4, "okay")
          && tree.byteAt(item.valueAt + 4) == 0
      } else if name("reg") {
        nodeRegions += 1
        if item.valueLength == 16 {
          nodeWindow = SoCMemorySpan(
            base: treeBig(tree, at: item.valueAt, bytes: 8),
            length: treeBig(tree, at: item.valueAt + 8, bytes: 8))
        } else {
          nodeRegions += 1
        }
      }
    }
  }
  if matched == 0 { return .none }
  guard matched == 1, !malformed, let region = found, region.length > 0,
    (region.base | region.length) & 4095 == 0, validExtent(region.base, length: region.length)
  else { return .malformed }
  return .region(region)
}

/// The size of the panic record region tarboot keeps on a UEFI machine: the
/// most a panic record may be (section 28.4 rule 2).
public let uefiPanicRecordBytes: UInt64 = 1 << 20

/// EFI_VARIABLE_NON_VOLATILE (1) | EFI_VARIABLE_BOOTSERVICE_ACCESS (2),
/// exactly. The region's address must survive a reset for the next boot
/// loader to read, and must be unreachable after boot services end.
let uefiPanicRecordVariableAttributes: UInt32 = 3

/// The address a UEFI machine's panic record variable remembers, from one
/// `GetVariable` result: nil unless the variable is exactly eight bytes,
/// non-volatile and reachable only while boot services run (so nothing after
/// firmware exit can have moved it), and names a page at or above the first
/// MiB. The lower bound is part of the variable's provenance: the fresh-region
/// placement below never chooses the first MiB, so a remembered address there
/// cannot be one tarboot previously handed to a kernel.
public func rememberedPanicRecordBase(
  status: UInt, attributes: UInt32, size: UInt, value: UInt64
) -> UInt64? {
  guard status == 0, attributes == uefiPanicRecordVariableAttributes, size == 8,
    value >= UInt64(1) << 20, value & 4095 == 0,
    validExtent(value, length: uefiPanicRecordBytes)
  else { return nil }
  return value
}

/// Where a UEFI machine with no usable remembered region puts a new one: the
/// start of the largest extent of free ordinary RAM, taken above the first
/// MiB. Firmware allocates from the top of memory down, so the bottom of the
/// largest free extent is the address likeliest to be free again at the next
/// boot. Nil when no free extent holds the region.
public func freshPanicRecordBase(_ regions: UnsafeBufferPointer<FirmwareRegion>) -> UInt64? {
  var best: UInt64?
  var bestLength: UInt64 = 0
  for region in regions {
    guard region.type == 7, region.ordinaryWritableRAM,
      validExtent(region.base, length: region.length)
    else { continue }
    let end = region.base + region.length
    let start = region.base < 1 << 20 ? UInt64(1 << 20) : (region.base + 4095) & ~UInt64(4095)
    guard start < end, end - start >= uefiPanicRecordBytes, end - start > bestLength
    else { continue }
    best = start
    bestLength = end - start
  }
  return best
}

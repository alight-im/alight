// §28.5 memory-region evidence for the remote stub. The protocol's memory
// map tells the debugger which addresses exist and what kind of memory backs
// them, so a boot-failure diagnosis does not spend serial round trips probing
// holes and does not plant a software break instruction in memory the machine
// cannot patch. Regions are composition facts in ascending order; the stub
// derives the protocol's canonical XML from them rather than trusting bytes
// a composition encoded itself.

/// What backs one region of the machine's addressable memory.
public enum DebugMemoryType: UInt8, Sendable {
  /// Ordinary read/write memory the debugger may patch.
  case ram = 1
  /// Read-only memory; a debugger must use hardware breakpoints inside it.
  case rom = 2
  /// Read-only memory written in blocks; hardware breakpoints inside it.
  case flash = 3

  /// The protocol's ASCII type attribute.
  func emitXmlName(_ byte: (UInt8) -> Void) {
    switch self {
    case .ram:
      byte(114); byte(97); byte(109)  // ram
    case .rom:
      byte(114); byte(111); byte(109)  // rom
    case .flash:
      byte(102); byte(108); byte(97); byte(115); byte(104)  // flash
    }
  }
}

/// A region list is evidence only when every index below the count names a
/// region of positive length whose end does not wrap the address space and
/// which neither overlaps nor precedes the region before it. Contiguous
/// regions are distinct evidence and remain so. Anything else is no memory
/// map at all: a partial or contradictory map silently misattributes the
/// memory a boot-failure diagnosis reads.
public func validDebugMemoryMap(
  regionCount: UInt64,
  region: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)?
) -> Bool {
  var previousLastByte: UInt64 = 0
  var index: UInt64 = 0
  while index < regionCount {
    guard let span = region(index), span.length != 0,
      span.length - 1 <= 0xffff_ffff_ffff_ffff - span.start
    else { return false }
    if index != 0 && span.start <= previousLastByte { return false }
    previousLastByte = span.start + (span.length - 1)
    index += 1
  }
  return true
}

/// Whether the composition's memory-map evidence forbids patching the byte
/// range `[address, address + length)`. True only when a valid memory map
/// exists and some byte of the range lies outside every `ram` region — in a
/// hole, or in `rom` or `flash` memory a byte write cannot patch — or the
/// range itself wraps the address space. False when there is no valid map:
/// without region evidence the stub holds no opinion and the memory
/// accessors remain the machine's own answer. A zero length is never
/// forbidden. This gate exists so a mutation the map already proves
/// impossible is refused before one byte of the machine changes, rather
/// than after a prefix of it was written.
public func debugMemoryMapForbidsPatch(
  regionCount: UInt64,
  region: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)?,
  address: UInt64, length: UInt64
) -> Bool {
  guard length != 0, regionCount != 0,
    validDebugMemoryMap(regionCount: regionCount, region: region)
  else { return false }
  guard length - 1 <= 0xffff_ffff_ffff_ffff - address else { return true }
  let end = address + length  // exclusive, cannot wrap now
  var cursor = address
  var index: UInt64 = 0
  while index < regionCount {
    guard let span = region(index) else { return true }
    let spanEnd = span.start + span.length  // validation proved no wrap
    if spanEnd <= cursor {
      index += 1
      continue
    }
    if span.start >= end { break }
    // The region overlaps the uncovered remainder [cursor, end). It helps
    // only when it is patchable memory beginning at or before the cursor;
    // anything else is a hole or memory a byte write cannot change.
    if span.type != .ram || span.start > cursor { return true }
    cursor = spanEnd
    if cursor >= end { return false }
    index += 1
  }
  return true
}

/// Whether the composition's memory-map evidence proves every byte of the
/// range `[address, address + length)` is flash memory. True only when a
/// valid memory map exists, the range is nonzero and does not wrap the
/// address space, and contiguous `flash` regions cover the whole range —
/// abutting flash regions are one continuous flash extent because a block
/// operation does not care which region record named its bytes. False for
/// any hole, `ram` or `rom` byte inside the range and whenever no valid
/// map exists at all: the flash commands mutate memory in blocks a byte
/// write cannot undo, so they run only where the composition's own region
/// evidence already proves the operation's exact backing.
public func debugMemoryMapContainsOnlyFlash(
  regionCount: UInt64,
  region: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)?,
  address: UInt64, length: UInt64
) -> Bool {
  guard length != 0, regionCount != 0,
    validDebugMemoryMap(regionCount: regionCount, region: region),
    length - 1 <= 0xffff_ffff_ffff_ffff - address
  else { return false }
  let end = address + length  // exclusive, cannot wrap now
  var cursor = address
  var index: UInt64 = 0
  while index < regionCount {
    guard let span = region(index) else { return false }
    let spanEnd = span.start + span.length  // validation proved no wrap
    if spanEnd <= cursor {
      index += 1
      continue
    }
    if span.start >= end { break }
    // The region overlaps the uncovered remainder [cursor, end). It covers
    // it only when it is flash beginning at or before the cursor; anything
    // else is a hole or memory the block operations do not back.
    if span.type != .flash || span.start > cursor { return false }
    cursor = spanEnd
    if cursor >= end { return true }
    index += 1
  }
  return false
}

func emitDebugXmlAscii(_ text: StaticString, _ byte: (UInt8) -> Void) {
  var index = 0
  while index < text.utf8CodeUnitCount {
    byte(text.utf8Start[index])
    index += 1
  }
}

/// Canonical lowercase hexadecimal with the protocol's `0x` prefix and no
/// leading zeros, so the byte stream is one exact function of the regions.
func emitDebugXmlHex(_ value: UInt64, _ byte: (UInt8) -> Void) {
  byte(48); byte(120)  // 0x
  var shift: UInt64 = 60
  var started = false
  while true {
    let nibble = value >> shift & 15
    if nibble != 0 || started || shift == 0 {
      byte(digit(nibble))
      started = true
    }
    if shift == 0 { break }
    shift -= 4
  }
}

/// Emit the whole canonical memory-map document for validated regions. The
/// form is fixed: no whitespace inside the document, one element per region
/// in the composition's ascending order, the document type declaration the
/// protocol names.
func walkDebugMemoryMapXml(
  regionCount: UInt64,
  region: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)?,
  _ byte: (UInt8) -> Void
) {
  let head: StaticString =
    """
    <?xml version="1.0"?><!DOCTYPE memory-map PUBLIC "+//IDN gnu.org//DTD GDB Memory Map V1.0//EN" "http://sourceware.org/gdb/gdb-memory-map.dtd"><memory-map>
    """
  let elementHead: StaticString = "<memory type=\""
  let elementStart: StaticString = "\" start=\""
  let elementLength: StaticString = "\" length=\""
  let elementEnd: StaticString = "\"/>"
  emitDebugXmlAscii(head, byte)
  var index: UInt64 = 0
  while index < regionCount {
    guard let span = region(index) else { return }
    emitDebugXmlAscii(elementHead, byte)
    span.type.emitXmlName(byte)
    emitDebugXmlAscii(elementStart, byte)
    emitDebugXmlHex(span.start, byte)
    emitDebugXmlAscii(elementLength, byte)
    emitDebugXmlHex(span.length, byte)
    emitDebugXmlAscii(elementEnd, byte)
    index += 1
  }
  emitDebugXmlAscii("</memory-map>", byte)
}

/// Bytes of the canonical document for a valid region list, or nil when the
/// list is no evidence. Zero regions are no memory map: nothing is
/// advertised and the document does not exist.
public func debugMemoryMapXmlBytes(
  regionCount: UInt64,
  region: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)?
) -> UInt64? {
  guard regionCount != 0, validDebugMemoryMap(regionCount: regionCount, region: region) else {
    return nil
  }
  var count: UInt64 = 0
  walkDebugMemoryMapXml(regionCount: regionCount, region: region) { _ in count &+= 1 }
  return count
}

/// Reply to LLDB's `qMemoryRegionInfo` probe from the same validated region
/// evidence as the GDB memory map. A valid region reports its whole bounds.
/// A hole reports the requested address and the distance to the next valid
/// region, or to the end of the 64-bit address space; without a validated
/// map the stub has no region evidence and the caller emits the unsupported
/// empty reply. The map records backing type, not execution permission, so
/// valid regions use the protocol's defined `rwx` fallback for a stub that
/// cannot determine exact permissions rather than inventing an execute bit.
func replyMemoryRegionInfo(
  _ address: UInt64,
  regionCount: UInt64,
  region: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)?,
  _ send: (UInt8) -> Void
) -> Bool {
  guard regionCount != 0, validDebugMemoryMap(regionCount: regionCount, region: region)
  else { return false }

  var containing: (start: UInt64, length: UInt64)? = nil
  var holeEnd: UInt64? = nil
  var index: UInt64 = 0
  while index < regionCount {
    guard let span = region(index) else { return false }
    let lastByte = span.start + (span.length - 1)
    if address >= span.start && address <= lastByte {
      containing = (span.start, span.length)
      break
    }
    if span.start > address {
      holeEnd = span.start
      break
    }
    index += 1
  }

  // In a hole the answer's start is the asked address, matching the
  // protocol's example: the size is the distance to the next valid region.
  // After the last region the hole reaches the end of the address space.
  // That size is representable here because a valid nonempty map after
  // address zero would have been the next region instead.
  let holeSize = holeEnd.map { $0 - address } ?? (UInt64.max &- address &+ 1)
  guard containing != nil || holeSize != 0 else { return false }

  var out = Reply()
  send(36)
  replyAscii(&out, "start:", send)
  if let containing {
    replyHexNumber(&out, containing.start, send)
    replyAscii(&out, ";size:", send)
    replyHexNumber(&out, containing.length, send)
    replyAscii(&out, ";permissions:rwx;", send)
  } else {
    replyHexNumber(&out, address, send)
    replyAscii(&out, ";size:", send)
    replyHexNumber(&out, holeSize, send)
    out.byte(59, send)  // ;
  }
  out.finish(send)
  return true
}

/// Reply to `qXfer:memory-map:read`. As with the target description, every
/// byte of the bounded chunk is produced into fixed scratch before the frame
/// starts, so an accessor failure can never become a torn partial packet.
/// The document is regenerated deterministically for each chunk request; the
/// machine is stopped while it is read, so the region evidence cannot change
/// inside one transfer.
func replyMemoryMapXml(
  _ offset: UInt64, _ requested: UInt64,
  regionCount: UInt64,
  region: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)?,
  _ send: (UInt8) -> Void
) -> Bool {
  guard let total = debugMemoryMapXmlBytes(regionCount: regionCount, region: region),
    requested != 0
  else { return false }
  if offset >= total {
    var out = Reply()
    send(36)
    out.byte(108, send)  // l, empty final chunk
    out.finish(send)
    return true
  }
  let available = total - offset
  let count = min(min(requested, available), UInt64(256))
  var chunk = InlineArray<256, UInt8>(repeating: 0)
  var position: UInt64 = 0
  var kept: UInt64 = 0
  walkDebugMemoryMapXml(regionCount: regionCount, region: region) { byte in
    if position >= offset && kept < count {
      chunk[Int(kept)] = byte
      kept += 1
    }
    position &+= 1
  }
  if kept != count { return false }
  var out = Reply()
  send(36)
  out.byte(count < available ? 109 : 108, send)  // m more, l last
  var index: UInt64 = 0
  while index < count {
    replyEscapedByte(&out, chunk[Int(index)], send)
    index += 1
  }
  out.finish(send)
  return true
}

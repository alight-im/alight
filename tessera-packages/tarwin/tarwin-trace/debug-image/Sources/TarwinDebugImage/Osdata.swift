// §28.5 operating-system information transfer for the remote stub. The GDB
// remote protocol's `qXfer:osdata:read` object is how a debugger asks which
// operating-system inventories exist. The stopped machine's exact inventory
// is its processors. Process, file, socket, module and other hosted-object
// inventories remain unsupported unless a composition can supply exact
// evidence for them; absence of evidence is never rewritten as an empty
// operating-system inventory.

/// The operating-system inventories this bare-machine target can prove.
enum DebugOsdataKind: UInt8, Sendable {
  /// The inventory of inventories. An empty annex is the protocol's spelling
  /// for this discovery document.
  case types = 1
  /// The machine's processors, numbered in the machine's zero-based order.
  case cpus = 2
}

/// Whether the packet bytes in `[start, end)` exactly spell `text`.
func debugOsdataAnnexEquals(
  _ get: (UInt64) -> UInt8, _ start: UInt64, _ end: UInt64, _ text: StaticString
) -> Bool {
  guard end >= start, end - start == UInt64(text.utf8CodeUnitCount) else { return false }
  var index: UInt64 = 0
  while index < end - start {
    if get(start + index) != text.utf8Start[Int(index)] { return false }
    index += 1
  }
  return true
}

/// Decode one osdata annex. The empty annex is the discovery document, as it
/// is in the protocol's operating-system information mechanism. Names are
/// exact lowercase object identifiers; capitalization and whitespace are not
/// alternate spellings.
func debugOsdataKind(
  _ get: (UInt64) -> UInt8, _ start: UInt64, _ end: UInt64
) -> DebugOsdataKind? {
  if start == end || debugOsdataAnnexEquals(get, start, end, "types") { return .types }
  if debugOsdataAnnexEquals(get, start, end, "cpus") { return .cpus }
  return nil
}

/// Emit one fixed XML column whose value is decimal machine evidence. The
/// names and values emitted here are ASCII-only by construction, so no XML
/// escaping decision exists.
func emitDebugOsdataDecimalColumn(
  _ name: StaticString, _ value: UInt64, _ byte: (UInt8) -> Void
) {
  emitDebugXmlAscii("<column name=\"", byte)
  emitDebugXmlAscii(name, byte)
  emitDebugXmlAscii("\">", byte)
  emitDebugJsonDecimal(value, byte)
  emitDebugXmlAscii("</column>", byte)
}

/// Emit one row of the inventory-discovery document. Column order is fixed
/// so two reads of the same machine are byte identical.
func emitDebugOsdataTypeItem(
  _ type: StaticString, _ description: StaticString, _ title: StaticString,
  _ byte: (UInt8) -> Void
) {
  emitDebugXmlAscii("<item><column name=\"Type\">", byte)
  emitDebugXmlAscii(type, byte)
  emitDebugXmlAscii("</column><column name=\"Description\">", byte)
  emitDebugXmlAscii(description, byte)
  emitDebugXmlAscii("</column><column name=\"Title\">", byte)
  emitDebugXmlAscii(title, byte)
  emitDebugXmlAscii("</column></item>", byte)
}

/// Emit the canonical XML document for one supported operating-system
/// inventory. Documents omit insignificant whitespace. The processor list is
/// the machine's exact zero-based processor numbering; it deliberately does
/// not copy the remote protocol's plus-one thread spelling into operating
/// system evidence. No process item list is emitted: process inventory is a
/// hosted-object relation this composition does not have evidence to answer.
func walkDebugOsdataXml(
  _ kind: DebugOsdataKind, threadCount: UInt64, _ byte: (UInt8) -> Void
) {
  guard validDebugThreadList(threadCount: threadCount) else { return }
  emitDebugXmlAscii("<?xml version=\"1.0\"?><osdata type=\"", byte)
  switch kind {
  case .types:
    emitDebugXmlAscii("types\">", byte)
    emitDebugOsdataTypeItem(
      "cpus", "Listing of all cpus/cores on the system", "CPUs", byte)
  case .cpus:
    emitDebugXmlAscii("cpus\">", byte)
    var processor: UInt64 = 0
    while processor < threadCount {
      emitDebugXmlAscii("<item>", byte)
      emitDebugOsdataDecimalColumn("processor", processor, byte)
      emitDebugXmlAscii("</item>", byte)
      processor += 1
    }
  }
  emitDebugXmlAscii("</osdata>", byte)
}

/// Decimal digit count of one processor number. The validated machine bound
/// keeps this tiny, but the loop is overflow safe for every UInt64 spelling.
func debugOsdataDecimalDigitCount(_ value: UInt64) -> UInt64 {
  var digits: UInt64 = 1
  var boundary: UInt64 = 10
  while value >= boundary {
    digits += 1
    guard boundary <= UInt64.max / 10 else { break }
    boundary *= 10
  }
  return digits
}

/// Bytes of one canonical processor item before it is emitted. Keeping the
/// size calculation structural lets a chunk skip whole items without asking
/// the XML emitter to spell bytes outside the requested window.
func debugOsdataCpuItemBytes(_ processor: UInt64) -> UInt64 {
  let prefix: StaticString = "<item><column name=\"processor\">"
  let suffix: StaticString = "</column></item>"
  return UInt64(prefix.utf8CodeUnitCount) + debugOsdataDecimalDigitCount(processor)
    + UInt64(suffix.utf8CodeUnitCount)
}

/// Bytes of the canonical document, or nil when the machine's processor
/// inventory is outside the debug composition's validated contract. Discovery
/// is suppressed for such contradictory composition evidence because the only
/// inventory it could name is the processor inventory that cannot be proved.
/// The CPU inventory is counted structurally; transferring a large processor
/// inventory must not multiply the whole document's byte cost by its chunk
/// count merely to learn a length the fixed XML spelling already determines.
func debugOsdataXmlBytes(_ kind: DebugOsdataKind, threadCount: UInt64) -> UInt64? {
  guard validDebugThreadList(threadCount: threadCount) else { return nil }
  if kind == .cpus {
    let header: StaticString = "<?xml version=\"1.0\"?><osdata type=\"cpus\">"
    let footer: StaticString = "</osdata>"
    // Validated processor numbers never exceed 4,095, so their decimal widths
    // form exactly four contiguous blocks: 0...9, 10...99, 100...999 and
    // 1000...4095. Counting those blocks is the same fixed-point arithmetic
    // as walking every item, without making every transfer chunk pay for a
    // complete document walk.
    let fixedItemBytes = debugOsdataCpuItemBytes(0) - 1
    let oneDigit = min(threadCount, 10)
    let twoDigits = threadCount > 10 ? min(threadCount - 10, 90) : 0
    let threeDigits = threadCount > 100 ? min(threadCount - 100, 900) : 0
    let fourDigits = threadCount > 1_000 ? min(threadCount - 1_000, 3_096) : 0
    return UInt64(header.utf8CodeUnitCount) + UInt64(footer.utf8CodeUnitCount)
      + fixedItemBytes * threadCount + oneDigit + 2 * twoDigits + 3 * threeDigits
      + 4 * fourDigits
  }
  var count: UInt64 = 0
  walkDebugOsdataXml(kind, threadCount: threadCount) { _ in count &+= 1 }
  return count
}

/// Emit the intersection of one fixed XML string with the requested document
/// window. `put` indexes into chunk storage, not the document.
func emitDebugOsdataStaticChunk(
  _ text: StaticString, documentStart: UInt64, offset: UInt64, end: UInt64,
  _ put: (UInt64, UInt8) -> Void
) {
  let length = UInt64(text.utf8CodeUnitCount)
  let documentEnd = documentStart + length
  var position = max(documentStart, offset)
  let last = min(documentEnd, end)
  while position < last {
    put(position - offset, text.utf8Start[Int(position - documentStart)])
    position += 1
  }
}

/// Emit the intersection of one decimal processor number with the requested
/// document window and return its digit count. The digits are formed once in
/// fixed storage rather than by re-emitting the complete XML item.
func emitDebugOsdataDecimalChunk(
  _ value: UInt64, documentStart: UInt64, offset: UInt64, end: UInt64,
  _ put: (UInt64, UInt8) -> Void
) -> UInt64 {
  let digits = debugOsdataDecimalDigitCount(value)
  var storage = InlineArray<20, UInt8>(repeating: 0)
  var remaining = value
  var index = digits
  while index != 0 {
    index -= 1
    storage[Int(index)] = 48 + UInt8(remaining % 10)
    remaining /= 10
  }
  let documentEnd = documentStart + digits
  var position = max(documentStart, offset)
  let last = min(documentEnd, end)
  while position < last {
    put(position - offset, storage[Int(position - documentStart)])
    position += 1
  }
  return digits
}

/// Emit the intersection of one processor item with the requested document
/// window and return the item's exact byte count.
func emitDebugOsdataCpuItemChunk(
  _ processor: UInt64, documentStart: UInt64, offset: UInt64, end: UInt64,
  _ put: (UInt64, UInt8) -> Void
) -> UInt64 {
  let prefix: StaticString = "<item><column name=\"processor\">"
  let suffix: StaticString = "</column></item>"
  let prefixBytes = UInt64(prefix.utf8CodeUnitCount)
  emitDebugOsdataStaticChunk(
    prefix, documentStart: documentStart, offset: offset, end: end, put)
  let digits = emitDebugOsdataDecimalChunk(
    processor, documentStart: documentStart + prefixBytes, offset: offset, end: end, put)
  emitDebugOsdataStaticChunk(
    suffix, documentStart: documentStart + prefixBytes + digits,
    offset: offset, end: end, put)
  return prefixBytes + digits + UInt64(suffix.utf8CodeUnitCount)
}

/// Locate the first processor item intersecting `offset` using the document's
/// four decimal-width blocks. Items in one block have one byte length, so
/// whole blocks and whole items are skipped by division rather than walked.
func debugOsdataCpuFirstIntersectingItem(
  threadCount: UInt64, offset: UInt64, itemBytesStart: UInt64
) -> (processor: UInt64, position: UInt64) {
  let fixedItemBytes = debugOsdataCpuItemBytes(0) - 1
  var processor: UInt64 = 0
  var position = itemBytesStart
  var digits: UInt64 = 1
  while processor < threadCount {
    let blockLimit: UInt64 = digits == 1 ? 10 : digits == 2 ? 100 : digits == 3 ? 1_000 : 4_096
    let end = min(threadCount, blockLimit)
    let count = end - processor
    let bytes = fixedItemBytes + digits
    if offset <= position { return (processor, position) }
    let distance = offset - position
    let blockBytes = count * bytes
    if distance < blockBytes {
      let skip = distance / bytes
      return (processor + skip, position + skip * bytes)
    }
    position += blockBytes
    processor = end
    digits += 1
  }
  return (processor, position)
}

/// Fill exactly `count` bytes of one CPU-inventory chunk. Items wholly before
/// `offset` are skipped by their structural byte count; only header, footer
/// or item bytes intersecting the chunk are spelled. The final nonzero audit
/// is exact because this canonical XML has no NUL byte: it catches a hole in
/// the structural emitter before any framed partial evidence is published.
func fillDebugOsdataCpuChunk(
  threadCount: UInt64, total: UInt64, offset: UInt64, count: UInt64,
  chunk: inout InlineArray<256, UInt8>
) -> Bool {
  // `total` is the caller's already validated structural document length.
  // Recomputing it here would double the cost this direct chunker exists to
  // remove; the nonzero audit below still proves the requested window filled.
  guard validDebugThreadList(threadCount: threadCount), count <= 256, total != 0
  else { return false }
  let end = offset + count
  let header: StaticString = "<?xml version=\"1.0\"?><osdata type=\"cpus\">"
  let footer: StaticString = "</osdata>"
  let headerBytes = UInt64(header.utf8CodeUnitCount)
  let footerBytes = UInt64(footer.utf8CodeUnitCount)
  emitDebugOsdataStaticChunk(
    header, documentStart: 0, offset: offset, end: end
  ) { chunk[Int($0)] = $1 }

  let item = debugOsdataCpuFirstIntersectingItem(
    threadCount: threadCount, offset: offset, itemBytesStart: headerBytes)
  var itemStart = item.position
  var processor = item.processor
  while processor < threadCount && itemStart < end {
    itemStart += emitDebugOsdataCpuItemChunk(
      processor, documentStart: itemStart, offset: offset, end: end
    ) { chunk[Int($0)] = $1 }
    processor += 1
  }
  emitDebugOsdataStaticChunk(
    footer, documentStart: total - footerBytes, offset: offset, end: end
  ) { chunk[Int($0)] = $1 }

  var index: UInt64 = 0
  while index < count {
    guard chunk[Int(index)] != 0 else { return false }
    index += 1
  }
  return true
}

/// Reply to `qXfer:osdata:read` with one bounded chunk. Chunk bytes are
/// generated deterministically into fixed scratch before framing, exactly
/// like the target, memory-map and thread-list transfers. The CPU inventory
/// uses its fixed XML structure to skip items wholly before the window rather
/// than spelling the whole document once per chunk. No osdata document is
/// paged by mutable operating system state: processors are stopped while the
/// document is read.
func replyOsdataXml(
  _ kind: DebugOsdataKind, _ offset: UInt64, _ requested: UInt64,
  threadCount: UInt64, _ send: (UInt8) -> Void
) -> Bool {
  guard let total = debugOsdataXmlBytes(kind, threadCount: threadCount), requested != 0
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
  if kind == .cpus {
    guard fillDebugOsdataCpuChunk(
      threadCount: threadCount, total: total, offset: offset, count: count, chunk: &chunk)
    else { return false }
  } else {
    var position: UInt64 = 0
    var kept: UInt64 = 0
    walkDebugOsdataXml(kind, threadCount: threadCount) { byte in
      if position >= offset && kept < count {
        chunk[Int(kept)] = byte
        kept += 1
      }
      position &+= 1
    }
    if kept != count { return false }
  }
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

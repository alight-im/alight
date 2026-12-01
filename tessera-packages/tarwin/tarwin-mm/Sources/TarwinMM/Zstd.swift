import KCore

// Zstandard single-segment frames used by the background compactor. The
// encoder emits only normative zstd block forms: raw blocks when entropy
// coding cannot help, RLE blocks for uniform input, and compressed blocks
// whose literals are raw and whose sequence tables are single-symbol RLE
// tables. A greedy parse gives each compressed block one sequence: literals
// since the prior match, then that match. Independent matches therefore remain
// compressed instead of being hidden behind one block-long literal run. This
// is intentionally level-1-like: bounded, allocation-free and quick, but a
// real compressed zstd representation rather than a private wire format.
private func zstdWrite<D: ByteBuffer>(_ output: inout D, at: UInt64, value: UInt8) -> Bool {
  guard at < output.byteCount() else { return false }
  output.putByte(at, value: value)
  return true
}

private func zstdBlockHeader(last: Bool, type: UInt64, size: UInt64) -> UInt32 {
  UInt32((size << 3) | (type << 1) | (last ? 1 : 0))
}

private func putBlockHeader<D: ByteBuffer>(
  _ output: inout D, at: UInt64, header: UInt32
) -> Bool {
  zstdWrite(&output, at: at, value: UInt8(header & 255))
    && zstdWrite(&output, at: at + 1, value: UInt8((header >> 8) & 255))
    && zstdWrite(&output, at: at + 2, value: UInt8((header >> 16) & 255))
}

private func frameHeaderSize(_ size: UInt64) -> UInt64 {
  if size < 256 { return 2 }
  if size <= 65791 { return 3 }
  if size <= 0xffff_ffff { return 5 }
  return 9
}

private func putFrameHeader<D: ByteBuffer>(_ output: inout D, size: UInt64) -> UInt64? {
  guard zstdWrite(&output, at: 0, value: 0x28), zstdWrite(&output, at: 1, value: 0xb5),
    zstdWrite(&output, at: 2, value: 0x2f), zstdWrite(&output, at: 3, value: 0xfd)
  else { return nil }
  if size < 256 {
    guard zstdWrite(&output, at: 4, value: 0x20), zstdWrite(&output, at: 5, value: UInt8(size))
    else { return nil }
    return 6
  }
  if size <= 65791 {
    let encoded = size - 256
    guard zstdWrite(&output, at: 4, value: 0x60),
      zstdWrite(&output, at: 5, value: UInt8(encoded & 255)),
      zstdWrite(&output, at: 6, value: UInt8(encoded >> 8))
    else { return nil }
    return 7
  }
  if size <= 0xffff_ffff {
    guard zstdWrite(&output, at: 4, value: 0xa0) else { return nil }
    for i in 0..<4 {
      guard zstdWrite(&output, at: 5 + UInt64(i), value: UInt8((size >> (8 * i)) & 255)) else {
        return nil
      }
    }
    return 9
  }
  guard zstdWrite(&output, at: 4, value: 0xe0) else { return nil }
  for i in 0..<8 {
    guard zstdWrite(&output, at: 5 + UInt64(i), value: UInt8((size >> (8 * i)) & 255)) else {
      return nil
    }
  }
  return 13
}

private func uniform<S: ByteSource>(_ input: S, base: UInt64, count: UInt64) -> UInt8? {
  guard count != 0 else { return nil }
  let first = input.byteAt(base)
  var i: UInt64 = 1
  while i < count {
    if input.byteAt(base + i) != first { return nil }
    i += 1
  }
  return first
}

private func zstdWord<S: ByteSource>(_ input: S, at: UInt64) -> UInt32 {
  UInt32(input.byteAt(at)) | (UInt32(input.byteAt(at + 1)) << 8)
    | (UInt32(input.byteAt(at + 2)) << 16) | (UInt32(input.byteAt(at + 3)) << 24)
}

/// Literals-length baselines and additional-bit counts from RFC 8878 table 16.
private func literalsLengthParts(_ code: UInt64) -> (base: UInt64, bits: UInt64)? {
  if code <= 15 { return (code, 0) }
  guard code <= 35 else { return nil }
  switch code {
  case 16: return (16, 1)
  case 17: return (18, 1)
  case 18: return (20, 1)
  case 19: return (22, 1)
  case 20: return (24, 2)
  case 21: return (28, 2)
  case 22: return (32, 3)
  case 23: return (40, 3)
  case 24: return (48, 4)
  case 25: return (64, 6)
  case 26: return (128, 7)
  case 27: return (256, 8)
  case 28: return (512, 9)
  case 29: return (1024, 10)
  case 30: return (2048, 11)
  case 31: return (4096, 12)
  case 32: return (8192, 13)
  case 33: return (16384, 14)
  case 34: return (32768, 15)
  default: return (65536, 16)
  }
}

/// Match-length baselines and additional-bit counts from RFC 8878 table 17.
private func matchLengthParts(_ code: UInt64) -> (base: UInt64, bits: UInt64)? {
  if code <= 31 { return (code + 3, 0) }
  guard code <= 52 else { return nil }
  switch code {
  case 32: return (35, 1)
  case 33: return (37, 1)
  case 34: return (39, 1)
  case 35: return (41, 1)
  case 36: return (43, 2)
  case 37: return (47, 2)
  case 38: return (51, 3)
  case 39: return (59, 3)
  case 40: return (67, 4)
  case 41: return (83, 4)
  case 42: return (99, 5)
  case 43: return (131, 7)
  case 44: return (259, 8)
  case 45: return (515, 9)
  case 46: return (1027, 10)
  case 47: return (2051, 11)
  case 48: return (4099, 12)
  case 49: return (8195, 13)
  case 50: return (16387, 14)
  case 51: return (32771, 15)
  default: return (65539, 16)
  }
}

private func literalsLengthCode(_ length: UInt64) -> (code: UInt64, bits: UInt64, extra: UInt64)? {
  if length < 16 { return (length, 0, 0) }
  var code: UInt64 = 16
  while code <= 35 {
    guard let part = literalsLengthParts(code) else { return nil }
    let limit = part.base + ((UInt64(1) << part.bits) - 1)
    if length >= part.base && length <= limit { return (code, part.bits, length - part.base) }
    code += 1
  }
  return nil
}

private func matchLengthCode(_ length: UInt64) -> (code: UInt64, bits: UInt64, extra: UInt64)? {
  if length >= 3 && length <= 34 { return (length - 3, 0, 0) }
  var code: UInt64 = 32
  while code <= 52 {
    guard let part = matchLengthParts(code) else { return nil }
    let limit = part.base + ((UInt64(1) << part.bits) - 1)
    if length >= part.base && length <= limit { return (code, part.bits, length - part.base) }
    code += 1
  }
  return nil
}

private func offsetCode(_ offset: UInt64) -> (code: UInt64, bits: UInt64, extra: UInt64)? {
  guard offset != 0, offset <= 0xffff_ffff else { return nil }
  let value = offset + 3
  var code: UInt64 = 0
  while (UInt64(1) << (code + 1)) - 1 < value { code += 1 }
  guard code <= 31 else { return nil }
  return (code, code, value - (UInt64(1) << code))
}

private struct ZstdMatch {
  var start: UInt64 = 0
  var length: UInt64 = 0
  var offset: UInt64 = 0
}


private func rawLiteralsHeaderSize(_ size: UInt64) -> UInt64 {
  if size <= 31 { return 1 }
  if size <= 4095 { return 2 }
  return 3
}

private func putRawLiteralsHeader<D: ByteBuffer>(
  _ output: inout D, at: UInt64, size: UInt64
) -> UInt64? {
  if size <= 31 {
    guard zstdWrite(&output, at: at, value: UInt8(size << 3)) else { return nil }
    return 1
  }
  if size <= 4095 {
    guard zstdWrite(&output, at: at, value: UInt8(0x04 | ((size & 0x0f) << 4))),
      zstdWrite(&output, at: at + 1, value: UInt8(size >> 4))
    else { return nil }
    return 2
  }
  guard size <= 0x000f_ffff,
    zstdWrite(&output, at: at, value: UInt8(0x0c | ((size & 0x0f) << 4))),
    zstdWrite(&output, at: at + 1, value: UInt8((size >> 4) & 255)),
    zstdWrite(&output, at: at + 2, value: UInt8((size >> 12) & 255))
  else { return nil }
  return 3
}

/// Append a little-endian bit value in the compressor's forward direction.
/// Bytes are filled from their low bit upward. The decoder reads the finished
/// byte string backward, so sequence additional bits are emitted in reverse
/// consumption order (literals length, match length, then offset).
private func zstdAppendBits<D: ByteBuffer>(
  _ output: inout D, base: UInt64, bitPosition: inout UInt64, value: UInt64, bits: UInt64
) -> Bool {
  var shift: UInt64 = 0
  while shift < bits {
    let byteIndex = bitPosition / 8
    let bitIndex = bitPosition % 8
    if bitIndex == 0 {
      guard zstdWrite(&output, at: base + byteIndex, value: 0) else { return false }
    }
    if ((value >> shift) & 1) != 0 {
      let at = base + byteIndex
      guard at < output.byteCount() else { return false }
      output.putByte(at, value: output.byteAt(at) | UInt8(1 << bitIndex))
    }
    bitPosition += 1
    shift += 1
  }
  return true
}

private func emitRawBlock<S: ByteSource, D: ByteBuffer>(
  _ input: S, base: UInt64, count: UInt64, output: inout D, cursor: inout UInt64, last: Bool
) -> Bool {
  guard output.byteCount() - cursor >= 3 + count,
    putBlockHeader(
      &output, at: cursor, header: zstdBlockHeader(last: last, type: 0, size: count))
  else { return false }
  cursor += 3
  var i: UInt64 = 0
  while i < count {
    guard zstdWrite(&output, at: cursor, value: input.byteAt(base + i)) else { return false }
    cursor += 1
    i += 1
  }
  return true
}

private func emitCompressedBlock<S: ByteSource, D: ByteBuffer>(
  _ input: S, base: UInt64, count: UInt64, match: ZstdMatch,
  output: inout D, cursor: inout UInt64, last: Bool
) -> Bool {
  let literalCount = count - match.length
  guard let literals = literalsLengthCode(match.start),
    let matches = matchLengthCode(match.length),
    let offsets = offsetCode(match.offset)
  else { return false }
  let bitCount = literals.bits + matches.bits + offsets.bits
  let bitstreamBytes = (bitCount + 1 + 7) / 8
  let contentBytes = rawLiteralsHeaderSize(literalCount) + literalCount + 5 + bitstreamBytes
  guard contentBytes < count, contentBytes <= 131072,
    output.byteCount() - cursor >= 3 + contentBytes,
    putBlockHeader(
      &output, at: cursor, header: zstdBlockHeader(last: last, type: 2, size: contentBytes))
  else { return false }
  cursor += 3
  guard let literalHeader = putRawLiteralsHeader(&output, at: cursor, size: literalCount)
  else { return false }
  cursor += literalHeader

  // Literals are grouped. The first `match.start` bytes are consumed before
  // the match; bytes after the matched range remain in the literals section
  // and are appended after sequence execution, exactly as RFC 8878 requires.
  var i: UInt64 = 0
  while i < match.start {
    guard zstdWrite(&output, at: cursor + i, value: input.byteAt(base + i)) else { return false }
    i += 1
  }
  var trailing = match.start + match.length
  var trailingIndex: UInt64 = 0
  while trailing < count {
    guard zstdWrite(
      &output, at: cursor + match.start + trailingIndex, value: input.byteAt(base + trailing))
    else { return false }
    trailing += 1
    trailingIndex += 1
  }
  cursor += literalCount

  // One sequence, with all three tables in RLE mode (modes byte 0x54). The
  // following three bytes are the literals-length, offset and match-length
  // symbols in that order.
  guard zstdWrite(&output, at: cursor, value: 1),
    zstdWrite(&output, at: cursor + 1, value: 0x54),
    zstdWrite(&output, at: cursor + 2, value: UInt8(literals.code)),
    zstdWrite(&output, at: cursor + 3, value: UInt8(offsets.code)),
    zstdWrite(&output, at: cursor + 4, value: UInt8(matches.code))
  else { return false }
  cursor += 5
  var bitPosition: UInt64 = 0
  guard zstdAppendBits(
    &output, base: cursor, bitPosition: &bitPosition, value: literals.extra, bits: literals.bits),
    zstdAppendBits(
      &output, base: cursor, bitPosition: &bitPosition, value: matches.extra, bits: matches.bits),
    zstdAppendBits(
      &output, base: cursor, bitPosition: &bitPosition, value: offsets.extra, bits: offsets.bits),
    zstdAppendBits(&output, base: cursor, bitPosition: &bitPosition, value: 1, bits: 1),
    bitPosition == bitCount + 1
  else { return false }
  cursor += bitstreamBytes
  return true
}

/// Compress input as one zstd single-segment frame. The function is bounded
/// and allocation-free; output capacity failure discards the unpublished frame.
public func zstdLevel1Compress<S: ByteSource, D: ByteBuffer, H: MatchTable>(
  _ input: S, output: inout D, table: inout H
) -> BlockSize {
  let size = input.byteCount()
  let header = frameHeaderSize(size) + 4
  guard size <= 0xffff_ffff_ffff, output.byteCount() >= header + 3 else { return noBlock() }
  guard var cursor = putFrameHeader(&output, size: size) else { return noBlock() }
  if size == 0 {
    guard putBlockHeader(&output, at: cursor, header: zstdBlockHeader(last: true, type: 0, size: 0))
    else { return noBlock() }
    return BlockSize(ok: true, count: cursor + 3)
  }
  // The 16-bit table is enough for every compressed-memory frame Tarwin
  // publishes (one base page plus tags). Such frames use a greedy level-1
  // parse: independent matches become separate compressed blocks, while
  // uncompressed literals stay in raw blocks. Larger inputs still use correct
  // raw/RLE zstd blocks rather than risking position truncation.
  if size <= 65535 {
    if let repeated = uniform(input, base: 0, count: size) {
      guard output.byteCount() - cursor >= 4,
        putBlockHeader(
          &output, at: cursor, header: zstdBlockHeader(last: true, type: 1, size: size))
      else { return noBlock() }
      cursor += 3
      guard zstdWrite(&output, at: cursor, value: repeated) else { return noBlock() }
      return BlockSize(ok: true, count: cursor + 1)
    }
    table.clear()
    var anchor: UInt64 = 0
    var p: UInt64 = 0
    while p + 8 <= size {
      let word = zstdWord(input, at: p)
      let bucket = UInt16(((word &* 2_654_435_761) >> 20) & 4095)
      let saved = UInt64(table.previous(bucket))
      table.record(bucket, positionPlusOne: UInt16(p + 1))
      if saved != 0 && saved <= p {
        let source = saved - 1
        if zstdWord(input, at: source) == word {
          var matched: UInt64 = 4
          while p + matched < size
            && input.byteAt(source + matched) == input.byteAt(p + matched)
          {
            matched += 1
          }
          // Matches shorter than 16 bytes rarely repay the sequence-table and
          // bitstream overhead in this intentionally quick parse. Positive
          // match bytes advance the scanner, keeping worst-case work linear.
          if matched >= 16 {
            let literals = p - anchor
            let count = literals + matched
            let match = ZstdMatch(start: literals, length: matched, offset: p - source)
            if !emitCompressedBlock(
              input, base: anchor, count: count, match: match, output: &output, cursor: &cursor,
              last: false)
              && !emitRawBlock(
                input, base: anchor, count: count, output: &output, cursor: &cursor, last: false)
            {
              return noBlock()
            }
            p += matched
            anchor = p
            continue
          }
        }
      }
      p += 1
    }
    // Every frame ends with a raw literals block. When the last match reaches
    // the end this is a valid zero-length final block; keeping one uniform
    // epilogue avoids speculatively marking a compressed block last.
    guard emitRawBlock(
      input, base: anchor, count: size - anchor, output: &output, cursor: &cursor, last: true)
    else { return noBlock() }
    return BlockSize(ok: true, count: cursor)
  }

  var position: UInt64 = 0
  while position < size {
    let count = min(UInt64(131072), size - position)
    let last = position + count == size
    if let repeated = uniform(input, base: position, count: count) {
      guard output.byteCount() - cursor >= 4,
        putBlockHeader(
          &output, at: cursor, header: zstdBlockHeader(last: last, type: 1, size: count))
      else { return noBlock() }
      cursor += 3
      guard zstdWrite(&output, at: cursor, value: repeated) else { return noBlock() }
      cursor += 1
    } else {
      guard emitRawBlock(input, base: position, count: count, output: &output, cursor: &cursor, last: last)
      else { return noBlock() }
    }
    position += count
  }
  return BlockSize(ok: true, count: cursor)
}

private struct BackwardBits<S: ByteSource> {
  let input: S
  let base: UInt64
  var bitIndex: Int

  init?(input: S, base: UInt64, count: UInt64) {
    guard count != 0 else { return nil }
    let last = input.byteAt(base + count - 1)
    guard last != 0 else { return nil }
    var top = 7
    while top > 0 && ((last >> UInt8(top)) & 1) == 0 { top -= 1 }
    bitIndex = Int((count - 1) * 8 + UInt64(top)) - 1
    self.input = input
    self.base = base
  }

  mutating func read(_ bits: UInt64) -> UInt64? {
    if bits == 0 { return 0 }
    guard bitIndex + 1 >= Int(bits) else { return nil }
    var value: UInt64 = 0
    var remaining = bits
    while remaining != 0 {
      let byte = input.byteAt(base + UInt64(bitIndex / 8))
      let bit = (byte >> UInt8(bitIndex % 8)) & 1
      value = (value << 1) | UInt64(bit)
      bitIndex -= 1
      remaining -= 1
    }
    return value
  }

  var exhausted: Bool { bitIndex < 0 }
}

private func rawLiteralsHeader<S: ByteSource>(
  _ input: S, at: UInt64, end: UInt64
) -> (size: UInt64, bytes: UInt64)? {
  guard at < end else { return nil }
  let first = input.byteAt(at)
  guard first & 3 == 0 else { return nil }
  let format = (first >> 2) & 3
  if format == 0 || format == 2 { return (UInt64(first >> 3), 1) }
  if format == 1 {
    guard end - at >= 2 else { return nil }
    return (UInt64(first >> 4) | (UInt64(input.byteAt(at + 1)) << 4), 2)
  }
  guard end - at >= 3 else { return nil }
  return (
    UInt64(first >> 4) | (UInt64(input.byteAt(at + 1)) << 4)
      | (UInt64(input.byteAt(at + 2)) << 12), 3
  )
}

/// Decode one compressed block using the restricted but normative form emitted
/// above: raw literals and RLE sequence tables. `written` is the absolute
/// frame output position, allowing matches in this block to reach into earlier
/// blocks as the zstd window permits.
private func decodeCompressedBlock<S: ByteSource, D: ByteBuffer>(
  _ input: S, pos: inout UInt64, stored: UInt64, count: UInt64,
  output: inout D, written: inout UInt64, logical: UInt64
) -> Bool {
  let end = pos + count
  guard end <= stored, let literalsHeader = rawLiteralsHeader(input, at: pos, end: end)
  else { return false }
  let literalBase = pos + literalsHeader.bytes
  guard literalBase + literalsHeader.size <= end else { return false }
  var sequencePos = literalBase + literalsHeader.size
  guard sequencePos < end else { return false }

  let firstSequenceByte = input.byteAt(sequencePos)
  var sequenceCount: UInt64 = 0
  sequencePos += 1
  if firstSequenceByte == 0 { return false }
  if firstSequenceByte < 128 {
    sequenceCount = UInt64(firstSequenceByte)
  } else if firstSequenceByte < 255 {
    guard end - sequencePos >= 1 else { return false }
    sequenceCount = (UInt64(firstSequenceByte - 128) << 8) | UInt64(input.byteAt(sequencePos))
    sequencePos += 1
  } else {
    guard end - sequencePos >= 2 else { return false }
    sequenceCount = (UInt64(input.byteAt(sequencePos)) | (UInt64(input.byteAt(sequencePos + 1)) << 8))
      + 0x7f00
    sequencePos += 2
  }
  guard end - sequencePos >= 4, input.byteAt(sequencePos) == 0x54 else { return false }
  let literalsCode = UInt64(input.byteAt(sequencePos + 1))
  let offsetsSymbol = UInt64(input.byteAt(sequencePos + 2))
  let matchesCode = UInt64(input.byteAt(sequencePos + 3))
  sequencePos += 4
  guard let literalParts = literalsLengthParts(literalsCode),
    let matchParts = matchLengthParts(matchesCode), offsetsSymbol <= 31,
    sequencePos < end,
    var bits = BackwardBits(input: input, base: sequencePos, count: end - sequencePos)
  else { return false }

  let target = min(UInt64(131072), logical - written)
  var blockWritten: UInt64 = 0
  var literalsRead: UInt64 = 0
  var sequence: UInt64 = 0
  while sequence < sequenceCount {
    guard let offsetExtra = bits.read(offsetsSymbol),
      let matchExtra = bits.read(matchParts.bits),
      let literalsExtra = bits.read(literalParts.bits)
    else { return false }
    let offsetValue = (UInt64(1) << offsetsSymbol) + offsetExtra
    guard offsetValue > 3 else { return false }
    let offset = offsetValue - 3
    let matchLength = matchParts.base + matchExtra
    let literalsLength = literalParts.base + literalsExtra
    guard literalsLength <= literalsHeader.size - literalsRead,
      literalsLength <= target - blockWritten
    else { return false }
    for i in 0..<literalsLength {
      output.putByte(
        written + blockWritten + i, value: input.byteAt(literalBase + literalsRead + i))
    }
    literalsRead += literalsLength
    blockWritten += literalsLength
    guard matchLength <= target - blockWritten, offset != 0,
      offset <= written + blockWritten
    else { return false }
    for i in 0..<matchLength {
      output.putByte(
        written + blockWritten + i,
        value: output.byteAt(written + blockWritten + i - offset))
    }
    blockWritten += matchLength
    sequence += 1
  }
  guard bits.exhausted else { return false }
  let trailing = literalsHeader.size - literalsRead
  guard trailing <= target - blockWritten else { return false }
  for i in 0..<trailing {
    output.putByte(written + blockWritten + i, value: input.byteAt(literalBase + literalsRead + i))
  }
  blockWritten += trailing
  guard blockWritten <= target else { return false }
  written += blockWritten
  pos = end
  return true
}

/// Decode the raw/RLE/compressed single-segment zstd frames produced above.
/// `logical` is authenticated object metadata, not attacker-controlled frame
/// content. Compressed-tree literals, FSE tables, repeat offsets, dictionaries
/// and checksums are outside the kernel encoder's published subset and are
/// rejected rather than guessed.
public func zstdDecompress<S: ByteSource, D: ByteBuffer>(
  _ input: S, stored: UInt64, output: inout D, logical: UInt64
) -> Bool {
  guard stored >= 9, stored <= input.byteCount(), logical <= output.byteCount(),
    input.byteAt(0) == 0x28, input.byteAt(1) == 0xb5,
    input.byteAt(2) == 0x2f, input.byteAt(3) == 0xfd
  else { return false }
  let descriptor = input.byteAt(4)
  if descriptor & 0x08 != 0 || descriptor & 0x04 != 0 || descriptor & 0x03 != 0
    || descriptor & 0x20 == 0
  {
    return false
  }
  let flag = UInt64(descriptor >> 6)
  let fieldBytes: UInt64
  switch flag {
  case 0: fieldBytes = 1
  case 1: fieldBytes = 2
  case 2: fieldBytes = 4
  default: fieldBytes = 8
  }
  guard stored >= 5 + fieldBytes + 3 else { return false }
  var contentSize: UInt64 = 0
  for i in 0..<fieldBytes {
    contentSize |= UInt64(input.byteAt(5 + i)) << (8 * i)
  }
  if fieldBytes == 2 { contentSize += 256 }
  guard contentSize == logical else { return false }
  var pos = 5 + fieldBytes
  var written: UInt64 = 0
  while true {
    guard stored - pos >= 3 else { return false }
    let header = UInt64(input.byteAt(pos)) | (UInt64(input.byteAt(pos + 1)) << 8)
      | (UInt64(input.byteAt(pos + 2)) << 16)
    pos += 3
    let last = header & 1 != 0
    let type = (header >> 1) & 3
    let count = header >> 3
    guard count <= 131072 else { return false }
    let target = min(UInt64(131072), logical - written)
    if type == 0 {
      guard count <= target, count <= stored - pos, count <= logical - written else { return false }
      for i in 0..<count {
        output.putByte(written + i, value: input.byteAt(pos + i))
      }
      pos += count
      written += count
    } else if type == 1 {
      guard count <= target, count != 0, stored - pos >= 1, count <= logical - written
      else { return false }
      let value = input.byteAt(pos)
      pos += 1
      for i in 0..<count { output.putByte(written + i, value: value) }
      written += count
    } else if type == 2 {
      guard decodeCompressedBlock(
        input, pos: &pos, stored: stored, count: count, output: &output, written: &written,
        logical: logical)
      else { return false }
    } else {
      return false
    }
    if last {
      return pos == stored && written == logical
    }
  }
}

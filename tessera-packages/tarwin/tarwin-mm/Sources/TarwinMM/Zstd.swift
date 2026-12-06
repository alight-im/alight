import KCore

// Zstandard single-segment frames used by the background compactor. The
// encoder emits only normative zstd block forms: RLE blocks for uniform
// input, raw blocks when entropy coding cannot help, and compressed blocks
// whose literals are Huffman coded (one tree per frame, later blocks reuse
// it) and whose sequences use repeat offsets and, per block and per table,
// the cheapest of the predefined, single-symbol or transmitted FSE
// distributions. A greedy hash-table
// parse runs twice: once to count the literals the Huffman code must cover,
// then again to emit blocks of at most `zstdBlockSequences` sequences, so the
// sequence store is a small fixed array rather than storage proportional to
// the page. Bounded, allocation-free, and a real zstd representation that
// the reference decoder reads, not a private wire format.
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

private func offsetValueCode(_ value: UInt64) -> (code: UInt64, bits: UInt64, extra: UInt64)? {
  guard value != 0, value <= 0xffff_ffff else { return nil }
  var code: UInt64 = 0
  while (UInt64(1) << (code + 1)) - 1 < value { code += 1 }
  guard code <= 31 else { return nil }
  return (code, code, value - (UInt64(1) << code))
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


let zstdBlockSequences = 128

/// Caller-owned working storage of the zstd encoder, never copied: the
/// frame's literal histogram and Huffman code, the repeat-offset history the
/// decoder will hold, the pending block's sequences as (literals, match
/// length, offset) triples, and the block's sequence tables. Keeping it out
/// of the encoder's stack frames bounds kernel stack use (section 8.3); one
/// instance serves one compression at a time.
public struct ZstdWorkspace: ~Copyable {
  var huffman = ZstdHuffmanCode()
  var histogram = InlineArray<256, UInt16>(repeating: 0)
  var sequences = InlineArray<384, UInt16>(repeating: 0)
  var offsetValues = InlineArray<128, UInt32>(repeating: 0)
  var count = 0
  var treeSent = false
  var repeat0: UInt64 = 1
  var repeat1: UInt64 = 4
  var repeat2: UInt64 = 8
  var scratch = ZstdHuffmanScratch()
  var literalTable = ZstdFSEEncoder()
  var offsetTable = ZstdFSEEncoder()
  var matchTable = ZstdFSEEncoder()
  var literalCodes = InlineArray<53, UInt16>(repeating: 0)
  var matchCodes = InlineArray<53, UInt16>(repeating: 0)
  var offsetCodes = InlineArray<53, UInt16>(repeating: 0)
  var dynamic = ZstdDistribution()

  public init() {}

  /// Start a new frame.
  mutating func reset() {
    for i in 0..<256 { histogram[i] = 0 }
    count = 0
    treeSent = false
    repeat0 = 1
    repeat1 = 4
    repeat2 = 8
  }
}

/// Choose and emit one sequence table: single-symbol, predefined, or a
/// transmitted distribution, whichever codes this block's symbols in the
/// fewest bits. Returns the two-bit mode, or nil when output is full.
@inline(never)
private func zstdChooseTable<D: ByteBuffer>(
  _ histogram: borrowing InlineArray<53, UInt16>, limit: Int, count: Int,
  predefined: borrowing ZstdDistribution, table: inout ZstdFSEEncoder,
  dynamic: inout ZstdDistribution, scratch: inout ZstdTreeBytes,
  output: inout D, cursor: inout UInt64
) -> UInt8? {
  var only = -1
  var distinct = 0
  for symbol in 0..<limit where histogram[symbol] != 0 {
    only = symbol
    distinct += 1
  }
  if distinct == 1 && count > 2 {
    guard zstdWrite(&output, at: cursor, value: UInt8(only)) else { return nil }
    cursor += 1
    table.buildSingle()
    return 1
  }
  if zstdNormalize(histogram, limit: limit, total: count, into: &dynamic),
    let dynamicCost = zstdCodingCost(histogram, limit: limit, with: dynamic),
    let predefinedCost = zstdCodingCost(histogram, limit: limit, with: predefined)
  {
    var writer = ZstdForwardBits(cursor: 0)
    if zstdWriteDistribution(dynamic, output: &scratch, writer: &writer),
      dynamicCost + Int(writer.cursor) * 8 * 256 < predefinedCost, table.build(dynamic)
    {
      for i in 0..<writer.cursor {
        guard zstdWrite(&output, at: cursor + i, value: scratch.bytes[Int(i)]) else { return nil }
      }
      cursor += writer.cursor
      return 2
    }
  }
  guard table.build(predefined) else { return nil }
  return 0
}

/// Encode `count` literals of the pending block as one Huffman stream, after
/// skipping the block's last `skip` literals. Literals are visited last to
/// first, which is the order the backward-read stream needs.
@inline(never)
private func zstdHuffmanStream<S: ByteSource, D: ByteBuffer>(
  _ input: S, _ encoder: inout ZstdWorkspace, blockEnd: UInt64, tail: UInt64,
  skip: UInt64, count: UInt64, output: inout D, cursor: inout UInt64
) -> Bool {
  var writer = ZstdForwardBits(cursor: cursor)
  var run = encoder.count
  var start = blockEnd - tail
  var length = tail
  var toSkip = skip
  var toEmit = count
  while toEmit != 0 {
    if toSkip >= length {
      toSkip -= length
    } else {
      var index = length - toSkip
      toSkip = 0
      while index != 0 && toEmit != 0 {
        index -= 1
        let symbol = Int(input.byteAt(start + index))
        writer.add(
          &output, UInt64(encoder.huffman.codes[symbol]), UInt64(encoder.huffman.lengths[symbol]))
        toEmit -= 1
      }
    }
    if toEmit == 0 { break }
    guard run != 0 else { return false }
    run -= 1
    length = UInt64(encoder.sequences[run * 3])
    start -= UInt64(encoder.sequences[run * 3 + 1]) + length
  }
  guard writer.close(&output) else { return false }
  cursor = writer.cursor
  return true
}

/// Huffman literals section for the pending block, or false when it does not
/// fit or is not smaller than the raw literals.
@inline(never)
private func zstdHuffmanLiterals<S: ByteSource, D: ByteBuffer>(
  _ input: S, _ encoder: inout ZstdWorkspace, blockEnd: UInt64, tail: UInt64,
  literals: UInt64, output: inout D, cursor: inout UInt64
) -> Bool {
  guard encoder.huffman.usable, literals >= 8, literals <= 0x3ffff else { return false }
  let headerBytes: UInt64 = literals <= 1023 ? 3 : (literals <= 16383 ? 4 : 5)
  let start = cursor
  var at = cursor + headerBytes
  if !encoder.treeSent {
    for i in 0..<encoder.huffman.treeBytes {
      guard zstdWrite(&output, at: at, value: encoder.huffman.tree[i]) else { return false }
      at += 1
    }
  }
  if headerBytes == 3 {
    guard zstdHuffmanStream(
      input, &encoder, blockEnd: blockEnd, tail: tail, skip: 0, count: literals,
      output: &output, cursor: &at)
    else { return false }
  } else {
    let quarter = (literals + 3) / 4
    let jump = at
    at += 6
    for stream in 0..<4 {
      let first = UInt64(stream) * quarter
      let end = stream == 3 ? literals : first + quarter
      let before = at
      guard zstdHuffmanStream(
        input, &encoder, blockEnd: blockEnd, tail: tail, skip: literals - end,
        count: end - first, output: &output, cursor: &at)
      else { return false }
      let bytes = at - before
      if stream < 3 {
        guard bytes <= 65535,
          zstdWrite(&output, at: jump + UInt64(stream) * 2, value: UInt8(bytes & 255)),
          zstdWrite(&output, at: jump + UInt64(stream) * 2 + 1, value: UInt8(bytes >> 8))
        else { return false }
      }
    }
  }
  let compressed = at - start - headerBytes
  guard compressed < literals else { return false }
  let sizeBits: UInt64 = headerBytes == 3 ? 10 : (headerBytes == 4 ? 14 : 18)
  let format: UInt64 = headerBytes == 3 ? 0 : (headerBytes == 4 ? 2 : 3)
  let header = (encoder.treeSent ? UInt64(3) : UInt64(2)) | (format << 2) | (literals << 4)
    | (compressed << (4 + sizeBits))
  for i in 0..<headerBytes {
    guard zstdWrite(&output, at: start + i, value: UInt8((header >> (8 * i)) & 255)) else {
      return false
    }
  }
  cursor = at
  return true
}

@inline(never)
private func zstdRawLiterals<S: ByteSource, D: ByteBuffer>(
  _ input: S, _ encoder: inout ZstdWorkspace, blockBase: UInt64, tail: UInt64,
  literals: UInt64, output: inout D, cursor: inout UInt64
) -> Bool {
  guard let header = putRawLiteralsHeader(&output, at: cursor, size: literals),
    output.byteCount() - cursor >= header + literals
  else { return false }
  cursor += header
  var position = blockBase
  for index in 0...encoder.count {
    let length = index == encoder.count ? tail : UInt64(encoder.sequences[index * 3])
    for i in 0..<length { output.putByte(cursor + i, value: input.byteAt(position + i)) }
    cursor += length
    position += length
    if index < encoder.count { position += UInt64(encoder.sequences[index * 3 + 1]) }
  }
  return true
}

@inline(never)
private func zstdSequences<D: ByteBuffer>(
  _ encoder: inout ZstdWorkspace, output: inout D, cursor: inout UInt64
) -> Bool {
  let count = encoder.count
  if count < 128 {
    guard zstdWrite(&output, at: cursor, value: UInt8(count)) else { return false }
    cursor += 1
  } else {
    guard zstdWrite(&output, at: cursor, value: UInt8((count >> 8) + 128)),
      zstdWrite(&output, at: cursor + 1, value: UInt8(count & 255))
    else { return false }
    cursor += 2
  }
  if count == 0 { return true }

  // Forward pass: turn offsets into offset values against the repeat-offset
  // history exactly as the decoder will replay it, and count the codes.
  for i in 0..<53 {
    encoder.literalCodes[i] = 0
    encoder.matchCodes[i] = 0
    encoder.offsetCodes[i] = 0
  }
  for index in 0..<count {
    let literals = UInt64(encoder.sequences[index * 3])
    let offset = UInt64(encoder.sequences[index * 3 + 2])
    var value = offset + 3
    if literals != 0 {
      if offset == encoder.repeat0 {
        value = 1
      } else if offset == encoder.repeat1 {
        value = 2
      } else if offset == encoder.repeat2 {
        value = 3
      }
    } else if offset == encoder.repeat1 {
      value = 1
    } else if offset == encoder.repeat2 {
      value = 2
    } else if offset == encoder.repeat0 - 1 {
      value = 3
    }
    let slot = value > 3 ? 3 : Int(value) - (literals != 0 ? 1 : 0)
    if slot >= 2 { encoder.repeat2 = encoder.repeat1 }
    if slot >= 1 { encoder.repeat1 = encoder.repeat0 }
    encoder.repeat0 = offset
    encoder.offsetValues[index] = UInt32(value)
    guard let literal = literalsLengthCode(literals),
      let match = matchLengthCode(UInt64(encoder.sequences[index * 3 + 1])),
      let coded = offsetValueCode(value), coded.code <= 28
    else { return false }
    encoder.literalCodes[Int(literal.code)] += 1
    encoder.matchCodes[Int(match.code)] += 1
    encoder.offsetCodes[Int(coded.code)] += 1
  }

  let modes = cursor
  cursor += 1
  guard
    let literalMode = zstdChooseTable(
      encoder.literalCodes, limit: 36, count: count, predefined: zstdPredefinedLiteralLengths(),
      table: &encoder.literalTable, dynamic: &encoder.dynamic, scratch: &encoder.scratch.tree,
      output: &output, cursor: &cursor),
    let offsetMode = zstdChooseTable(
      encoder.offsetCodes, limit: 29, count: count, predefined: zstdPredefinedOffsets(),
      table: &encoder.offsetTable, dynamic: &encoder.dynamic, scratch: &encoder.scratch.tree,
      output: &output, cursor: &cursor),
    let matchMode = zstdChooseTable(
      encoder.matchCodes, limit: 53, count: count, predefined: zstdPredefinedMatchLengths(),
      table: &encoder.matchTable, dynamic: &encoder.dynamic, scratch: &encoder.scratch.tree,
      output: &output, cursor: &cursor),
    zstdWrite(
      &output, at: modes, value: (literalMode << 6) | (offsetMode << 4) | (matchMode << 2))
  else { return false }

  var writer = ZstdForwardBits(cursor: cursor)
  var literalState: UInt64 = 0
  var matchState: UInt64 = 0
  var offsetState: UInt64 = 0
  var index = count
  while index != 0 {
    index -= 1
    guard let literal = literalsLengthCode(UInt64(encoder.sequences[index * 3])),
      let match = matchLengthCode(UInt64(encoder.sequences[index * 3 + 1])),
      let offset = offsetValueCode(UInt64(encoder.offsetValues[index]))
    else { return false }
    if index == count - 1 {
      matchState = encoder.matchTable.start(Int(match.code))
      offsetState = encoder.offsetTable.start(Int(offset.code))
      literalState = encoder.literalTable.start(Int(literal.code))
    } else {
      encoder.offsetTable.encode(&output, &writer, state: &offsetState, symbol: Int(offset.code))
      encoder.matchTable.encode(&output, &writer, state: &matchState, symbol: Int(match.code))
      encoder.literalTable.encode(
        &output, &writer, state: &literalState, symbol: Int(literal.code))
    }
    writer.add(&output, literal.extra, literal.bits)
    writer.add(&output, match.extra, match.bits)
    writer.add(&output, offset.extra, offset.bits)
  }
  encoder.matchTable.flush(&output, &writer, state: matchState)
  encoder.offsetTable.flush(&output, &writer, state: offsetState)
  encoder.literalTable.flush(&output, &writer, state: literalState)
  guard writer.close(&output) else { return false }
  cursor = writer.cursor
  return true
}

/// Emit the pending sequences plus `tail` trailing literals as one block: a
/// compressed block when that is smaller, the same bytes as a raw block
/// otherwise.
@inline(never)
private func zstdFlushBlock<S: ByteSource, D: ByteBuffer>(
  _ input: S, _ encoder: inout ZstdWorkspace, blockBase: UInt64, tail: UInt64,
  output: inout D, cursor: inout UInt64, last: Bool
) -> Bool {
  var literals = tail
  var length = tail
  for index in 0..<encoder.count {
    literals += UInt64(encoder.sequences[index * 3])
    length += UInt64(encoder.sequences[index * 3]) + UInt64(encoder.sequences[index * 3 + 1])
  }
  let start = cursor
  let repeat0 = encoder.repeat0
  let repeat1 = encoder.repeat1
  let repeat2 = encoder.repeat2
  var at = cursor + 3
  var usedTree = false
  var compressed = false
  if length != 0 {
    if zstdHuffmanLiterals(
      input, &encoder, blockEnd: blockBase + length, tail: tail, literals: literals,
      output: &output, cursor: &at)
    {
      usedTree = true
      compressed = true
    } else {
      at = cursor + 3
      compressed = zstdRawLiterals(
        input, &encoder, blockBase: blockBase, tail: tail, literals: literals,
        output: &output, cursor: &at)
    }
    compressed = compressed && zstdSequences(&encoder, output: &output, cursor: &at)
      && at - start - 3 < length
  }
  encoder.count = 0
  if compressed {
    guard putBlockHeader(
      &output, at: start, header: zstdBlockHeader(last: last, type: 2, size: at - start - 3))
    else { return false }
    cursor = at
    if usedTree { encoder.treeSent = true }
    return true
  }
  // A raw block leaves the decoder's repeat-offset history untouched.
  encoder.repeat0 = repeat0
  encoder.repeat1 = repeat1
  encoder.repeat2 = repeat2
  return emitRawBlock(
    input, base: blockBase, count: length, output: &output, cursor: &cursor, last: last)
}

/// One greedy parse of a frame of at most 65,535 bytes. With `emit` false it
/// only counts the literals into `histogram`; with `emit` true it publishes
/// blocks. Both passes clear the table and make identical decisions.
@inline(never)
private func zstdParse<S: ByteSource, D: ByteBuffer, H: MatchTable>(
  _ input: S, size: UInt64, table: inout H, encoder: inout ZstdWorkspace,
  emit: Bool, output: inout D, cursor: inout UInt64
) -> Bool {
  table.clear()
  var anchor: UInt64 = 0
  var blockBase: UInt64 = 0
  var p: UInt64 = 0
  // Offset of the previous match: data laid out in records repeats at the
  // same distance, and the format codes that distance in one or two bits.
  var recent: UInt64 = 0
  while p + 8 <= size {
    let word = zstdWord(input, at: p)
    let bucket = UInt16(((word &* 2_654_435_761) >> 20) & 4095)
    let saved = UInt64(table.previous(bucket))
    table.record(bucket, positionPlusOne: UInt16(p + 1))
    var found = false
    var from = p
    var source: UInt64 = 0
    var matched: UInt64 = 0
    if recent != 0 && zstdWord(input, at: p + 1) == zstdWord(input, at: p + 1 - recent) {
      // One literal always precedes it, so it codes as the first repeat.
      from = p + 1
      source = from - recent
      matched = 4
      found = true
    } else if saved != 0 && saved <= p && zstdWord(input, at: saved - 1) == word {
      source = saved - 1
      matched = 4
      found = true
    }
    if found {
      while from + matched < size
        && input.byteAt(source + matched) == input.byteAt(from + matched)
      {
        matched += 1
      }
      if from == p {
        while from > anchor && source != 0 && input.byteAt(from - 1) == input.byteAt(source - 1) {
          from -= 1
          source -= 1
          matched += 1
        }
      }
      // A four-byte match pays for its sequence only at a short distance.
      if matched >= 5 || from - source < 512 {
        recent = from - source
        if emit {
          let slot = encoder.count * 3
          encoder.sequences[slot] = UInt16(from - anchor)
          encoder.sequences[slot + 1] = UInt16(matched)
          encoder.sequences[slot + 2] = UInt16(from - source)
          encoder.count += 1
        } else {
          var i = anchor
          while i < from {
            encoder.histogram[Int(input.byteAt(i))] += 1
            i += 1
          }
        }
        p = from + matched
        anchor = p
        if emit && encoder.count == zstdBlockSequences {
          guard zstdFlushBlock(
            input, &encoder, blockBase: blockBase, tail: 0, output: &output, cursor: &cursor,
            last: false)
          else { return false }
          blockBase = anchor
        }
        continue
      }
    }
    p += 1
  }
  if emit {
    return zstdFlushBlock(
      input, &encoder, blockBase: blockBase, tail: size - anchor, output: &output,
      cursor: &cursor, last: true)
  }
  var i = anchor
  while i < size {
    encoder.histogram[Int(input.byteAt(i))] += 1
    i += 1
  }
  return true
}

/// Compress input as one zstd single-segment frame. The function is bounded
/// and allocation-free; output capacity failure discards the unpublished frame.
public func zstdLevel1Compress<S: ByteSource, D: ByteBuffer, H: MatchTable>(
  _ input: S, output: inout D, table: inout H, workspace: inout ZstdWorkspace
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
  // The 16-bit table positions cover every compressed-memory frame Tarwin
  // publishes (one base page plus tags). Larger inputs still use correct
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
    workspace.reset()
    guard zstdParse(
      input, size: size, table: &table, encoder: &workspace, emit: false, output: &output,
      cursor: &cursor)
    else { return noBlock() }
    zstdBuildHuffman(&workspace.histogram, into: &workspace.huffman, scratch: &workspace.scratch)
    guard zstdParse(
      input, size: size, table: &table, encoder: &workspace, emit: true, output: &output,
      cursor: &cursor)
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

private func rawLiteralsHeader<S: ByteSource>(
  _ input: S, at: UInt64, end: UInt64, kind: UInt8 = 0
) -> (size: UInt64, bytes: UInt64)? {
  guard at < end else { return nil }
  let first = input.byteAt(at)
  guard (first & 3) == kind else { return nil }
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


/// Decoder state for one frame: the literals tree, repeat-offset history and
/// sequence tables carried between blocks. A table may be reused only after
/// an earlier block of the same frame defined it.
private struct ZstdDecoder: ~Copyable {
  var huffman = ZstdHuffmanDecoder()
  var literalLengths = ZstdFSEDecoder()
  var matchLengths = ZstdFSEDecoder()
  var offsets = ZstdFSEDecoder()
  var literalLengthsValid = false
  var matchLengthsValid = false
  var offsetsValid = false
  var repeat0: UInt64 = 1
  var repeat1: UInt64 = 4
  var repeat2: UInt64 = 8
}

/// Read one sequence table in the given mode: predefined, single-symbol,
/// transmitted or repeat. Repeat mode is the standard's reference to the
/// table of the same kind last defined in this frame; it is malformed before
/// such a definition exists.
@inline(never)
private func zstdReadTable<S: ByteSource>(
  _ input: S, mode: UInt8, limit: Int,
  table: inout ZstdFSEDecoder, valid: inout Bool, pos: inout UInt64, end: UInt64
) -> Bool {
  if mode == 3 { return valid }
  let built: Bool
  if mode == 0 {
    // The symbol limit names the table: 36 literal lengths, 29 offsets,
    // 53 match lengths.
    if limit == 36 { built = table.build(zstdPredefinedLiteralLengths()) }
    else if limit == 29 { built = table.build(zstdPredefinedOffsets()) }
    else { built = table.build(zstdPredefinedMatchLengths()) }
  } else if mode == 1 {
    guard pos < end, Int(input.byteAt(pos)) < limit else { return false }
    table.buildSingle(Int(input.byteAt(pos)))
    pos += 1
    built = true
  } else {
    var d = ZstdDistribution()
    guard mode == 2, pos < end,
      let used = zstdReadDistribution(input, at: pos, bytes: end - pos, limit: limit, into: &d)
    else { return false }
    built = table.build(d)
    if built { pos += used }
  }
  valid = built
  return built
}

/// Streaming source of one block's literals, raw or Huffman coded in one or
/// four streams, consumed strictly in order by sequence execution.
private struct ZstdLiterals {
  var raw = true
  var rle = false
  var rleByte: UInt8 = 0
  var position: UInt64 = 0
  var remaining: UInt64 = 0
  var streams = 0
  var stream = 0
  var streamBase = InlineArray<4, UInt64>(repeating: 0)
  var streamBytes = InlineArray<4, UInt64>(repeating: 0)
  var streamSymbols = InlineArray<4, UInt64>(repeating: 0)
  var inStream: UInt64 = 0
  var bits = ZstdBackwardBits()

  mutating func open<S: ByteSource>(_ input: S, _ index: Int) -> Bool {
    guard let opened = ZstdBackwardBits(input, base: streamBase[index], count: streamBytes[index])
    else { return false }
    bits = opened
    stream = index
    inStream = streamSymbols[index]
    return true
  }

  mutating func next<S: ByteSource>(_ input: S, _ table: inout ZstdHuffmanDecoder) -> UInt8? {
    guard remaining != 0 else { return nil }
    remaining -= 1
    if rle { return rleByte }
    if raw {
      position += 1
      return input.byteAt(position - 1)
    }
    while inStream == 0 {
      guard bits.left == 0, stream + 1 < streams, open(input, stream + 1) else { return nil }
    }
    inStream -= 1
    let symbol = table.decode(input, &bits)
    guard !bits.overflowed else { return nil }
    return symbol
  }

  /// Every literal consumed and every stream read to exactly its start.
  func finished() -> Bool {
    remaining == 0 && (raw || rle || (bits.left == 0 && stream + 1 == streams))
  }
}

/// Decode one compressed block of the published subset: raw, Huffman or
/// tree-reusing literals and predefined, single-symbol or transmitted
/// sequence tables with repeat offsets. `written` is the
/// absolute frame output position, so matches may reach into earlier blocks.
@inline(never)
private func decodeCompressedBlock<S: ByteSource, D: ByteBuffer>(
  _ input: S, pos: inout UInt64, stored: UInt64, count: UInt64,
  output: inout D, written: inout UInt64, logical: UInt64, decoder: inout ZstdDecoder
) -> Bool {
  let end = pos + count
  guard count >= 2, end <= stored else { return false }
  var literals = ZstdLiterals()
  var sequencePos: UInt64 = 0
  let kind = input.byteAt(pos) & 3
  if kind == 0 {
    guard let header = rawLiteralsHeader(input, at: pos, end: end),
      header.size <= end - pos - header.bytes
    else { return false }
    literals.position = pos + header.bytes
    literals.remaining = header.size
    sequencePos = literals.position + header.size
  } else if kind == 1 {
    // RLE literals use the same size header as raw literals, followed by
    // exactly one repeated byte rather than regenerated-size bytes.
    guard let header = rawLiteralsHeader(input, at: pos, end: end, kind: 1),
      end - pos - header.bytes >= 1
    else { return false }
    literals.raw = false
    literals.rle = true
    literals.rleByte = input.byteAt(pos + header.bytes)
    literals.remaining = header.size
    sequencePos = pos + header.bytes + 1
  } else {
    let format = UInt64((input.byteAt(pos) >> 2) & 3)
    let headerBytes: UInt64 = format < 2 ? 3 : (format == 2 ? 4 : 5)
    let sizeBits: UInt64 = format < 2 ? 10 : (format == 2 ? 14 : 18)
    guard end - pos >= headerBytes else { return false }
    var header: UInt64 = 0
    for i in 0..<headerBytes { header |= UInt64(input.byteAt(pos + i)) << (8 * i) }
    let mask = (UInt64(1) << sizeBits) - 1
    let regenerated = (header >> 4) & mask
    let compressed = (header >> (4 + sizeBits)) & mask
    var at = pos + headerBytes
    guard regenerated != 0, compressed <= end - at else { return false }
    sequencePos = at + compressed
    if kind == 2 {
      guard let used = decoder.huffman.read(input, at: at, end: sequencePos) else { return false }
      at += used
    }
    guard decoder.huffman.valid else { return false }
    literals.raw = false
    literals.remaining = regenerated
    if format == 0 {
      literals.streams = 1
      literals.streamBase[0] = at
      literals.streamBytes[0] = sequencePos - at
      literals.streamSymbols[0] = regenerated
    } else {
      guard sequencePos - at >= 6 else { return false }
      let quarter = (regenerated + 3) / 4
      guard quarter * 3 <= regenerated else { return false }
      var base = at + 6
      literals.streams = 4
      for i in 0..<3 {
        let bytes = UInt64(input.byteAt(at + UInt64(i) * 2))
          | (UInt64(input.byteAt(at + UInt64(i) * 2 + 1)) << 8)
        guard bytes <= sequencePos - base else { return false }
        literals.streamBase[i] = base
        literals.streamBytes[i] = bytes
        literals.streamSymbols[i] = quarter
        base += bytes
      }
      literals.streamBase[3] = base
      literals.streamBytes[3] = sequencePos - base
      literals.streamSymbols[3] = regenerated - quarter * 3
    }
    guard literals.open(input, 0) else { return false }
  }
  guard sequencePos < end else { return false }

  let firstSequenceByte = input.byteAt(sequencePos)
  var sequenceCount: UInt64 = 0
  sequencePos += 1
  if firstSequenceByte < 128 {
    sequenceCount = UInt64(firstSequenceByte)
  } else if firstSequenceByte < 255 {
    guard end - sequencePos >= 1 else { return false }
    sequenceCount = (UInt64(firstSequenceByte - 128) << 8) | UInt64(input.byteAt(sequencePos))
    sequencePos += 1
  } else {
    return false
  }

  let target = min(UInt64(131072), logical - written)
  var blockWritten: UInt64 = 0
  if sequenceCount != 0 {
    guard end - sequencePos >= 2 else { return false }
    let modes = input.byteAt(sequencePos)
    sequencePos += 1
    guard modes & 3 == 0,
      zstdReadTable(
        input, mode: modes >> 6, limit: 36,
        table: &decoder.literalLengths, valid: &decoder.literalLengthsValid,
        pos: &sequencePos, end: end),
      zstdReadTable(
        input, mode: (modes >> 4) & 3, limit: 29,
        table: &decoder.offsets, valid: &decoder.offsetsValid,
        pos: &sequencePos, end: end),
      zstdReadTable(
        input, mode: (modes >> 2) & 3, limit: 53,
        table: &decoder.matchLengths, valid: &decoder.matchLengthsValid,
        pos: &sequencePos, end: end),
      sequencePos < end,
      var bits = ZstdBackwardBits(input, base: sequencePos, count: end - sequencePos)
    else { return false }
    var literalState = Int(bits.read(input, decoder.literalLengths.log))
    var offsetState = Int(bits.read(input, decoder.offsets.log))
    var matchState = Int(bits.read(input, decoder.matchLengths.log))
    var sequence: UInt64 = 0
    while sequence < sequenceCount {
      let offsetCode = decoder.offsets.symbol(offsetState)
      guard let literalParts = literalsLengthParts(
        UInt64(decoder.literalLengths.symbol(literalState))),
        let matchParts = matchLengthParts(UInt64(decoder.matchLengths.symbol(matchState)))
      else { return false }
      let offsetValue = (UInt64(1) << UInt64(offsetCode)) + bits.read(input, offsetCode)
      let matchLength = matchParts.base + bits.read(input, Int(matchParts.bits))
      let literalsLength = literalParts.base + bits.read(input, Int(literalParts.bits))
      sequence += 1
      if sequence < sequenceCount {
        decoder.literalLengths.advance(input, &bits, state: &literalState)
        decoder.matchLengths.advance(input, &bits, state: &matchState)
        decoder.offsets.advance(input, &bits, state: &offsetState)
      }
      guard !bits.overflowed, literalsLength <= literals.remaining,
        literalsLength <= target - blockWritten
      else { return false }
      // Repeat-offset history, RFC 8878 section 3.1.1.5.
      var offset: UInt64 = 0
      let slot = offsetValue > 3 ? 3 : Int(offsetValue) - (literalsLength != 0 ? 1 : 0)
      if offsetValue > 3 {
        offset = offsetValue - 3
      } else {
        switch slot {
        case 0: offset = decoder.repeat0
        case 1: offset = decoder.repeat1
        case 2: offset = decoder.repeat2
        default: offset = decoder.repeat0 - 1
        }
        guard offset != 0 else { return false }
      }
      if slot >= 2 { decoder.repeat2 = decoder.repeat1 }
      if slot >= 1 { decoder.repeat1 = decoder.repeat0 }
      decoder.repeat0 = offset
      for i in 0..<literalsLength {
        guard let byte = literals.next(input, &decoder.huffman) else { return false }
        output.putByte(written + blockWritten + i, value: byte)
      }
      blockWritten += literalsLength
      guard matchLength <= target - blockWritten, offset <= written + blockWritten
      else { return false }
      for i in 0..<matchLength {
        output.putByte(
          written + blockWritten + i,
          value: output.byteAt(written + blockWritten + i - offset))
      }
      blockWritten += matchLength
    }
    guard bits.left == 0 else { return false }
  } else {
    guard sequencePos == end else { return false }
  }
  let trailing = literals.remaining
  guard trailing <= target - blockWritten else { return false }
  for i in 0..<trailing {
    guard let byte = literals.next(input, &decoder.huffman) else { return false }
    output.putByte(written + blockWritten + i, value: byte)
  }
  blockWritten += trailing
  guard literals.finished() else { return false }
  written += blockWritten
  pos = end
  return true
}

/// Decode the raw/RLE/compressed single-segment zstd frames produced above.
/// `logical` is authenticated object metadata, not attacker-controlled frame
/// content. Accuracy logs above six, dictionaries and checksums are outside
/// the kernel encoder's published subset and are rejected rather than guessed.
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
  var decoder = ZstdDecoder()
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
        logical: logical, decoder: &decoder)
      else { return false }
    } else {
      return false
    }
    if last {
      return pos == stored && written == logical
    }
  }
}

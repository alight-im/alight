import KCore

// Entropy-coding primitives of the background compactor's zstd level-1 frames
// (RFC 8878): the forward bit writer and backward bit reader, FSE encoding
// and decoding tables, and the literals Huffman code. All state is fixed-size
// value storage owned by one compression or decompression call; nothing here
// allocates, and every loop is bounded by a table size the format fixes.

@inline(__always) func zstdHighBit(_ value: Int) -> Int {
  // Callers pass strictly positive values; the position of the top set bit.
  63 - UInt64(value).leadingZeroBitCount
}

/// Little-endian forward bit writer. A failed byte write (output capacity)
/// latches `ok` false; the caller discards the unpublished block.
struct ZstdForwardBits {
  var cursor: UInt64
  var accumulator: UInt64 = 0
  var pending: UInt64 = 0
  var ok = true

  init(cursor: UInt64) { self.cursor = cursor }

  /// Append the low `bits` (at most 32) of `value`.
  mutating func add<D: ByteBuffer>(_ output: inout D, _ value: UInt64, _ bits: UInt64) {
    guard bits != 0 else { return }
    accumulator |= (value & ((UInt64(1) << bits) - 1)) << pending
    pending += bits
    while pending >= 8 {
      if cursor < output.byteCount() {
        output.putByte(cursor, value: UInt8(accumulator & 255))
      } else {
        ok = false
      }
      cursor += 1
      accumulator >>= 8
      pending -= 8
    }
  }

  /// Pad a forward-read header to its byte boundary.
  mutating func alignToByte<D: ByteBuffer>(_ output: inout D) {
    if pending != 0 { add(&output, 0, 8 - pending) }
  }

  /// Terminate a backward-read stream with its end mark and padding.
  mutating func close<D: ByteBuffer>(_ output: inout D) -> Bool {
    add(&output, 1, 1)
    alignToByte(&output)
    return ok
  }
}

/// Backward bit reader over one finished stream. `left` counts unread bits;
/// reading past the start yields zero bits and drives `left` negative, which
/// is the format's overflow condition.
struct ZstdBackwardBits {
  var base: UInt64 = 0
  var left: Int = 0

  init() {}

  init?<S: ByteSource>(_ input: S, base: UInt64, count: UInt64) {
    guard count != 0 else { return nil }
    let last = Int(input.byteAt(base + count - 1))
    guard last != 0 else { return nil }
    self.base = base
    left = Int(count - 1) * 8 + zstdHighBit(last)
  }

  /// The next `bits` (at most 32) unread bits, zero-filled past the start.
  func peek<S: ByteSource>(_ input: S, _ bits: Int) -> UInt64 {
    guard bits != 0, left > 0 else { return 0 }
    let low = left - bits
    if low < 0 { return peekExact(input, low: 0, bits: left) << UInt64(-low) }
    return peekExact(input, low: low, bits: bits)
  }

  private func peekExact<S: ByteSource>(_ input: S, low: Int, bits: Int) -> UInt64 {
    var value: UInt64 = 0
    var byte = low / 8
    let lastByte = (low + bits - 1) / 8
    var shift: UInt64 = 0
    while byte <= lastByte {
      value |= UInt64(input.byteAt(base + UInt64(byte))) << shift
      shift += 8
      byte += 1
    }
    return (value >> UInt64(low % 8)) & ((UInt64(1) << UInt64(bits)) - 1)
  }

  mutating func read<S: ByteSource>(_ input: S, _ bits: Int) -> UInt64 {
    let value = peek(input, bits)
    left -= bits
    return value
  }

  var overflowed: Bool { left < 0 }
}

let zstdMaxFSESymbols = 53

/// Normalized FSE distribution: at most 53 symbols (the match-length
/// alphabet), accuracy log at most 6.
struct ZstdDistribution {
  init() {}
  var counts = InlineArray<53, Int16>(repeating: 0)
  var symbols = 0
  var log = 0
}

func zstdPredefinedLiteralLengths() -> ZstdDistribution {
  var d = ZstdDistribution()
  d.symbols = 36
  d.log = 6
  for i in 0..<36 { d.counts[i] = 2 }
  d.counts[0] = 4
  d.counts[1] = 3
  for i in 13..<16 { d.counts[i] = 1 }
  d.counts[25] = 3
  for i in 27..<32 { d.counts[i] = 1 }
  for i in 32..<36 { d.counts[i] = -1 }
  return d
}

func zstdPredefinedMatchLengths() -> ZstdDistribution {
  var d = ZstdDistribution()
  d.symbols = 53
  d.log = 6
  for i in 0..<46 { d.counts[i] = 1 }
  d.counts[1] = 4
  d.counts[2] = 3
  for i in 3..<9 { d.counts[i] = 2 }
  for i in 46..<53 { d.counts[i] = -1 }
  return d
}

func zstdPredefinedOffsets() -> ZstdDistribution {
  var d = ZstdDistribution()
  d.symbols = 29
  d.log = 5
  for i in 0..<24 { d.counts[i] = 1 }
  for i in 6..<9 { d.counts[i] = 2 }
  for i in 24..<29 { d.counts[i] = -1 }
  return d
}

/// Spread symbols over the state table exactly as RFC 8878 section 4.1.1
/// prescribes. Returns false for a distribution that does not fill the table.
private func zstdSpread(_ d: ZstdDistribution, into cells: inout InlineArray<64, UInt8>) -> Bool {
  guard d.log >= 5, d.log <= 6, d.symbols >= 1, d.symbols <= zstdMaxFSESymbols else { return false }
  let size = 1 << d.log
  var total = 0
  var high = size - 1
  for s in 0..<d.symbols {
    let n = Int(d.counts[s])
    guard n >= -1 else { return false }
    if n == -1 {
      guard high >= 0 else { return false }
      cells[high] = UInt8(s)
      high -= 1
      total += 1
    } else {
      total += n
    }
  }
  guard total == size else { return false }
  let mask = size - 1
  let step = (size >> 1) + (size >> 3) + 3
  var position = 0
  for s in 0..<d.symbols {
    let n = Int(d.counts[s])
    if n > 0 {
      for _ in 0..<n {
        cells[position] = UInt8(s)
        position = (position + step) & mask
        while position > high { position = (position + step) & mask }
      }
    }
  }
  return position == 0
}

struct ZstdFSEEncoder: ~Copyable {
  var log: UInt64 = 0
  var single = false
  var states = InlineArray<64, UInt16>(repeating: 0)
  var deltaBits = InlineArray<53, Int32>(repeating: 0)
  var deltaState = InlineArray<53, Int16>(repeating: 0)

  mutating func build(_ d: ZstdDistribution) -> Bool {
    var cells = InlineArray<64, UInt8>(repeating: 0)
    guard zstdSpread(d, into: &cells) else { return false }
    let size = 1 << d.log
    log = UInt64(d.log)
    single = false
    var cumulative = InlineArray<54, Int16>(repeating: 0)
    for s in 0..<d.symbols {
      let n = Int(d.counts[s])
      cumulative[s + 1] = cumulative[s] + Int16(n == -1 ? 1 : n)
    }
    for u in 0..<size {
      let s = Int(cells[u])
      states[Int(cumulative[s])] = UInt16(size + u)
      cumulative[s] += 1
    }
    var total = 0
    for s in 0..<d.symbols {
      let n = Int(d.counts[s])
      if n == 0 {
        deltaBits[s] = Int32(((d.log + 1) << 16) - size)
      } else if n == -1 || n == 1 {
        deltaBits[s] = Int32((d.log << 16) - size)
        deltaState[s] = Int16(total - 1)
        total += 1
      } else {
        let maxBitsOut = d.log - zstdHighBit(n - 1)
        deltaBits[s] = Int32((maxBitsOut << 16) - (n << maxBitsOut))
        deltaState[s] = Int16(total - n)
        total += n
      }
    }
    return true
  }

  /// Single-symbol (RLE mode) table: the state carries no information.
  mutating func buildSingle() {
    log = 0
    single = true
  }

  /// Cheapest starting state for the last symbol; writes no bits.
  mutating func start(_ symbol: Int) -> UInt64 {
    if single { return 0 }
    let delta = Int(deltaBits[symbol])
    let bits = (delta + (1 << 15)) >> 16
    let value = (bits << 16) - delta
    return UInt64(states[(value >> bits) + Int(deltaState[symbol])])
  }

  mutating func encode<D: ByteBuffer>(
    _ output: inout D, _ writer: inout ZstdForwardBits, state: inout UInt64, symbol: Int
  ) {
    if single { return }
    let bits = (Int(state) + Int(deltaBits[symbol])) >> 16
    writer.add(&output, state, UInt64(bits))
    state = UInt64(states[(Int(state) >> bits) + Int(deltaState[symbol])])
  }

  mutating func flush<D: ByteBuffer>(
    _ output: inout D, _ writer: inout ZstdForwardBits, state: UInt64
  ) {
    writer.add(&output, state, log)
  }
}

/// FSE decoding table. Like the encoder and the Huffman decoder, its read
/// accessors are `mutating` so every caller reaches the table by address:
/// borrowed access let the optimizer copy whole tables into callers' frames,
/// which the kernel stack budget (section 8.3) cannot afford.
struct ZstdFSEDecoder: ~Copyable {
  var log = 0
  /// symbol (6 bits) | bits << 6 (3 bits) | baseline << 9 (6 bits): the
  /// accuracy log never exceeds 6, so a cell fits sixteen bits and the
  /// decoder's three tables stay small on the fault path's stack.
  var cells = InlineArray<64, UInt16>(repeating: 0)

  mutating func build(_ d: ZstdDistribution) -> Bool {
    var spread = InlineArray<64, UInt8>(repeating: 0)
    guard zstdSpread(d, into: &spread) else { return false }
    let size = 1 << d.log
    log = d.log
    var next = InlineArray<53, UInt16>(repeating: 0)
    for s in 0..<d.symbols {
      let n = Int(d.counts[s])
      next[s] = UInt16(n == -1 ? 1 : n)
    }
    for u in 0..<size {
      let s = Int(spread[u])
      let x = Int(next[s])
      next[s] += 1
      let bits = d.log - zstdHighBit(x)
      let baseline = (x << bits) - size
      cells[u] = UInt16(s) | (UInt16(bits) << 6) | (UInt16(baseline) << 9)
    }
    return true
  }

  /// Single-symbol (RLE mode) table: one zero-bit state.
  mutating func buildSingle(_ symbol: Int) {
    log = 0
    cells[0] = UInt16(symbol)
  }

  @inline(__always) mutating func symbol(_ state: Int) -> Int { Int(cells[state] & 63) }

  @inline(__always) mutating func advance<S: ByteSource>(
    _ input: S, _ bits: inout ZstdBackwardBits, state: inout Int
  ) {
    let cell = cells[state]
    state = Int(cell >> 9) + Int(bits.read(input, Int((cell >> 6) & 7)))
  }
}

/// Length-limited literals Huffman code in zstd's canonical numbering, plus
/// its serialized tree description.
struct ZstdHuffmanCode: ~Copyable {
  var lengths = InlineArray<256, UInt8>(repeating: 0)
  var codes = InlineArray<256, UInt16>(repeating: 0)
  var tree = InlineArray<128, UInt8>(repeating: 0)
  var treeBytes = 0
  var usable = false
}

let zstdHuffmanMaxBits = 11

/// Working arrays of one Huffman construction. They live in the caller's
/// workspace so the builder's stack frame stays small. A frame holds at most
/// 65,535 literals, so every subtree weight fits sixteen bits.
struct ZstdHuffmanScratch: ~Copyable {
  var order = InlineArray<256, UInt8>(repeating: 0)
  var internalWeight = InlineArray<256, UInt16>(repeating: 0)
  var leafParent = InlineArray<256, UInt8>(repeating: 0)
  var internalParent = InlineArray<256, UInt8>(repeating: 0)
  var weights = InlineArray<256, UInt8>(repeating: 0)
  var check = InlineArray<256, UInt8>(repeating: 0)
  var codes = InlineArray<53, UInt16>(repeating: 0)
  var tree = ZstdTreeBytes(bytes: .init(repeating: 0))
  var table = ZstdFSEEncoder()
  var distribution = ZstdDistribution()
}

/// Build the code for `histogram` (destroyed). Unusable when fewer than two
/// symbols occur or no tree description is representable.
@inline(never)
func zstdBuildHuffman(
  _ histogram: inout InlineArray<256, UInt16>, into code: inout ZstdHuffmanCode,
  scratch: inout ZstdHuffmanScratch
) {
  code.usable = false
  var present = 0
  var lastSymbol = 0
  for s in 0..<256 where histogram[s] != 0 {
    scratch.order[present] = UInt8(s)
    present += 1
    lastSymbol = s
  }
  guard present >= 2 else { return }
  var maxBits = 0
  // Each retry halves every count, so at most 16 rounds flatten any 16-bit
  // histogram into a tree no deeper than eight levels.
  var round = 0
  while round < 17 {
    round += 1
    // Insertion sort by ascending count, ties by symbol; 256 symbols at most.
    var i = 1
    while i < present {
      let symbol = scratch.order[i]
      let count = histogram[Int(symbol)]
      var j = i
      while j > 0 {
        let other = scratch.order[j - 1]
        let otherCount = histogram[Int(other)]
        if otherCount < count || (otherCount == count && other < symbol) { break }
        scratch.order[j] = other
        j -= 1
      }
      scratch.order[j] = symbol
      i += 1
    }
    // Two-queue merge: sorted leaves and internal nodes in creation order.
    var leaf = 0
    var merged = 0
    var node = 0
    while node < present - 1 {
      var weight: UInt16 = 0
      for _ in 0..<2 {
        let takeLeaf: Bool
        if leaf >= present {
          takeLeaf = false
        } else if merged >= node {
          takeLeaf = true
        } else {
          takeLeaf = histogram[Int(scratch.order[leaf])] <= scratch.internalWeight[merged]
        }
        if takeLeaf {
          weight += histogram[Int(scratch.order[leaf])]
          scratch.leafParent[leaf] = UInt8(node)
          leaf += 1
        } else {
          weight += scratch.internalWeight[merged]
          scratch.internalParent[merged] = UInt8(node)
          merged += 1
        }
      }
      scratch.internalWeight[node] = weight
      node += 1
    }
    // Depths top-down; reuse internalWeight as the depth of each internal node.
    scratch.internalWeight[present - 2] = 0
    var k = present - 3
    while k >= 0 {
      scratch.internalWeight[k] = scratch.internalWeight[Int(scratch.internalParent[k])] + 1
      k -= 1
    }
    maxBits = 0
    for s in 0..<256 { code.lengths[s] = 0 }
    for index in 0..<present {
      let length = Int(scratch.internalWeight[Int(scratch.leafParent[index])]) + 1
      code.lengths[Int(scratch.order[index])] = UInt8(truncatingIfNeeded: length)
      if length > maxBits { maxBits = length }
    }
    if maxBits <= zstdHuffmanMaxBits { break }
    for index in 0..<present {
      let s = Int(scratch.order[index])
      histogram[s] -= histogram[s] / 2
    }
  }
  guard maxBits >= 1, maxBits <= zstdHuffmanMaxBits else { return }

  var perLength = InlineArray<12, UInt16>(repeating: 0)
  for s in 0..<256 where code.lengths[s] != 0 { perLength[Int(code.lengths[s])] += 1 }
  var nextValue = InlineArray<12, UInt16>(repeating: 0)
  var minimum: UInt16 = 0
  var length = maxBits
  while length >= 1 {
    nextValue[length] = minimum
    minimum = (minimum + perLength[length]) >> 1
    length -= 1
  }
  for s in 0..<256 where code.lengths[s] != 0 {
    let bits = Int(code.lengths[s])
    code.codes[s] = nextValue[bits]
    nextValue[bits] += 1
  }

  // Tree description: weights of symbols below the last present one.
  for s in 0..<256 { scratch.weights[s] = 0 }
  for s in 0..<lastSymbol where code.lengths[s] != 0 {
    scratch.weights[s] = UInt8(maxBits + 1 - Int(code.lengths[s]))
  }
  let compressed = zstdCompressWeights(&scratch, count: lastSymbol)
  if compressed != 0 {
    code.tree = scratch.tree.bytes
    code.treeBytes = compressed
    code.usable = true
    return
  }
  guard lastSymbol <= 128 else { return }
  code.tree[0] = UInt8(127 + lastSymbol)
  var index = 0
  while index < lastSymbol {
    let high = scratch.weights[index]
    let low: UInt8 = index + 1 < lastSymbol ? scratch.weights[index + 1] : 0
    code.tree[1 + index / 2] = (high << 4) | low
    index += 2
  }
  code.treeBytes = 1 + (lastSymbol + 1) / 2
  code.usable = true
}

/// Fixed byte buffer for the serialized tree description.
struct ZstdTreeBytes: ByteBuffer {
  var bytes: InlineArray<128, UInt8>
  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 { 128 }
  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  @_semantics("tarwin.context.any")
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
}

/// log2(value) in 1/256 bit units, linearly interpolated between powers of
/// two; precise enough to compare table costs.
func zstdLog2x256(_ value: Int) -> Int {
  let high = zstdHighBit(value)
  return (high << 8) + (((value << 8) >> high) - 256)
}

/// Normalize a histogram of `total` occurrences to a 64-state distribution
/// in which every present symbol keeps at least one state. Nil when fewer
/// than two symbols occur (the caller uses the single-symbol form), which
/// reports false.
@inline(never)
func zstdNormalize(
  _ histogram: borrowing InlineArray<53, UInt16>, limit: Int, total: Int,
  into d: inout ZstdDistribution
) -> Bool {
  d = ZstdDistribution()
  var distinct = 0
  for symbol in 0..<limit where histogram[symbol] != 0 {
    distinct += 1
    d.symbols = symbol + 1
  }
  guard distinct >= 2, total > 0 else { return false }
  d.log = 6
  var sum = 0
  for symbol in 0..<d.symbols where histogram[symbol] != 0 {
    var share = (Int(histogram[symbol]) * 64 + total / 2) / total
    if share < 1 { share = 1 }
    d.counts[symbol] = Int16(share)
    sum += share
  }
  // Settle rounding on the currently most probable symbol. At most 53
  // symbols hold the one-state minimum, so the largest always has room; the
  // rounding error is below one state per symbol, bounding the loop.
  while sum != 64 {
    var largest = 0
    for symbol in 0..<d.symbols where d.counts[symbol] > d.counts[largest] { largest = symbol }
    let change = sum > 64 ? -1 : 1
    guard Int(d.counts[largest]) + change >= 1 else { return false }
    d.counts[largest] += Int16(change)
    sum += change
  }
  return true
}

/// Cost in 1/256 bit units of coding `histogram` with `d`; nil when `d`
/// cannot represent a symbol that occurs.
@inline(never)
func zstdCodingCost(
  _ histogram: borrowing InlineArray<53, UInt16>, limit: Int, with d: borrowing ZstdDistribution
) -> Int? {
  var cost = 0
  for symbol in 0..<limit where histogram[symbol] != 0 {
    guard symbol < d.symbols, d.counts[symbol] != 0 else { return nil }
    let states = d.counts[symbol] == -1 ? 1 : Int(d.counts[symbol])
    cost += Int(histogram[symbol]) * ((d.log << 8) - zstdLog2x256(states))
  }
  return cost
}

/// Serialize a normalized distribution (RFC 8878 section 4.1.1) and pad to a
/// byte boundary. False when the distribution is malformed.
@inline(never)
func zstdWriteDistribution<D: ByteBuffer>(
  _ d: borrowing ZstdDistribution, output: inout D, writer: inout ZstdForwardBits
) -> Bool {
  writer.add(&output, UInt64(d.log - 5), 4)
  var remaining = (1 << d.log) + 1
  var threshold = 1 << d.log
  var bits = d.log + 1
  var symbol = 0
  var previousZero = false
  while remaining > 1 {
    guard symbol < d.symbols else { return false }
    if previousZero {
      var run = 0
      while symbol + run < d.symbols, d.counts[symbol + run] == 0 { run += 1 }
      symbol += run
      while run >= 3 {
        writer.add(&output, 3, 2)
        run -= 3
      }
      writer.add(&output, UInt64(run), 2)
      guard symbol < d.symbols else { return false }
    }
    var value = Int(d.counts[symbol])
    symbol += 1
    let limit = (2 * threshold - 1) - remaining
    remaining -= value < 0 ? 1 : value
    value += 1
    if value >= threshold { value += limit }
    writer.add(&output, UInt64(value), UInt64(value < limit ? bits - 1 : bits))
    previousZero = value == 1
    while remaining < threshold {
      bits -= 1
      threshold >>= 1
    }
  }
  writer.alignToByte(&output)
  return writer.ok
}

/// Parse a distribution of at most `limit` symbols and accuracy log at most
/// 6 (the encoder's subset). Returns its byte count.
@inline(never)
func zstdReadDistribution<S: ByteSource>(
  _ input: S, at base: UInt64, bytes: UInt64, limit: Int, into d: inout ZstdDistribution
) -> UInt64? {
  guard bytes >= 1, bytes <= 1 << 20 else { return nil }
  let totalBits = Int(bytes) * 8
  var position = 0
  func peek(_ count: Int) -> Int {
    var value = 0
    for bit in 0..<count {
      let at = position + bit
      if at < totalBits, (input.byteAt(base + UInt64(at / 8)) >> UInt8(at % 8)) & 1 != 0 {
        value |= 1 << bit
      }
    }
    return value
  }
  d = ZstdDistribution()
  d.log = peek(4) + 5
  position += 4
  guard d.log <= 6 else { return nil }
  var remaining = (1 << d.log) + 1
  var threshold = 1 << d.log
  var bits = d.log + 1
  var symbol = 0
  var previousZero = false
  while remaining > 1 {
    if previousZero {
      while true {
        let run = peek(2)
        position += 2
        symbol += run
        guard position <= totalBits, symbol < limit else { return nil }
        if run != 3 { break }
      }
    }
    guard symbol < limit else { return nil }
    let cut = (2 * threshold - 1) - remaining
    var value = peek(bits - 1)
    if value < cut {
      position += bits - 1
    } else {
      value = peek(bits)
      if value >= threshold { value -= cut }
      position += bits
    }
    guard position <= totalBits else { return nil }
    value -= 1
    remaining -= value < 0 ? 1 : value
    guard remaining >= 1 else { return nil }
    d.counts[symbol] = Int16(value)
    symbol += 1
    previousZero = value == 0
    while remaining < threshold {
      bits -= 1
      threshold >>= 1
    }
  }
  d.symbols = symbol
  return UInt64((position + 7) / 8)
}

/// FSE-compress the Huffman weights as `[size][distribution][two-state
/// stream]`. Returns the total byte count, or 0 when this form is not
/// representable, not smaller than the direct form, or would not reproduce the
/// weights exactly under the format's end-of-stream rule.
@inline(never)
private func zstdCompressWeights(_ scratch: inout ZstdHuffmanScratch, count: Int) -> Int {
  guard count >= 2 else { return 0 }
  for i in 0..<53 { scratch.codes[i] = 0 }
  for i in 0..<count { scratch.codes[Int(scratch.weights[i])] += 1 }
  var writer = ZstdForwardBits(cursor: 1)
  guard zstdNormalize(scratch.codes, limit: 13, total: count, into: &scratch.distribution),
    scratch.table.build(scratch.distribution),
    zstdWriteDistribution(scratch.distribution, output: &scratch.tree, writer: &writer)
  else { return 0 }

  var first: UInt64 = 0
  var second: UInt64 = 0
  var firstStarted = false
  var secondStarted = false
  var i = count - 1
  while i >= 0 {
    let w = Int(scratch.weights[i])
    if i & 1 == 0 {
      if firstStarted {
        scratch.table.encode(&scratch.tree, &writer, state: &first, symbol: w)
      } else {
        first = scratch.table.start(w)
        firstStarted = true
      }
    } else if secondStarted {
      scratch.table.encode(&scratch.tree, &writer, state: &second, symbol: w)
    } else {
      second = scratch.table.start(w)
      secondStarted = true
    }
    i -= 1
  }
  scratch.table.flush(&scratch.tree, &writer, state: second)
  scratch.table.flush(&scratch.tree, &writer, state: first)
  guard writer.close(&scratch.tree) else { return 0 }
  let total = Int(writer.cursor)
  let payload = total - 1
  guard payload < 128, total < 1 + (count + 1) / 2 || count > 128 else { return 0 }
  scratch.tree.bytes[0] = UInt8(payload)
  // Publish only a description the decoder provably reads back unchanged.
  guard
    let decoded = zstdReadCompressedWeights(
      scratch.tree, at: 1, bytes: UInt64(payload), into: &scratch.check),
    decoded == count
  else { return 0 }
  for index in 0..<count where scratch.check[index] != scratch.weights[index] { return 0 }
  return total
}

/// Decode FSE-compressed Huffman weights. Returns the number of weights.
@inline(never)
func zstdReadCompressedWeights<S: ByteSource>(
  _ input: S, at base: UInt64, bytes: UInt64, into weights: inout InlineArray<256, UInt8>
) -> Int? {
  guard bytes >= 2 else { return nil }
  var d = ZstdDistribution()
  var decoder = ZstdFSEDecoder()
  guard let headerBytes = zstdReadDistribution(input, at: base, bytes: bytes, limit: 13, into: &d),
    headerBytes < bytes, decoder.build(d),
    var stream = ZstdBackwardBits(input, base: base + headerBytes, count: bytes - headerBytes)
  else { return nil }
  var first = Int(stream.read(input, d.log))
  var second = Int(stream.read(input, d.log))
  guard !stream.overflowed else { return nil }
  var count = 0
  while true {
    guard count <= 253 else { return nil }
    weights[count] = UInt8(decoder.symbol(first))
    count += 1
    decoder.advance(input, &stream, state: &first)
    if stream.overflowed {
      weights[count] = UInt8(decoder.symbol(second))
      count += 1
      break
    }
    guard count <= 253 else { return nil }
    weights[count] = UInt8(decoder.symbol(second))
    count += 1
    decoder.advance(input, &stream, state: &second)
    if stream.overflowed {
      weights[count] = UInt8(decoder.symbol(first))
      count += 1
      break
    }
  }
  return count
}

/// Literals Huffman decoding table: symbols ordered by weight then value,
/// with each weight's first position in the full code space.
struct ZstdHuffmanDecoder: ~Copyable {
  var symbols = InlineArray<256, UInt8>(repeating: 0)
  var rankStart = InlineArray<14, UInt16>(repeating: 0)
  var rankIndex = InlineArray<14, UInt16>(repeating: 0)
  var maxBits = 0
  var valid = false

  /// Parse a tree description at `at`; returns its byte count.
  mutating func read<S: ByteSource>(_ input: S, at: UInt64, end: UInt64) -> UInt64? {
    valid = false
    guard at < end else { return nil }
    let header = Int(input.byteAt(at))
    var weights = InlineArray<256, UInt8>(repeating: 0)
    var listed = 0
    var used: UInt64 = 0
    if header >= 128 {
      listed = header - 127
      used = 1 + UInt64((listed + 1) / 2)
      guard used <= end - at else { return nil }
      for i in 0..<listed {
        let byte = input.byteAt(at + 1 + UInt64(i / 2))
        weights[i] = i & 1 == 0 ? byte >> 4 : byte & 15
      }
    } else {
      used = 1 + UInt64(header)
      guard used <= end - at,
        let count = zstdReadCompressedWeights(input, at: at + 1, bytes: UInt64(header), into: &weights)
      else { return nil }
      listed = count
    }
    guard listed >= 1, listed <= 255 else { return nil }
    var total = 0
    for i in 0..<listed {
      let w = Int(weights[i])
      guard w <= zstdHuffmanMaxBits else { return nil }
      if w != 0 { total += 1 << (w - 1) }
    }
    guard total != 0 else { return nil }
    let tableLog = zstdHighBit(total) + 1
    guard tableLog <= zstdHuffmanMaxBits else { return nil }
    let rest = (1 << tableLog) - total
    guard rest > 0, rest & (rest - 1) == 0 else { return nil }
    weights[listed] = UInt8(zstdHighBit(rest) + 1)
    let all = listed + 1
    var perWeight = InlineArray<14, UInt16>(repeating: 0)
    for i in 0..<all { perWeight[Int(weights[i])] += 1 }
    var index: UInt16 = 0
    var position: UInt16 = 0
    for w in 1...(tableLog + 1) {
      rankIndex[w] = index
      rankStart[w] = position
      if w <= tableLog {
        index += perWeight[w]
        position += perWeight[w] << UInt16(w - 1)
      }
    }
    var fill = rankIndex
    for i in 0..<all where weights[i] != 0 {
      let w = Int(weights[i])
      symbols[Int(fill[w])] = UInt8(i)
      fill[w] += 1
    }
    maxBits = tableLog
    valid = true
    return used
  }

  @inline(__always) mutating func decode<S: ByteSource>(
    _ input: S, _ bits: inout ZstdBackwardBits
  ) -> UInt8 {
    let window = UInt16(bits.peek(input, maxBits))
    var w = 1
    while w < maxBits && window >= rankStart[w + 1] { w += 1 }
    bits.left -= maxBits + 1 - w
    return symbols[Int(rankIndex[w]) + Int((window - rankStart[w]) >> UInt16(w - 1))]
  }
}

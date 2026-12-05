/// A pure-Swift encoder for one LZ4 raw block (the format
/// `COMPRESSION_LZ4_RAW` reads), for platforms without the `Compression`
/// module. Stores then use the same compact representation on every platform.
///
/// The encoder is greedy: a hash table remembers recent four-byte sequences,
/// the first usable match is extended as far as it goes in both directions,
/// and incompressible input starts skipping ahead after enough misses. The
/// block format's end rules are part of the wire contract: a match never
/// starts in the last twelve bytes, and the last five bytes are literals.
internal enum LZ4BlockEncoder {
  /// Encodes `source` as one independent LZ4 raw block.
  static func encode(_ source: [UInt8]) -> [UInt8] {
    var output = [UInt8]()
    output.reserveCapacity(source.count / 2 + 16)
    guard source.count >= 13 else {
      appendLastLiterals(source, output: &output)
      return output
    }

    source.withUnsafeBufferPointer { input in
      // Four kilobuckets are enough context for the database's 32 KiB blocks;
      // a zero entry means no position has been stored, so positions are
      // stored one-based.
      var table = [UInt32](repeating: 0, count: 4_096)
      var anchor = 0
      var index = 0
      var misses = 1 << 6
      let lastMatchStart = source.count - 12
      let lastMatchEnd = source.count - 5

      while index <= lastMatchStart {
        let position = index &+ 1
        let hash = hashSequence(input, at: index, count: source.count)
        let stored = table[hash]
        table[hash] = UInt32(position)
        let candidate = stored == 0 ? -1 : Int(stored) - 1
        let step = misses >> 6
        misses &+= 1

        guard candidate >= 0,
              index - candidate <= 65_535,
              sameFourBytes(input, first: candidate, second: index, count: source.count) else {
          index += step
          continue
        }

        // Include matching bytes immediately before the probe when they are
        // still pending literals. This recovers matches whose four-byte probe
        // was shifted by one or more bytes.
        var matchStart = index
        var matchCandidate = candidate
        while matchStart > anchor,
              matchCandidate > 0,
              input[matchStart - 1] == input[matchCandidate - 1] {
          matchStart -= 1
          matchCandidate -= 1
        }

        // The initial probe is four bytes long. Extend it forward, never into
        // the final five bytes, which the format keeps as literals.
        var end = index + 4
        while end < lastMatchEnd,
              input[end] == input[matchCandidate + (end - matchStart)] {
          end += 1
        }

        appendSequence(
          input,
          literals: anchor ..< matchStart,
          offset: matchStart - matchCandidate,
          matchLength: end - matchStart,
          output: &output
        )
        index = end
        anchor = end
        misses = 1 << 6

        // Remember the end of the match as context for the next probe without
        // paying to insert every byte a long match skipped over.
        for inserted in max(anchor - 2, 0) ..< min(anchor, source.count - 3) {
          table[hashSequence(input, at: inserted, count: source.count)] = UInt32(inserted &+ 1)
        }
      }

      appendLastLiterals(input, from: anchor, output: &output)
    }
    return output
  }

  /// Hashes the four bytes at `index`; only called where they are in range.
  private static func hashSequence(
    _ input: UnsafeBufferPointer<UInt8>,
    at index: Int,
    count: Int
  ) -> Int {
    let value = fourBytes(input, at: index, count: count)
    return Int((value &* 2_654_435_761) >> 20)
  }

  /// Whether the four bytes at two positions are the same.
  private static func sameFourBytes(
    _ input: UnsafeBufferPointer<UInt8>,
    first: Int,
    second: Int,
    count: Int
  ) -> Bool {
    guard first >= 0, second >= 0, first + 4 <= count, second + 4 <= count else { return false }
    return fourBytes(input, at: first, count: count) == fourBytes(input, at: second, count: count)
  }

  /// Four input bytes as one machine word. Byte order does not matter here:
  /// the value is only compared with values read the same way and hashed.
  private static func fourBytes(
    _ input: UnsafeBufferPointer<UInt8>,
    at index: Int,
    count: Int
  ) -> UInt32 {
    guard index >= 0, index + 4 <= count, let base = input.baseAddress else { return 0 }
    return UnsafeRawPointer(base + index).loadUnaligned(as: UInt32.self)
  }

  /// Appends one literals-and-match sequence.
  private static func appendSequence(
    _ input: UnsafeBufferPointer<UInt8>,
    literals: Range<Int>,
    offset: Int,
    matchLength: Int,
    output: inout [UInt8]
  ) {
    let literalLength = literals.count
    let matchCode = matchLength - 4
    output.append(UInt8(min(literalLength, 15) << 4 | min(matchCode, 15)))
    if literalLength >= 15 { appendLengthContinuation(literalLength - 15, output: &output) }
    output.append(contentsOf: input[literals])
    output.append(UInt8(offset & 0xFF))
    output.append(UInt8((offset >> 8) & 0xFF))
    if matchCode >= 15 { appendLengthContinuation(matchCode - 15, output: &output) }
  }

  /// Appends the final literal-only sequence.
  private static func appendLastLiterals(
    _ input: UnsafeBufferPointer<UInt8>,
    from anchor: Int,
    output: inout [UInt8]
  ) {
    let literalLength = input.count - anchor
    output.append(UInt8(min(literalLength, 15) << 4))
    if literalLength >= 15 { appendLengthContinuation(literalLength - 15, output: &output) }
    output.append(contentsOf: input[anchor...])
  }

  /// Appends a final literal-only sequence for a small input.
  private static func appendLastLiterals(_ source: [UInt8], output: inout [UInt8]) {
    output.append(UInt8(min(source.count, 15) << 4))
    if source.count >= 15 { appendLengthContinuation(source.count - 15, output: &output) }
    output.append(contentsOf: source)
  }

  /// Appends an extended length as runs of 255 followed by its remainder.
  private static func appendLengthContinuation(_ length: Int, output: inout [UInt8]) {
    var remainder = length
    while remainder >= 255 {
      output.append(255)
      remainder -= 255
    }
    output.append(UInt8(remainder))
  }
}

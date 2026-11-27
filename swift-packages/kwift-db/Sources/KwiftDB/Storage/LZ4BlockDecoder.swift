import Foundation

/// A pure-Swift decoder for one LZ4 raw block (the format `COMPRESSION_LZ4_RAW`
/// writes), for platforms without the `Compression` module. Stores written on
/// Apple platforms hold LZ4 blocks; this lets every platform read them.
///
/// A block is a run of sequences. Each starts with a token: its high four bits
/// are the literal length, its low four bits the match length minus four, and
/// a nibble of 15 continues in following bytes that each add up to 255. The
/// literals follow, then a two-byte little-endian match offset and the match
/// length's continuation bytes. The last sequence has literals only.
internal enum LZ4BlockDecoder {
  /// Decodes `source` into exactly `decodedLength` bytes, or nil when the
  /// block is malformed or does not decode to that length.
  static func decode(_ source: [UInt8], decodedLength: Int) -> [UInt8]? {
    var output = [UInt8]()
    output.reserveCapacity(decodedLength)
    var index = 0
    while index < source.count {
      let token = source[index]
      index += 1
      guard let literalLength = length(Int(token >> 4), source, &index),
            index + literalLength <= source.count,
            output.count + literalLength <= decodedLength else { return nil }
      output.append(contentsOf: source[index ..< index + literalLength])
      index += literalLength
      // The last sequence ends the block right after its literals.
      if index == source.count { break }
      guard index + 2 <= source.count else { return nil }
      let offset = Int(source[index]) | Int(source[index + 1]) << 8
      index += 2
      guard offset > 0, offset <= output.count,
            let extra = length(Int(token & 0x0F), source, &index) else { return nil }
      let matchLength = extra + 4
      guard output.count + matchLength <= decodedLength else { return nil }
      // Copy byte by byte: a match may overlap the bytes it is producing.
      let start = output.count - offset
      for position in 0 ..< matchLength {
        output.append(output[start + position])
      }
    }
    return output.count == decodedLength ? output : nil
  }

  /// A nibble length plus its continuation bytes when the nibble is 15.
  private static func length(_ nibble: Int, _ source: [UInt8], _ index: inout Int) -> Int? {
    guard nibble == 15 else { return nibble }
    var total = nibble
    while true {
      guard index < source.count else { return nil }
      let byte = source[index]
      index += 1
      total += Int(byte)
      if byte != 255 { return total }
    }
  }
}

import Foundation

// KCode builds alias Compression to the KCompression module, whose pure-Swift
// codec beats the system framework on every measured input. Where no
// Compression module exists (Linux), blocks are written raw and LZ4 blocks
// written elsewhere are read with `LZ4BlockDecoder`.
#if canImport(Compression)
  import Compression
#endif

/// The stored form of a KIRADB02 data block: a codec tag and its payload.
///
/// A stored block is one tag byte followed by its payload, then the block's
/// four-byte checksum, which the block's length does not include. Tag zero is
/// the block bytes themselves; tag one is the uncompressed length as a
/// variable-length number followed by one LZ4 raw block. A block that does not
/// shrink under LZ4 is stored raw.
internal enum BlockCompression {
  /// The stored block is the encoded block bytes unchanged.
  static let tagRaw: UInt8 = 0
  /// The stored block is an LZ4-compressed form of the encoded block bytes.
  static let tagLZ4: UInt8 = 1

  /// Encodes a finished data block for the table file.
  static func store(_ block: Data) -> Data {
    #if canImport(Compression)
      if let compressed = lz4(block) { return compressed }
    #endif
    var raw = Data()
    raw.append(tagRaw)
    raw.append(block)
    return raw
  }

  #if canImport(Compression)
  /// The LZ4 stored form, or nil when it would not be smaller than raw.
  private static func lz4(_ block: Data) -> Data? {
    let source = Array(block)
    if source.count > 1 {
      var compressed = [UInt8](repeating: 0, count: source.count)
      let written = source.withUnsafeBufferPointer { input in
        compressed.withUnsafeMutableBufferPointer { output in
          guard let source = input.baseAddress, let destination = output.baseAddress else { return 0 }
          return compression_encode_buffer(
            destination, output.count,
            source, input.count,
            nil, COMPRESSION_LZ4_RAW
          )
        }
      }
      // The tag and length take space too; keep the block raw unless the whole
      // stored form is smaller than the block itself.
      var prefix = Data()
      prefix.append(tagLZ4)
      BinaryWriter.appendLength(source.count, to: &prefix)
      if written > 0, prefix.count + written < source.count {
        prefix.append(contentsOf: compressed[0..<written])
        return prefix
      }
    }
    return nil
  }
  #endif

  /// Recovers a data block's encoded bytes from its stored form.
  static func load(_ stored: Data) throws -> Data {
    var reader = BinaryReader(stored)
    switch try reader.readByte() {
    case tagRaw:
      return try Data(reader.readBytes(count: stored.count - reader.offset))
    case tagLZ4:
      let rawLength = try reader.readLength()
      let compressed = try reader.readBytes(count: stored.count - reader.offset)
      #if !canImport(Compression)
        guard let decoded = LZ4BlockDecoder.decode(Array(compressed), decodedLength: rawLength) else {
          throw KwiftDBError.corruptStorage("compressed data block failed to decode")
        }
        return Data(decoded)
      #else
      var decoded = [UInt8](repeating: 0, count: rawLength)
      let count = compressed.withUnsafeBufferPointer { input in
        decoded.withUnsafeMutableBufferPointer { output in
          guard !compressed.isEmpty else { return rawLength == 0 ? 0 : -1 }
          guard let source = input.baseAddress, let destination = output.baseAddress else { return -1 }
          return compression_decode_buffer(
            destination, output.count,
            source, input.count,
            nil, COMPRESSION_LZ4_RAW
          )
        }
      }
      guard count == rawLength else {
        throw KwiftDBError.corruptStorage("compressed data block failed to decode")
      }
      return Data(decoded)
      #endif
    case let tag:
      throw KwiftDBError.corruptStorage("unknown data block codec tag \(tag)")
    }
  }
}

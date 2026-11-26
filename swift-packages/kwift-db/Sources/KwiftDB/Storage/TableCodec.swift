import Foundation

/// Binary encoding for sorted-table entries, block handles, and the footer.
///
/// Two table formats exist. `KIRADB01` writes each entry's key in full and
/// stores blocks uncompressed. `KIRADB02`, which every new table uses, writes
/// only the part of each key past the previous entry's shared prefix, stores
/// each block through ``BlockCompression``, and shortens the index's block
/// keys to separators between blocks. Both formats share the footer layout,
/// the index's field encoding, the Bloom-filter block, and the CRC-32C that
/// follows every block.
internal enum TableCodec {
  static let footerBytes = 24
  static let magicV1 = Array("KIRADB01".utf8)
  static let magicV2 = Array("KIRADB02".utf8)

  /// The table format a file's footer magic selects.
  internal enum Format: Sendable {
    /// `KIRADB01`: full keys and raw data blocks.
    case v1
    /// `KIRADB02`: prefix-compressed keys, compressed blocks, separator index keys.
    case v2
  }

  /// The format behind a footer's trailing magic bytes.
  static func format(magic: [UInt8]) throws -> Format {
    switch magic {
    case magicV1: return .v1
    case magicV2: return .v2
    default: throw KwiftDBError.corruptStorage("table footer magic or length is invalid")
    }
  }

  /// Appends a key version using length-prefixed key and value fields.
  static func append(_ entry: Entry, to data: inout Data) {
    BinaryWriter.appendLengthPrefixed(entry.key, to: &data)
    appendVersion(entry, to: &data)
  }

  /// Appends a key version, writing only the key bytes past the prefix it
  /// shares with the block's previous entry.
  static func append(_ entry: Entry, sharingPrefixWith previous: [UInt8], to data: inout Data) {
    var shared = 0
    let limit = min(previous.count, entry.key.count)
    while shared < limit, previous[shared] == entry.key[shared] { shared += 1 }
    BinaryWriter.appendLength(shared, to: &data)
    BinaryWriter.appendLength(entry.key.count - shared, to: &data)
    data.append(contentsOf: entry.key[shared...])
    appendVersion(entry, to: &data)
  }

  private static func appendVersion(_ entry: Entry, to data: inout Data) {
    BinaryWriter.append(entry.sequence, to: &data)
    switch entry.version {
    case .put(let value):
      data.append(1)
      BinaryWriter.appendLengthPrefixed(value, to: &data)
    case .delete:
      data.append(2)
    }
  }

  /// Reads one key version from a `KIRADB01` data block.
  static func readEntry(from reader: inout BinaryReader) throws -> Entry {
    let key = try reader.readLengthPrefixedBytes()
    return try readVersion(key: key, from: &reader)
  }

  /// Reads one key version from a `KIRADB02` data block, whose key continues
  /// the previous entry's key over their shared prefix.
  static func readEntry(from reader: inout BinaryReader, sharingPrefixWith previous: [UInt8]) throws -> Entry {
    let shared = try reader.readLength()
    guard shared <= previous.count else {
      throw KwiftDBError.invalidEncoding("entry shares more key than the previous entry has")
    }
    let key = Array(previous.prefix(shared)) + (try reader.readLengthPrefixedBytes())
    return try readVersion(key: key, from: &reader)
  }

  private static func readVersion(key: [UInt8], from reader: inout BinaryReader) throws -> Entry {
    let sequence = try reader.readVarint()
    switch try reader.readByte() {
    case 1:
      let value = try reader.readLengthPrefixedBytes()
      return Entry(key: key, sequence: sequence, version: .put(value))
    case 2:
      return Entry(key: key, sequence: sequence, version: .delete)
    case let kind:
      throw KwiftDBError.invalidEncoding("unknown sorted-table version kind \(kind)")
    }
  }

  /// The shortest separator at or after `lastKey` and before `nextFirstKey`.
  ///
  /// A `KIRADB02` index stores this separator instead of the block's full last
  /// key. Because it lies at or after the last key and strictly before the
  /// next block's first key, the block lookup that used the full key lands on
  /// the same block.
  static func separator(after lastKey: [UInt8], before nextFirstKey: [UInt8]) -> [UInt8] {
    var shared = 0
    let limit = min(lastKey.count, nextFirstKey.count)
    while shared < limit, lastKey[shared] == nextFirstKey[shared] { shared += 1 }
    guard shared < lastKey.count, shared < nextFirstKey.count,
          lastKey[shared] < 0xff, lastKey[shared] < nextFirstKey[shared]
    else { return lastKey }
    var key = Array(lastKey[...shared])
    key[shared] += 1
    return key
  }

  /// A short key after `lastKey`, for a table's final index entry.
  static func successor(of lastKey: [UInt8]) -> [UInt8] {
    guard let index = lastKey.firstIndex(where: { $0 < 0xff }) else { return lastKey }
    var key = Array(lastKey[...index])
    key[index] += 1
    return key
  }

  /// Appends a block's index key, offset, and content length to an index block.
  static func append(_ handle: BlockHandle, to data: inout Data) {
    BinaryWriter.appendLengthPrefixed(handle.lastKey, to: &data)
    BinaryWriter.append(DatabaseUInt(handle.offset), to: &data)
    BinaryWriter.append(DatabaseUInt(UInt64(handle.length)), to: &data)
  }

  /// Reads a block handle and ensures its fields fit this process and file API.
  static func readBlockHandle(from reader: inout BinaryReader) throws -> BlockHandle {
    let key = try reader.readLengthPrefixedBytes()
    let rawOffset = try reader.readVarint()
    let rawLength = try reader.readVarint()
    guard let offset = rawOffset.uint64Value, let length = rawLength.intValue else {
      throw KwiftDBError.invalidEncoding("sorted-table block handle is too large")
    }
    return BlockHandle(lastKey: key, offset: offset, length: length)
  }
}

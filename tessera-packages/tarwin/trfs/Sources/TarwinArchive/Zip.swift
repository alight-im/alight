import Synchronization

import TarwinReadOnlyFS

/// One node of a validated ZIP archive namespace.
///
/// `size` is the regular file's uncompressed byte length. Directories and
/// symbolic links report zero, matching the archive-server contract in which
/// link targets are metadata read through `linkTarget` rather than file data.
public struct ZipNode: ReadOnlyNode {
  /// Volume-local identity, final path-component name, regular-file byte
  /// size and directory classification exposed to the read-only server.
  public let id: UInt64, name: String, size: Int, directory: Bool
  /// Whether the ZIP creator metadata made this node a Unix symbolic link.
  /// Link target bytes are exposed only through ``ZipVolume/linkTarget(node:)``.
  public var symlink: Bool { kind == .symlink }

  fileprivate enum Kind {
    case file, directory, symlink
  }

  fileprivate let kind: Kind
  fileprivate let dataOffset: UInt64
  fileprivate let compressedBytes: UInt64
  fileprivate let uncompressedBytes: UInt64
  fileprivate let crc32: UInt32
  fileprivate let method: UInt16
}

private struct ZipComponent: Hashable {
  let parent: UInt64, bytes: [UInt8]
}

/// CRC-32 state for the ZIP polynomial, represented in the wire's bit order.
private struct ZipCRC32 {
  private var state: UInt32 = 0xffff_ffff

  private static let table: [UInt32] = (0...255).map { seed in
    var value = UInt32(seed)
    for _ in 0..<8 {
      value = value & 1 == 1 ? (value >> 1) ^ 0xedb8_8320 : value >> 1
    }
    return value
  }

  mutating func update(_ bytes: [UInt8]) {
    for byte in bytes {
      state = Self.table[Int((state ^ UInt32(byte)) & 0xff)] ^ (state >> 8)
    }
  }

  var value: UInt32 { state ^ 0xffff_ffff }
}

private func zip16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
  UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
}

private func zip32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
  UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
    | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

private func zip64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
  UInt64(zip32(bytes, offset)) | UInt64(zip32(bytes, offset + 4)) << 32
}

/// A bit source for the bit-little-endian raw DEFLATE stream used by ZIP.
private struct ZipBitReader {
  private let input: [UInt8]
  private var byte = 0
  private var bits: UInt32 = 0
  private var bitCount = 0

  init(_ input: [UInt8]) { self.input = input }

  mutating func bit() throws -> Int {
    try bits(1)
  }

  mutating func bits(_ count: Int) throws -> Int {
    guard count <= 24 else { throw VolumeError.invalidMedia }
    while bitCount < count {
      guard byte < input.count else { throw VolumeError.invalidMedia }
      bits |= UInt32(input[byte]) << bitCount
      byte += 1
      bitCount += 8
    }
    let result = Int(bits & ((UInt32(1) << count) - 1))
    bits >>= count
    bitCount -= count
    return result
  }

  mutating func alignByte() {
    let discard = bitCount & 7
    bits >>= discard
    bitCount -= discard
  }

  /// Finishes a raw DEFLATE stream at its final block. Bits left in the
  /// final byte are padding, but whole unread bytes inside the ZIP member's
  /// exact compressed length are trailing garbage rather than stream data.
  func finish() throws {
    guard bitCount < 8, byte == input.count else { throw VolumeError.invalidMedia }
  }

  mutating func storedBytes() throws -> (Int, Int) {
    guard bitCount & 7 == 0 else { throw VolumeError.invalidMedia }
    var prefix: [UInt8] = []
    while bitCount != 0 {
      prefix.append(UInt8(bits & 0xff))
      bits >>= 8
      bitCount -= 8
    }
    let neededFromInput = 4 - prefix.count
    guard byte + neededFromInput <= input.count else { throw VolumeError.invalidMedia }
    var header = prefix
    header.append(contentsOf: input[byte..<(byte + neededFromInput)])
    let length = Int(UInt16(header[0]) | UInt16(header[1]) << 8)
    let inverse = Int(UInt16(header[2]) | UInt16(header[3]) << 8)
    guard length ^ inverse == 0xffff else { throw VolumeError.invalidMedia }
    let consumedHeaderBytes = 4 - prefix.count
    guard byte + consumedHeaderBytes + length <= input.count else { throw VolumeError.invalidMedia }
    byte += consumedHeaderBytes
    return (byte, length)
  }

  mutating func consumeStored(_ length: Int) {
    byte += length
  }
}

/// Canonical Huffman decoding with at most fifteen bits per code, the raw
/// DEFLATE limit. Construction rejects over-subscribed code spaces rather
/// than making later input-dependent decoding ambiguous.
private struct ZipHuffman {
  private let counts: [Int]
  private let symbols: [UInt16]

  init(lengths: [Int]) throws {
    guard lengths.count <= 288, lengths.allSatisfy({ (0...15).contains($0) }) else {
      throw VolumeError.invalidMedia
    }
    var counts = [Int](repeating: 0, count: 16)
    for length in lengths where length != 0 { counts[length] += 1 }
    counts[0] = 0

    var left = 1
    for length in 1...15 {
      left <<= 1
      left -= counts[length]
      guard left >= 0 else { throw VolumeError.invalidMedia }
    }
    if left != 0 {
      // RFC 1951 permits one code of length one as the degenerate single-code
      // alphabet. Every other incomplete tree is malformed input.
      let used = counts[1...15].reduce(0, +)
      guard used == 1, counts[1] == 1 else { throw VolumeError.invalidMedia }
    }

    var offsets = [Int](repeating: 0, count: 17)
    for length in 1...15 { offsets[length + 1] = offsets[length] + counts[length] }
    var symbols = [UInt16](repeating: 0, count: lengths.count)
    for (symbol, length) in lengths.enumerated() where length != 0 {
      symbols[offsets[length]] = UInt16(symbol)
      offsets[length] += 1
    }
    self.counts = counts
    self.symbols = symbols
  }

  func decode(_ reader: inout ZipBitReader) throws -> Int {
    var code = 0, first = 0, index = 0
    for length in 1...15 {
      let bit = try reader.bit()
      code = (code << 1) | bit
      let count = counts[length]
      if code - first < count { return Int(symbols[index + code - first]) }
      index += count
      first = (first + count) << 1
    }
    throw VolumeError.invalidMedia
  }
}

private enum ZipInflate {
  private static let lengthBase = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
  ]
  private static let lengthExtra = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
  ]
  private static let distanceBase = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129,
    193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097,
    6145, 8193, 12289, 16385, 24577,
  ]
  private static let distanceExtra = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6,
    6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
  ]
  private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

  private static func fixedTrees() throws -> (ZipHuffman, ZipHuffman) {
    var literal = [Int](repeating: 8, count: 288)
    for index in 144...255 { literal[index] = 9 }
    for index in 256...279 { literal[index] = 7 }
    return (try ZipHuffman(lengths: literal), try ZipHuffman(lengths: [Int](repeating: 5, count: 32)))
  }

  private static func dynamicTrees(_ reader: inout ZipBitReader) throws -> (ZipHuffman, ZipHuffman?) {
    let literals = try reader.bits(5) + 257
    let distances = try reader.bits(5) + 1
    let codeLengths = try reader.bits(4) + 4
    guard literals <= 286, distances <= 32 else { throw VolumeError.invalidMedia }
    var lengths = [Int](repeating: 0, count: 19)
    for index in 0..<codeLengths {
      lengths[codeLengthOrder[index]] = try reader.bits(3)
    }
    let lengthTree = try ZipHuffman(lengths: lengths)
    var expanded: [Int] = []
    expanded.reserveCapacity(literals + distances)
    while expanded.count < literals + distances {
      let symbol = try lengthTree.decode(&reader)
      switch symbol {
      case 0...15:
        expanded.append(symbol)
      case 16:
        guard let previous = expanded.last else { throw VolumeError.invalidMedia }
        let repeatCount = try reader.bits(2) + 3
        guard expanded.count + repeatCount <= literals + distances else { throw VolumeError.invalidMedia }
        expanded += [Int](repeating: previous, count: repeatCount)
      case 17:
        let repeatCount = try reader.bits(3) + 3
        guard expanded.count + repeatCount <= literals + distances else { throw VolumeError.invalidMedia }
        expanded += [Int](repeating: 0, count: repeatCount)
      case 18:
        let repeatCount = try reader.bits(7) + 11
        guard expanded.count + repeatCount <= literals + distances else { throw VolumeError.invalidMedia }
        expanded += [Int](repeating: 0, count: repeatCount)
      default:
        throw VolumeError.invalidMedia
      }
    }
    let literalLengths = Array(expanded[..<literals])
    let distanceLengths = Array(expanded[literals...])
    // A dynamic block needs an end-of-block code; without it no terminal
    // state can be validated. RFC 1951 permits an empty distance alphabet
    // when the block contains only literals; a distance alphabet exists only
    // when at least one distance length is nonzero.
    guard literalLengths.count > 256, literalLengths[256] != 0 else {
      throw VolumeError.invalidMedia
    }
    let literalTree = try ZipHuffman(lengths: literalLengths)
    guard distanceLengths.contains(where: { $0 != 0 }) else { return (literalTree, nil) }
    return (literalTree, try ZipHuffman(lengths: distanceLengths))
  }

  /// Inflate a complete raw DEFLATE stream to exactly `expected` bytes.
  /// Extra compressed bits are damage because ZIP central directories carry
  /// exact compressed lengths and no following member shares this stream.
  static func inflate(_ input: [UInt8], expected: Int) throws -> [UInt8] {
    guard expected >= 0 else { throw VolumeError.tooLarge }
    var output: [UInt8] = []
    output.reserveCapacity(expected)
    var reader = ZipBitReader(input)
    while true {
      let final = try reader.bit()
      let type = try reader.bits(2)
      switch type {
      case 0:
        reader.alignByte()
        let (start, length) = try reader.storedBytes()
        guard output.count + length <= expected else { throw VolumeError.invalidMedia }
        output.append(contentsOf: input[start..<(start + length)])
        reader.consumeStored(length)
      case 1, 2:
        let trees: (ZipHuffman, ZipHuffman?)
        if type == 1 {
          let fixed = try fixedTrees()
          trees = (fixed.0, fixed.1)
        } else {
          trees = try dynamicTrees(&reader)
        }
        while true {
          let symbol = try trees.0.decode(&reader)
          if symbol < 256 {
            guard output.count < expected else { throw VolumeError.invalidMedia }
            output.append(UInt8(symbol))
          } else if symbol == 256 {
            break
          } else {
            guard (257...285).contains(symbol) else { throw VolumeError.invalidMedia }
            let lengthIndex = symbol - 257
            let lengthExtraBits = try reader.bits(lengthExtra[lengthIndex])
            let length = lengthBase[lengthIndex] + lengthExtraBits
            guard let distanceTree = trees.1 else { throw VolumeError.invalidMedia }
            let distanceSymbol = try distanceTree.decode(&reader)
            guard distanceSymbol < 30 else { throw VolumeError.invalidMedia }
            let distanceExtraBits = try reader.bits(distanceExtra[distanceSymbol])
            let distance = distanceBase[distanceSymbol] + distanceExtraBits
            guard distance <= output.count, output.count + length <= expected else {
              throw VolumeError.invalidMedia
            }
            for _ in 0..<length {
              output.append(output[output.count - distance])
            }
          }
        }
      default:
        throw VolumeError.invalidMedia
      }
      if final == 1 { break }
    }
    try reader.finish()
    guard output.count == expected else { throw VolumeError.invalidMedia }
    return output
  }
}

private struct ZipDataCacheState {
  var verified = Set<UInt64>()
  var inflatedID: UInt64?
  var inflatedBytes: [UInt8] = []
}

/// Cache state for immutable media data already authenticated during this
/// mount. ZIP CRCs are file-wide, so authentication itself is a whole-file
/// operation; caching makes later page reads of a deflated file proportional
/// to the bytes requested rather than repeatedly inflating its prefix.
private final class ZipDataCache {
  private let state = Mutex(ZipDataCacheState())

  /// Runs one stored member's whole-file authentication at most once for
  /// this mount. The authentication closure reads immutable media and may be
  /// large, so it is serialized with the cache state: concurrent first
  /// readers cannot duplicate a scan, and a media or CRC failure publishes
  /// no verified state.
  func authenticateStored(id: UInt64, _ body: () throws -> Void) throws {
    try state.withLock { state in
      guard !state.verified.contains(id) else { return }
      try body()
      state.verified.insert(id)
    }
  }

  /// Returns the member's cached authenticated inflation or runs `body` as
  /// the one serialized inflation for this mount. Keeping exactly one entry
  /// bounds memory while making repeated positioned reads of one compressed
  /// file independent of request count.
  func inflated(id: UInt64, _ body: () throws -> [UInt8]) throws -> [UInt8] {
    try state.withLock { state in
      if state.inflatedID == id { return state.inflatedBytes }
      let bytes = try body()
      state.inflatedID = id
      state.inflatedBytes = bytes
      state.verified.insert(id)
      return bytes
    }
  }
}

// The 128 high halves of IBM code page 437, in byte order. ZIP names without
// the UTF-8 flag use this encoding; converting at mount keeps path validation
// and wire names in the Unicode form Tarwin serves.
private let zipCP437High: [Unicode.Scalar] = Array(
  "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■ "
  .unicodeScalars)

private func zipDecodedComponent(_ input: [UInt8], utf8: Bool) throws -> String {
  if utf8 {
    guard let name = String(validating: input, as: UTF8.self) else { throw VolumeError.invalidName }
    return name
  }
  var scalars = String.UnicodeScalarView()
  for byte in input {
    if byte < 128 {
      scalars.append(Unicode.Scalar(byte))
    } else {
      scalars.append(zipCP437High[Int(byte) - 128])
    }
  }
  return String(scalars)
}

private func zipValidComponent(_ raw: [UInt8], utf8: Bool) throws -> String {
  let name = try zipDecodedComponent(raw, utf8: utf8)
  let bytes = Array(name.utf8)
  guard (1...255).contains(bytes.count), name != ".", name != "..",
    raw.allSatisfy({ $0 >= 32 && $0 != 47 && $0 != 127 })
  else { throw VolumeError.invalidName }
  return name
}

private func zipModeType(_ externalAttributes: UInt32) -> UInt32 {
  (externalAttributes >> 16) & 0o170000
}

/// Whether a ZIP creator-system value uses Unix mode bits in the high half
/// of external attributes. The same bytes mean DOS/Windows attributes for
/// creator system zero, so interpreting them without this check can invent a
/// symbolic link or directory from unrelated host metadata.
private func zipUsesUnixExternalAttributes(_ versionMadeBy: UInt16) -> Bool {
  let system = versionMadeBy >> 8
  return system == 3 || system == 19
}

/// Read-only ZIP archive files, directories and Unix symbolic links.
///
/// The mount validates the end and central directory records, ZIP64 shape,
/// entry paths, local-header placement, flag meanings, compression method
/// and non-overlapping structural/data extents before admitting the
/// namespace. Regular files use method 0 (stored) or 8 (raw DEFLATE). A
/// streaming data descriptor is validated exactly against the central
/// record's CRC and sizes. Both signed and unsigned descriptors are
/// accepted; classic streaming members carry zero local sizes and ZIP64
/// streaming members prove their wide descriptor through the local size
/// sentinels and zeroed ZIP64 size placeholders. Encrypted, multi-disk,
/// sparse, patched, strong-encrypted, reserved-flag and otherwise
/// transformed entries are damage rather than
/// flattened into ordinary files. CRC-32 authentication is whole-file and
/// happens before bytes or link targets of that file are served. Stored
/// files then read directly from immutable media. Deflated files retain one
/// authenticated inflation in the mount's bounded cache, which is what makes
/// page-sized sequential or repeated reads of that file independent of the
/// number of prior requests.
///
/// ZIP names marked UTF-8 must validate as UTF-8. Names without that flag
/// are decoded as IBM code page 437 as the format specifies. Absolute paths,
/// empty components, dot and dot-dot components, control bytes, duplicates
/// and file-as-directory collisions are rejected before any lookup can use
/// them. Unix symlink entries are recognized from the external attributes;
/// their target bytes are exact archive bytes, never resolved or extracted
/// by the archive server.
public struct ZipVolume<M: VolumeMedia>: ReadOnlyVolume {
  /// Synthetic root of the archive namespace. ZIP itself has no root object.
  public let root: UInt64 = 1
  /// Maximum UTF-8 bytes in one served component, matching the A.5 contract.
  public static var maxNameBytes: UInt32 { 255 }
  /// Immutable volume statistics derived from archive byte length and the
  /// mount-time namespace population.
  public let geometry: ReadOnlyVolumeGeometry
  /// Composition resource bound for one compressed member's inflated bytes.
  public let maximumInflatedFileBytes: UInt64
  private let media: M, nodes: [ZipNode], children: [ZipComponent: UInt64],
    order: [UInt64: [UInt64]]
  private let cache = ZipDataCache()

  /// Parse and validate `media` as one immutable single-disk ZIP archive.
  /// Validation rejects overlapping local-member, central-directory, ZIP64
  /// and end-record extents while leaving inert padding such as a
  /// self-extracting prefix uninterpreted. `maximumInflatedFileBytes` is the
  /// composition's resource bound for a compressed file representation;
  /// larger deflate members fail `tooLarge` rather than causing unbounded
  /// memory use. Stored members do not need inflation and are not subject to
  /// that compressed-file cache bound.
  public init(_ media: M, maximumInflatedFileBytes: UInt64 = 256 * 1024 * 1024) throws {
    self.maximumInflatedFileBytes = maximumInflatedFileBytes
    let length = media.byteCount
    guard length >= 22 else { throw VolumeError.invalidMedia }
    func read(_ at: UInt64, _ count: Int) throws -> [UInt8] {
      guard at <= length, UInt64(count) <= length - at else { throw VolumeError.invalidMedia }
      guard let bytes = media.read(at: at, count: count), bytes.count == count else {
        throw VolumeError.io
      }
      return bytes
    }

    let scanBytes = Int(min(length, 22 + 65_535))
    let scanOffset = length - UInt64(scanBytes)
    let tail = try read(scanOffset, scanBytes)
    var end: [UInt8]?
    var index = tail.count - 22
    while index >= 0 {
      if zip32(tail, index) == 0x0605_4b50 {
        let comment = Int(zip16(tail, index + 20))
        if index + 22 + comment == tail.count {
          end = Array(tail[index..<(index + 22)])
          break
        }
      }
      index -= 1
    }
    guard let eocd = end else { throw VolumeError.invalidMedia }
    let eocdOffset = scanOffset + UInt64(index)

    var centralEntries = UInt64(zip16(eocd, 10))
    var centralBytes = UInt64(zip32(eocd, 12))
    var centralOffset = UInt64(zip32(eocd, 16))
    let needsZip64 = zip16(eocd, 4) == 0xffff || zip16(eocd, 6) == 0xffff
      || zip16(eocd, 8) == 0xffff || zip16(eocd, 10) == 0xffff
      || zip32(eocd, 12) == 0xffff_ffff || zip32(eocd, 16) == 0xffff_ffff
    guard zip16(eocd, 4) == 0, zip16(eocd, 6) == 0, zip16(eocd, 8) == zip16(eocd, 10)
    else { throw VolumeError.invalidMedia }

    var extents: [(start: UInt64, end: UInt64)] = []
    if needsZip64 {
      guard eocdOffset >= 20 else { throw VolumeError.invalidMedia }
      let locatorBytes = try read(eocdOffset - 20, 20)
      guard zip32(locatorBytes, 0) == 0x0706_4b50, zip32(locatorBytes, 4) == 0,
        zip32(locatorBytes, 16) == 1
      else { throw VolumeError.invalidMedia }
      extents.append((start: eocdOffset - 20, end: eocdOffset))
      let recordOffset = zip64(locatorBytes, 8)
      guard recordOffset <= length, 56 <= length - recordOffset else { throw VolumeError.invalidMedia }
      let record = try read(recordOffset, 56)
      let recordBytes = zip64(record, 4)
      guard zip32(record, 0) == 0x0606_4b50, recordBytes >= 44,
        recordBytes <= length - recordOffset - 12,
        zip16(record, 14) <= 45,
        zip32(record, 16) == 0, zip32(record, 20) == 0,
        zip64(record, 24) == zip64(record, 32)
      else { throw VolumeError.invalidMedia }
      extents.append((start: recordOffset, end: recordOffset + 12 + recordBytes))
      centralEntries = zip64(record, 32)
      centralBytes = zip64(record, 40)
      centralOffset = zip64(record, 48)
    }
    guard centralEntries <= 65_536, centralOffset <= length, centralBytes <= length - centralOffset,
      centralOffset + centralBytes <= eocdOffset
    else { throw VolumeError.invalidMedia }
    extents.append((start: centralOffset, end: centralOffset + centralBytes))
    extents.append((start: eocdOffset, end: length))

    var nodes = [ZipNode(id: 1, name: "", size: 0, directory: true, kind: .directory,
      dataOffset: 0, compressedBytes: 0, uncompressedBytes: 0, crc32: 0, method: 0)]
    var children: [ZipComponent: UInt64] = [:]
    var order: [UInt64: [UInt64]] = [:]
    var explicit = Set<UInt64>()
    var at = centralOffset
    let centralEnd = centralOffset + centralBytes

    for _ in 0..<centralEntries {
      guard at <= centralEnd, UInt64(46) <= centralEnd - at else { throw VolumeError.invalidMedia }
      let header = try read(at, 46)
      guard zip32(header, 0) == 0x0201_4b50 else { throw VolumeError.invalidMedia }
      let versionMadeBy = zip16(header, 4)
      let versionNeeded = zip16(header, 6)
      let flags = zip16(header, 8)
      let method = zip16(header, 10)
      let crc = zip32(header, 16)
      var compressed = UInt64(zip32(header, 20))
      var uncompressed = UInt64(zip32(header, 24))
      let nameBytes = Int(zip16(header, 28))
      let extraBytes = Int(zip16(header, 30))
      let commentBytes = Int(zip16(header, 32))
      let external = zip32(header, 38)
      var localOffset = UInt64(zip32(header, 42))
      // Only deflate strength bits 1/2, streaming-descriptor bit 3 and UTF-8
      // marker bit 11 are representation-independent metadata. Encryption,
      // enhanced/patched compression, strong encryption, masked local values
      // and undefined/reserved flag bits change or obscure the byte contract
      // this immutable view validates, so they are damage rather than a
      // partial interpretation.
      guard zip16(header, 34) == 0, nameBytes != 0,
        versionNeeded <= 45,
        flags & ~UInt16(0x080e) == 0,
        method == 0 || method == 8
      else { throw VolumeError.invalidMedia }
      let usesDataDescriptor = flags & 0x0008 != 0
      let variableBytes = nameBytes + extraBytes + commentBytes
      guard UInt64(variableBytes) <= centralEnd - at - 46 else { throw VolumeError.invalidMedia }
      let variable = try read(at + 46, variableBytes)
      let rawName = Array(variable[..<nameBytes])
      let extra = Array(variable[nameBytes..<(nameBytes + extraBytes)])
      at += 46 + UInt64(variableBytes)

      var extraAt = 0
      while extraAt < extra.count {
        guard extraAt + 4 <= extra.count else { throw VolumeError.invalidMedia }
        let tag = zip16(extra, extraAt)
        let size = Int(zip16(extra, extraAt + 2))
        extraAt += 4
        guard size <= extra.count - extraAt else { throw VolumeError.invalidMedia }
        if tag == 0x0001 {
          var zip64At = extraAt
          let zip64End = extraAt + size
          func zip64Field() throws -> UInt64? {
            guard zip64At + 8 <= zip64End else { return nil }
            let value = zip64(extra, zip64At)
            zip64At += 8
            return value
          }
          if uncompressed == 0xffff_ffff {
            guard let value = try zip64Field() else { throw VolumeError.invalidMedia }
            uncompressed = value
          }
          if compressed == 0xffff_ffff {
            guard let value = try zip64Field() else { throw VolumeError.invalidMedia }
            compressed = value
          }
          if localOffset == 0xffff_ffff {
            guard let value = try zip64Field() else { throw VolumeError.invalidMedia }
            localOffset = value
          }
        }
        extraAt += size
      }

      // A sentinel left after its ZIP64 extra field means the archive named
      // a large value without supplying the replacement field. It is not a
      // small-file guess, even when the sentinel happens to compare equal in
      // the classic stored-entry size rule.
      guard uncompressed != 0xffff_ffff, compressed != 0xffff_ffff,
        localOffset != 0xffff_ffff
      else { throw VolumeError.invalidMedia }

      let utf8 = flags & 0x0800 != 0
      var path = rawName
      let namesDirectory = path.last == 47
      if namesDirectory { path.removeLast() }
      // Dot components are never normalized away. `./x` is as ambiguous as
      // `x/./y` in an archive namespace and must reject rather than silently
      // aliasing `x`.
      guard !path.isEmpty, !path.starts(with: [47]) else { throw VolumeError.invalidName }
      let parts = path.split(separator: 47, omittingEmptySubsequences: false)
      guard parts.count <= 64 else { throw VolumeError.invalidName }
      let modeType = zipUsesUnixExternalAttributes(versionMadeBy) ? zipModeType(external) : 0
      let symlink = modeType == 0o120000
      let directory = namesDirectory || modeType == 0o040000
      guard !directory || !symlink, !directory || uncompressed == 0,
        !symlink || (1...4096).contains(uncompressed)
      else { throw VolumeError.invalidMedia }
      if method == 8 {
        guard uncompressed <= maximumInflatedFileBytes,
          compressed <= maximumInflatedFileBytes
        else { throw VolumeError.tooLarge }
      } else {
        guard compressed == uncompressed else { throw VolumeError.invalidMedia }
      }
      guard uncompressed <= UInt64(Int.max), compressed <= UInt64(Int.max) else {
        throw VolumeError.tooLarge
      }

      // Every central entry has a corresponding local header. The central
      // record is authoritative for sizes and CRC. Without descriptor flag 3
      // the local fields are commitments of the same facts. A classic
      // streaming member carries zero local sizes; the ZIP64 streaming form
      // instead carries its self-describing size sentinels. The descriptor
      // immediately after compressed data carries the commitment either way.
      guard localOffset <= length, UInt64(30) <= length - localOffset else {
        throw VolumeError.invalidMedia
      }
      let local = try read(localOffset, 30)
      guard zip32(local, 0) == 0x0403_4b50, zip16(local, 4) == versionNeeded,
        zip16(local, 6) == flags, zip16(local, 8) == method
      else { throw VolumeError.invalidMedia }
      let localCRC = zip32(local, 14)
      let localCompressedField = zip32(local, 18)
      let localUncompressedField = zip32(local, 22)
      if usesDataDescriptor {
        let classicZeroes = localCompressedField == 0 && localUncompressedField == 0
        let zip64Sentinels = localCompressedField == 0xffff_ffff
          && localUncompressedField == 0xffff_ffff
        guard localCRC == 0, classicZeroes || zip64Sentinels else {
          throw VolumeError.invalidMedia
        }
      } else {
        guard localCRC == crc else { throw VolumeError.invalidMedia }
      }
      let localNameBytes = Int(zip16(local, 26))
      let localExtraBytes = Int(zip16(local, 28))
      let localVariable = UInt64(localNameBytes + localExtraBytes)
      guard localVariable <= length - localOffset - 30 else { throw VolumeError.invalidMedia }
      let localVariableBytes = try read(localOffset + 30, Int(localVariable))
      guard localNameBytes == nameBytes,
        Array(localVariableBytes[..<localNameBytes]) == rawName
      else { throw VolumeError.invalidMedia }
      // Local extra fields are structural bytes either way. Walk their
      // bounds once, validate the streaming ZIP64 width evidence or, for a
      // non-descriptor member, resolve any size sentinels in their fixed
      // order.
      let localExtra = Array(localVariableBytes[localNameBytes...])
      var localCompressed = UInt64(zip32(local, 18))
      var localUncompressed = UInt64(zip32(local, 22))
      var localExtraAt = 0
      var zip64StreamingDescriptor = false
      while localExtraAt < localExtra.count {
        guard localExtraAt + 4 <= localExtra.count else { throw VolumeError.invalidMedia }
        let tag = zip16(localExtra, localExtraAt)
        let size = Int(zip16(localExtra, localExtraAt + 2))
        localExtraAt += 4
        guard size <= localExtra.count - localExtraAt else { throw VolumeError.invalidMedia }
        if tag == 0x0001 {
          if usesDataDescriptor {
            // A streaming writer cannot rewrite the local header once the
            // compressed length is known. The self-describing ZIP64 spelling
            // therefore uses the two size sentinels and carries zero size
            // placeholders in exactly the two mandatory local ZIP64 fields;
            // their real values arrive only in the wide descriptor. Without
            // that evidence a reader cannot know the descriptor's width while
            // streaming, so it is not a valid ZIP64 bit-3 member here.
            guard localCompressedField == 0xffff_ffff,
              localUncompressedField == 0xffff_ffff,
              size == 16,
              zip64(localExtra, localExtraAt) == 0,
              zip64(localExtra, localExtraAt + 8) == 0,
              !zip64StreamingDescriptor
            else { throw VolumeError.invalidMedia }
            zip64StreamingDescriptor = true
          } else if localCompressed == 0xffff_ffff || localUncompressed == 0xffff_ffff {
            var zip64At = localExtraAt
            let zip64End = localExtraAt + size
            func zip64Field() throws -> UInt64? {
              guard zip64At + 8 <= zip64End else { return nil }
              let value = zip64(localExtra, zip64At)
              zip64At += 8
              return value
            }
            if localUncompressed == 0xffff_ffff {
              guard let value = try zip64Field() else { throw VolumeError.invalidMedia }
              localUncompressed = value
            }
            if localCompressed == 0xffff_ffff {
              guard let value = try zip64Field() else { throw VolumeError.invalidMedia }
              localCompressed = value
            }
          }
        }
        localExtraAt += size
      }
      if usesDataDescriptor {
        let zip64Sentinels = localCompressedField == 0xffff_ffff
          && localUncompressedField == 0xffff_ffff
        guard zip64StreamingDescriptor == zip64Sentinels else { throw VolumeError.invalidMedia }
      } else {
        guard localCompressed == compressed, localUncompressed == uncompressed else {
          throw VolumeError.invalidMedia
        }
      }
      let dataOffset = localOffset + 30 + localVariable
      guard compressed <= length - dataOffset else { throw VolumeError.invalidMedia }
      let dataEnd = dataOffset + compressed
      var memberEnd = dataEnd
      if usesDataDescriptor {
        // APPNOTE 4.3.9: the descriptor is byte-aligned and immediate. Its
        // sizes are classic width unless the local record proved the
        // self-describing ZIP64 streaming form, in which case they are eight
        // bytes each. The signature is optional. Because an unsigned CRC can
        // accidentally equal the signature value, prefer the explicitly
        // signed interpretation when it validates and otherwise try the
        // unsigned one; either way the values must be exactly the central
        // commitments, never advisory copies or trailing guesses.
        let probeCount = Int(min(UInt64(24), length - dataEnd))
        let probe = try read(dataEnd, probeCount)
        func descriptorLength(from start: Int) -> Int? {
          let sizeWidth = zip64StreamingDescriptor ? 16 : 8
          let needed = start + 4 + sizeWidth
          guard needed <= probe.count, zip32(probe, start) == crc else { return nil }
          if zip64StreamingDescriptor {
            guard zip64(probe, start + 4) == compressed,
              zip64(probe, start + 12) == uncompressed
            else { return nil }
          } else {
            guard UInt64(zip32(probe, start + 4)) == compressed,
              UInt64(zip32(probe, start + 8)) == uncompressed
            else { return nil }
          }
          return needed
        }
        let descriptorBytes: Int
        if probe.count >= 4, zip32(probe, 0) == 0x0807_4b50,
          let signed = descriptorLength(from: 4)
        {
          descriptorBytes = signed
        } else if let unsigned = descriptorLength(from: 0) {
          descriptorBytes = unsigned
        } else {
          throw VolumeError.invalidMedia
        }
        memberEnd += UInt64(descriptorBytes)
      }
      extents.append((start: localOffset, end: memberEnd))

      var parent: UInt64 = 1
      for (partIndex, part) in parts.enumerated() {
        let rawComponent = Array(part)
        let componentName = try zipValidComponent(rawComponent, utf8: utf8)
        let lookupName = Array(componentName.utf8)
        let end = partIndex + 1 == parts.count
        let key = ZipComponent(parent: parent, bytes: lookupName)
        let id: UInt64
        if let existing = children[key] {
          guard nodes[Int(existing) - 1].directory, !end || directory else {
            throw VolumeError.invalidMedia
          }
          id = existing
        } else {
          // At most 65,536 central entries plus the synthetic root. Implicit
          // parents only share entries already counted in that bound.
          guard nodes.count < 65_537 else { throw VolumeError.tooLarge }
          id = UInt64(nodes.count) + 1
          let nodeDirectory = !end || directory
          let kind: ZipNode.Kind = nodeDirectory ? .directory : (symlink ? .symlink : .file)
          let size = kind == .file ? Int(uncompressed) : 0
          nodes.append(ZipNode(
            id: id, name: componentName, size: size, directory: nodeDirectory,
            kind: kind, dataOffset: dataOffset, compressedBytes: compressed,
            uncompressedBytes: uncompressed, crc32: crc, method: method))
          children[key] = id
          order[parent, default: []].append(id)
        }
        if end {
          guard explicit.insert(id).inserted else { throw VolumeError.invalidMedia }
        }
        parent = id
      }
    }
    guard at == centralEnd else { throw VolumeError.invalidMedia }

    // ZIP permits inert padding such as a self-extracting prefix, but two
    // structural extents may not share a byte. Validate the half-open local
    // member, central-directory, ZIP64 and end records as intervals; gaps
    // remain ignored padding, never interpreted content.
    let orderedExtents = extents.sorted { left, right in
      if left.start != right.start { return left.start < right.start }
      return left.end < right.end
    }
    for index in 1..<orderedExtents.count {
      guard orderedExtents[index - 1].end <= orderedExtents[index].start else {
        throw VolumeError.invalidMedia
      }
    }

    guard let geometry = ReadOnlyVolumeGeometry(
      blockBytes: 512, totalBlocks: max(1, (length + 511) / 512), freeBlocks: 0,
      totalNodes: UInt64(nodes.count))
    else { throw VolumeError.invalidMedia }
    self.geometry = geometry
    self.media = media
    self.nodes = nodes
    self.children = children
    self.order = order
  }

  /// Return the validated metadata of one volume-local node. Node numbers
  /// are stable for this mount only; they are indices into the namespace
  /// built while the central directory was authenticated, not ZIP offsets or
  /// capabilities.
  public func node(_ id: UInt64) throws -> ZipNode {
    guard id > 0, id <= UInt64(nodes.count) else { throw VolumeError.notFound }
    return nodes[Int(id) - 1]
  }

  /// Return the child at one zero-based enumeration index, or nil at the
  /// end. Enumeration order is central-directory insertion order within the
  /// validated immutable namespace and carries no semantic ordering contract.
  public func entry(parent: UInt64, index: UInt64) throws -> ZipNode? {
    guard try node(parent).directory else { throw VolumeError.notDirectory }
    guard let ids = order[parent], index < UInt64(ids.count) else { return nil }
    return try node(ids[Int(index)])
  }

  /// Resolve exactly one UTF-8 name component in `parent` through the
  /// mount-time index. Lookup reads no media: malformed or absent names fail
  /// before I/O, and archive damage discovered at mount had already rejected
  /// the volume rather than being converted into absence.
  public func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64 {
    guard try node(parent).directory else { throw VolumeError.notDirectory }
    guard (1...255).contains(name.count), name != [46], name != [46, 46],
      name.allSatisfy({ $0 >= 32 && $0 != 47 && $0 != 127 })
    else { throw VolumeError.invalidName }
    guard let id = children[ZipComponent(parent: parent, bytes: name)] else {
      throw VolumeError.notFound
    }
    return id
  }

  private func read(_ at: UInt64, count: Int) throws -> [UInt8] {
    guard let bytes = media.read(at: at, count: count), bytes.count == count else {
      throw VolumeError.io
    }
    return bytes
  }

  private func verifyStored(_ file: ZipNode) throws {
    guard file.method == 0 else { throw VolumeError.invalidMedia }
    try cache.authenticateStored(id: file.id) {
      var crc = ZipCRC32()
      var offset = file.dataOffset
      var remaining = file.compressedBytes
      while remaining != 0 {
        let amount = Int(min(UInt64(1024 * 1024), remaining))
        let bytes = try read(offset, count: amount)
        crc.update(bytes)
        offset += UInt64(amount)
        remaining -= UInt64(amount)
      }
      guard crc.value == file.crc32 else { throw VolumeError.invalidMedia }
    }
  }

  private func inflated(_ file: ZipNode) throws -> [UInt8] {
    guard file.method == 8, file.uncompressedBytes <= maximumInflatedFileBytes,
      file.compressedBytes <= maximumInflatedFileBytes
    else {
      throw VolumeError.tooLarge
    }
    return try cache.inflated(id: file.id) {
      let compressedCount = Int(file.compressedBytes)
      let compressed = try read(file.dataOffset, count: compressedCount)
      let bytes = try ZipInflate.inflate(compressed, expected: Int(file.uncompressedBytes))
      var crc = ZipCRC32()
      crc.update(bytes)
      guard crc.value == file.crc32 else { throw VolumeError.invalidMedia }
      return bytes
    }
  }

  private func contents(_ file: ZipNode) throws -> [UInt8] {
    if file.method == 8 { return try inflated(file) }
    try verifyStored(file)
    return try read(file.dataOffset, count: Int(file.compressedBytes))
  }

  /// Return the exact archived target bytes of a symbolic link, or nil for
  /// any non-link node. The bytes are authenticated against the member CRC
  /// before first use and are never interpreted as a host path or followed by
  /// this volume.
  public func linkTarget(node id: UInt64) throws -> [UInt8]? {
    let file = try node(id)
    guard file.symlink else { return nil }
    return try contents(file)
  }

  /// Read up to `count` bytes at `offset`, short only at end of file. The
  /// member's whole-file CRC is authenticated before the first byte or link
  /// target is served; a later CRC, media or inflation failure throws rather
  /// than exposing zeros or a prefix as successful file data. Stored members
  /// then read their immutable media range directly, while deflate members
  /// use the mount's one-entry authenticated inflation cache.
  public func bytes(node id: UInt64, offset: UInt64, count: Int) throws -> [UInt8] {
    let file = try node(id)
    guard !file.directory else { throw VolumeError.isDirectory }
    guard (0...(1 << 20)).contains(count) else { throw VolumeError.tooLarge }
    guard offset < UInt64(file.size), count > 0 else { return [] }
    let amount = Int(min(UInt64(count), UInt64(file.size) - offset))
    if file.method == 0 {
      try verifyStored(file)
      return try read(file.dataOffset + offset, count: amount)
    }
    let bytes = try inflated(file)
    return Array(bytes[Int(offset)..<(Int(offset) + amount)])
  }
}

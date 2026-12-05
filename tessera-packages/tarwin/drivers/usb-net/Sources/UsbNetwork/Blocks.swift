// NCM transfer blocks (CDC NCM 1.0, section 3). A block (NTB) is a header
// (NTH), one or more datagram pointer tables (NDP) and the Ethernet frames
// the tables point at. The driver speaks both the 16-bit format every NCM
// function has to support and the 32-bit format functions use for larger
// blocks, with or without the frame check sequences an NDP's signature
// announces.

// The frame check sequence of IEEE 802.3: CRC-32 with its reflected
// polynomial, initial and final complement, transmitted least significant
// byte first. Padding before it is part of the frame it covers.
private let networkFrameCheckTable: [UInt32] = (0...255).map { byte in
  var value = UInt32(byte)
  for _ in 0..<8 {
    value = value & 1 == 0 ? value >> 1 : (value >> 1) ^ 0xedb8_8320
  }
  return value
}

private func networkFrameCheck(_ bytes: ArraySlice<UInt8>) -> UInt32 {
  var check: UInt32 = 0xffff_ffff
  for byte in bytes {
    check = networkFrameCheckTable[Int((check ^ UInt32(byte)) & 0xff)] ^ (check >> 8)
  }
  return check ^ 0xffff_ffff
}

private func word(_ bytes: [UInt8], _ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
private func long(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
    | UInt32(bytes[at + 3]) << 24
}
private func longAt(_ bytes: [UInt8], _ at: Int) -> Int {
  let value = long(bytes, at)
  return UInt64(value) <= UInt64(Int.max) ? Int(value) : Int.max
}

/// The transfer-block format a function and a block use.
public enum NetworkBlockFormat: Equatable, Sendable {
  /// NTH16/NDP16: sixteen-bit block lengths, table offsets and frame pointers.
  case sixteen
  /// NTH32/NDP32: thirty-two-bit lengths, offsets and pointers.
  case thirtyTwo

  /// The value SET_NTB_FORMAT takes (NCM 1.0, 6.2.5).
  public var selection: UInt16 { self == .sixteen ? 0 : 1 }
  var headerBytes: Int { self == .sixteen ? 12 : 16 }
  var tableHeaderBytes: Int { self == .sixteen ? 8 : 16 }
  var entryBytes: Int { self == .sixteen ? 4 : 8 }
  var maximumBlockBytes: UInt64 { self == .sixteen ? 0xffff : 0xffff_ffff }
}

/// What GET_NTB_PARAMETERS answers (NCM 1.0, table 6-3).
public struct NetworkBlockParameters: Equatable, Sendable {
  /// The largest block the function sends, unless told a smaller size.
  public let inMaxBytes: UInt32
  /// The largest block the function takes.
  public let outMaxBytes: UInt32
  /// A frame's payload (what follows its 14-byte header) sits at an offset
  /// that leaves `outRemainder` when divided by `outDivisor`.
  public let outDivisor: Int
  public let outRemainder: Int
  /// A pointer table sits at a multiple of this.
  public let outAlignment: Int
  /// Most frames in one block; zero when the function sets no limit.
  public let outMaxDatagrams: Int
  /// `bmNtbFormatsSupported`: bit zero NTB-16, bit one NTB-32.
  public let formats: UInt16

  /// Nil when the answer is short, supports neither transfer-block format,
  /// or gives an alignment no block could satisfy.
  public init?(_ bytes: [UInt8]) {
    guard bytes.count >= 28, word(bytes, 0) >= 28 else { return nil }
    formats = UInt16(word(bytes, 2))
    inMaxBytes = long(bytes, 4)
    outMaxBytes = long(bytes, 16)
    outDivisor = word(bytes, 20)
    outRemainder = word(bytes, 22)
    outAlignment = word(bytes, 24)
    outMaxDatagrams = word(bytes, 26)
    guard formats & 3 != 0, inMaxBytes >= 2048, outMaxBytes >= 2048, outDivisor > 0,
      outRemainder < outDivisor, outAlignment >= 4, outAlignment & (outAlignment - 1) == 0
    else { return nil }
  }

  public var supports16BitBlocks: Bool { formats & 1 != 0 }
  public var supports32BitBlocks: Bool { formats & 2 != 0 }

  /// The format this host prefers. NTB-16 is the interoperable initial
  /// format and reaches every block size this driver puts in a lane, so the
  /// wider format is selected only for a function without NTB-16.
  public var preferredFormat: NetworkBlockFormat {
    supports16BitBlocks ? .sixteen : .thirtyTwo
  }
}

/// Builds one block for the function from frames, as many as fit.
public struct NetworkBlockWriter {
  private let parameters: NetworkBlockParameters
  private let format: NetworkBlockFormat
  private let capacity: Int
  private let packetBytes: Int
  private let frameChecks: Bool
  private var body: [UInt8]
  private var entries: [(offset: Int, length: Int)] = []

  /// `limit` is the most bytes the caller can send in one transfer and
  /// `packetBytes` the bulk endpoint's packet size. With `frameChecks`,
  /// every datagram is padded to the 802.3 minimum before its CRC-32 and
  /// the NDP says so.
  public init(
    parameters: NetworkBlockParameters, limit: Int, packetBytes: Int,
    format: NetworkBlockFormat = .sixteen, frameChecks: Bool = false
  ) {
    self.parameters = parameters
    self.format = format
    self.packetBytes = max(1, packetBytes)
    self.frameChecks = frameChecks
    let wireLimit = min(UInt64(parameters.outMaxBytes), format.maximumBlockBytes)
    let most = min(UInt64(max(0, limit)), wireLimit)
    // A block shorter than the function's largest ends with a short
    // packet; one byte is kept so a block that would end on a packet
    // boundary can be made one longer.
    let bounded = most < UInt64(parameters.outMaxBytes) && most != 0 ? most - 1 : most
    capacity = Int(min(bounded, UInt64(Int.max)))
    body = [UInt8](repeating: 0, count: format.headerBytes)
    body.reserveCapacity(max(format.headerBytes, min(capacity, 1 << 20)))
  }

  public var isEmpty: Bool { entries.isEmpty }
  public var frameCount: Int { entries.count }

  private func tableBytes(entryCount: Int) -> Int {
    format.tableHeaderBytes + format.entryBytes * (entryCount + 1)
  }

  private func wireLength(_ length: Int) -> Int {
    frameChecks ? max(length, 60) + 4 : length
  }

  private func placement(_ length: Int) -> (offset: Int, total: Int)? {
    if parameters.outMaxDatagrams != 0, entries.count >= parameters.outMaxDatagrams { return nil }
    // The payload begins 14 bytes into the frame.
    let divisor = parameters.outDivisor
    let wanted = ((parameters.outRemainder - 14) % divisor + divisor) % divisor
    let offset = body.count + ((wanted - body.count % divisor) % divisor + divisor) % divisor
    let end = offset + wireLength(length)
    let table = (end + parameters.outAlignment - 1) & ~(parameters.outAlignment - 1)
    let total = table + tableBytes(entryCount: entries.count + 1)
    return total <= capacity ? (offset, total) : nil
  }

  /// Whether a frame of `length` bytes still fits.
  public func fits(_ length: Int) -> Bool { placement(length) != nil }

  /// Adds a frame; false, and nothing added, when it does not fit.
  public mutating func append(_ frame: [UInt8]) -> Bool {
    guard frame.count >= 14, let place = placement(frame.count) else { return false }
    var wire = frame
    if frameChecks {
      if wire.count < 60 { wire.append(contentsOf: repeatElement(0, count: 60 - wire.count)) }
      let check = networkFrameCheck(wire[...])
      for shift in stride(from: 0, to: 32, by: 8) {
        wire.append(UInt8((check >> shift) & 0xff))
      }
    }
    body.append(contentsOf: repeatElement(0, count: place.offset - body.count))
    body.append(contentsOf: wire)
    entries.append((place.offset, wire.count))
    return true
  }

  /// The finished block, with `sequence` in its header.
  public consuming func finish(sequence: UInt16) -> [UInt8] {
    var block = body
    let table = (block.count + parameters.outAlignment - 1) & ~(parameters.outAlignment - 1)
    block.append(contentsOf: repeatElement(0, count: table - block.count))
    func put16(_ value: Int) {
      block.append(UInt8(value & 0xff))
      block.append(UInt8((value >> 8) & 0xff))
    }
    func put32(_ value: Int) {
      for shift in stride(from: 0, to: 32, by: 8) {
        block.append(UInt8((value >> shift) & 0xff))
      }
    }
    let checkMark: UInt8 = frameChecks ? 0x31 : 0x30
    switch format {
    case .sixteen:
      block.append(contentsOf: [0x4e, 0x43, 0x4d, checkMark])  // "NCM0" or "NCM1"
      put16(tableBytes(entryCount: entries.count))
      put16(0)
      for entry in entries {
        put16(entry.offset)
        put16(entry.length)
      }
      put16(0)
      put16(0)
    case .thirtyTwo:
      block.append(contentsOf: [0x6e, 0x63, 0x6d, checkMark])  // "ncm0" or "ncm1"
      put16(tableBytes(entryCount: entries.count))
      put16(0)  // wReserved6
      put32(0)  // dwNextNdpIndex
      put32(0)  // dwReserved12
      for entry in entries {
        put32(entry.offset)
        put32(entry.length)
      }
      put32(0)
      put32(0)
    }
    if block.count < Int(parameters.outMaxBytes), block.count % packetBytes == 0 { block.append(0) }
    func store16(_ at: Int, _ value: Int) {
      block[at] = UInt8(value & 0xff)
      block[at + 1] = UInt8((value >> 8) & 0xff)
    }
    func store32(_ at: Int, _ value: Int) {
      for shift in stride(from: 0, to: 32, by: 8) {
        block[at + shift / 8] = UInt8((value >> shift) & 0xff)
      }
    }
    switch format {
    case .sixteen:
      block[0] = 0x4e  // "NCMH"
      block[1] = 0x43
      block[2] = 0x4d
      block[3] = 0x48
      store16(4, 12)
      store16(6, Int(sequence))
      store16(8, block.count)
      store16(10, table)
    case .thirtyTwo:
      block[0] = 0x6e  // "ncmh"
      block[1] = 0x63
      block[2] = 0x6d
      block[3] = 0x68
      store16(4, 16)
      store16(6, Int(sequence))
      store32(8, block.count)
      store32(12, table)
    }
    return block
  }
}

/// Where the frames of a received block are, and how many were dropped
/// for a bad frame check. The function is not trusted: nil for a block
/// whose header, tables or pointers are not what the format allows, and
/// nothing of such a block is delivered. Both NTB-16 and NTB-32 are
/// recognised from their signatures, in either datagram format.
func networkBlockFrameParts(
  _ block: [UInt8], maximumFrameBytes: Int, expectedFormat: NetworkBlockFormat? = nil
) -> (frames: [Range<Int>], frameCheckErrors: Int)? {
  guard block.count >= 12 else { return nil }
  let format: NetworkBlockFormat
  if block[0] == 0x4e, block[1] == 0x43, block[2] == 0x4d, block[3] == 0x48 {
    guard word(block, 4) == 12 else { return nil }
    format = .sixteen
  } else if block[0] == 0x6e, block[1] == 0x63, block[2] == 0x6d, block[3] == 0x68 {
    guard block.count >= 16, word(block, 4) == 16 else { return nil }
    format = .thirtyTwo
  } else {
    return nil
  }
  if let expectedFormat, format != expectedFormat { return nil }
  // A zero block length means the transfer's own length.
  let declared = format == .sixteen ? word(block, 8) : longAt(block, 8)
  let length = declared == 0 ? block.count : declared
  guard length >= format.headerBytes, length <= block.count else { return nil }
  var frames: [Range<Int>] = []
  var frameCheckErrors = 0
  var table = format == .sixteen ? word(block, 10) : longAt(block, 12)
  // Each table holds at least one entry and its terminator, so a block has
  // room for only so many: a chain that loops runs out of them.
  let minimumTable = format == .sixteen ? 16 : 32
  var tablesLeft = length / minimumTable
  while table != 0 {
    guard tablesLeft > 0, table >= format.headerBytes, table % 4 == 0,
      table + minimumTable <= length
    else { return nil }
    tablesLeft -= 1
    let upper = format == .sixteen
    let c: UInt8 = upper ? 0x43 : 0x63
    let m: UInt8 = upper ? 0x4d : 0x6d
    guard block[table] == (upper ? 0x4e : 0x6e), block[table + 1] == c, block[table + 2] == m,
      block[table + 3] == 0x30 || block[table + 3] == 0x31
    else { return nil }
    let frameChecks = block[table + 3] == 0x31
    let size = word(block, table + 4)
    guard size >= minimumTable, size % 4 == 0, table + size <= length else { return nil }
    var entry = table + format.tableHeaderBytes
    var terminated = false
    while entry + format.entryBytes <= table + size {
      let offset = format == .sixteen ? word(block, entry) : longAt(block, entry)
      let bytes = format == .sixteen ? word(block, entry + 2) : longAt(block, entry + 4)
      entry += format.entryBytes
      if offset == 0 || bytes == 0 {
        guard offset == 0, bytes == 0 else { return nil }
        terminated = true
        break
      }
      guard offset >= format.headerBytes, bytes >= 14, offset <= length,
        bytes <= length - offset
      else { return nil }
      var frameBytes = bytes
      if frameChecks {
        // A checked datagram is padded to 64 on the wire and its length
        // includes the four check bytes, never counted in the segment size.
        guard bytes >= 64, bytes - 4 <= maximumFrameBytes else { return nil }
        frameBytes -= 4
        let check = long(block, offset + frameBytes)
        guard check == networkFrameCheck(block[offset..<offset + frameBytes]) else {
          frameCheckErrors += 1
          continue
        }
      } else {
        guard bytes <= maximumFrameBytes else { return nil }
      }
      frames.append(offset..<offset + frameBytes)
    }
    guard terminated else { return nil }
    table = format == .sixteen ? word(block, table + 6) : longAt(block, table + 8)
  }
  return (frames, frameCheckErrors)
}

/// Where the frames of a received block are, with frames whose frame check
/// failed left out.
public func networkBlockFrames(
  _ block: [UInt8], maximumFrameBytes: Int, expectedFormat: NetworkBlockFormat? = nil
) -> [Range<Int>]? {
  networkBlockFrameParts(block, maximumFrameBytes: maximumFrameBytes, expectedFormat: expectedFormat)?.frames
}

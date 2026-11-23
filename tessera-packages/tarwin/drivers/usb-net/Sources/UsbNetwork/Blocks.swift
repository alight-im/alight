// NCM transfer blocks (CDC NCM 1.0, section 3). A block (NTB) is a header
// (NTH), one or more datagram pointer tables (NDP) and the Ethernet frames
// the tables point at. This driver speaks the 16-bit format, which every
// NCM function has to support, without frame check sequences.

private func word(_ bytes: [UInt8], _ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
private func long(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
    | UInt32(bytes[at + 3]) << 24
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

  /// Nil when the answer is short, lacks the 16-bit format, or gives an
  /// alignment no block could satisfy.
  public init?(_ bytes: [UInt8]) {
    guard bytes.count >= 28, word(bytes, 0) >= 28, word(bytes, 2) & 1 != 0 else { return nil }
    inMaxBytes = long(bytes, 4)
    outMaxBytes = long(bytes, 16)
    outDivisor = word(bytes, 20)
    outRemainder = word(bytes, 22)
    outAlignment = word(bytes, 24)
    outMaxDatagrams = word(bytes, 26)
    guard inMaxBytes >= 2048, outMaxBytes >= 2048, outDivisor > 0, outRemainder < outDivisor,
      outAlignment >= 4, outAlignment & (outAlignment - 1) == 0
    else { return nil }
  }
}

/// Builds one block for the function from frames, as many as fit.
public struct NetworkBlockWriter {
  private let parameters: NetworkBlockParameters
  private let capacity: Int
  private let packetBytes: Int
  private var body: [UInt8]
  private var entries: [(offset: Int, length: Int)] = []

  /// `limit` is the most bytes the caller can send in one transfer and
  /// `packetBytes` the bulk endpoint's packet size.
  public init(parameters: NetworkBlockParameters, limit: Int, packetBytes: Int) {
    self.parameters = parameters
    self.packetBytes = max(1, packetBytes)
    let most = min(limit, Int(min(parameters.outMaxBytes, 0xffff)))
    // A block shorter than the function's largest ends with a short
    // packet; one byte is kept so a block that would end on a packet
    // boundary can be made one longer.
    capacity = most < Int(parameters.outMaxBytes) ? most - 1 : most
    body = [UInt8](repeating: 0, count: 12)
    body.reserveCapacity(max(12, capacity))
  }

  public var isEmpty: Bool { entries.isEmpty }
  public var frameCount: Int { entries.count }

  private func placement(_ length: Int) -> (offset: Int, total: Int)? {
    if parameters.outMaxDatagrams != 0, entries.count >= parameters.outMaxDatagrams { return nil }
    // The payload begins 14 bytes into the frame.
    let divisor = parameters.outDivisor
    let wanted = ((parameters.outRemainder - 14) % divisor + divisor) % divisor
    let offset = body.count + ((wanted - body.count % divisor) % divisor + divisor) % divisor
    let end = offset + length
    let table = (end + parameters.outAlignment - 1) & ~(parameters.outAlignment - 1)
    let total = table + 8 + 4 * (entries.count + 2)
    return total <= capacity ? (offset, total) : nil
  }

  /// Whether a frame of `length` bytes still fits.
  public func fits(_ length: Int) -> Bool { placement(length) != nil }

  /// Adds a frame; false, and nothing added, when it does not fit.
  public mutating func append(_ frame: [UInt8]) -> Bool {
    guard frame.count >= 14, let place = placement(frame.count) else { return false }
    body.append(contentsOf: repeatElement(0, count: place.offset - body.count))
    body.append(contentsOf: frame)
    entries.append((place.offset, frame.count))
    return true
  }

  /// The finished block, with `sequence` in its header.
  public consuming func finish(sequence: UInt16) -> [UInt8] {
    var block = body
    let table = (block.count + parameters.outAlignment - 1) & ~(parameters.outAlignment - 1)
    block.append(contentsOf: repeatElement(0, count: table - block.count))
    func put(_ value: Int) {
      block.append(UInt8(truncatingIfNeeded: value))
      block.append(UInt8(truncatingIfNeeded: value >> 8))
    }
    block.append(contentsOf: [0x4e, 0x43, 0x4d, 0x30])  // "NCM0"
    put(8 + 4 * (entries.count + 1))
    put(0)
    for entry in entries {
      put(entry.offset)
      put(entry.length)
    }
    put(0)
    put(0)
    if block.count < Int(parameters.outMaxBytes), block.count % packetBytes == 0 { block.append(0) }
    block[0] = 0x4e  // "NCMH"
    block[1] = 0x43
    block[2] = 0x4d
    block[3] = 0x48
    block[4] = 12
    block[6] = UInt8(truncatingIfNeeded: sequence)
    block[7] = UInt8(truncatingIfNeeded: sequence >> 8)
    block[8] = UInt8(truncatingIfNeeded: block.count)
    block[9] = UInt8(truncatingIfNeeded: block.count >> 8)
    block[10] = UInt8(truncatingIfNeeded: table)
    block[11] = UInt8(truncatingIfNeeded: table >> 8)
    return block
  }
}

/// Where the frames of a received block are. The function is not trusted:
/// nil for a block whose header, tables or pointers are not what the
/// format allows, and nothing of such a block is delivered.
public func networkBlockFrames(_ block: [UInt8], maximumFrameBytes: Int) -> [Range<Int>]? {
  guard block.count >= 12, block[0] == 0x4e, block[1] == 0x43, block[2] == 0x4d, block[3] == 0x48,
    word(block, 4) == 12
  else { return nil }
  // A zero block length means the transfer's own length.
  let declared = word(block, 8)
  let length = declared == 0 ? block.count : declared
  guard length >= 12, length <= block.count else { return nil }
  var frames: [Range<Int>] = []
  var table = word(block, 10)
  // Each table holds at least one entry and its terminator, so a block has
  // room for only so many: a chain that loops runs out of them.
  var tablesLeft = length / 16
  while table != 0 {
    guard tablesLeft > 0, table >= 12, table % 4 == 0, table + 16 <= length,
      block[table] == 0x4e, block[table + 1] == 0x43, block[table + 2] == 0x4d,
      block[table + 3] == 0x30
    else { return nil }
    tablesLeft -= 1
    let size = word(block, table + 4)
    guard size >= 16, size % 4 == 0, table + size <= length else { return nil }
    var entry = table + 8
    var terminated = false
    while entry + 4 <= table + size {
      let offset = word(block, entry)
      let bytes = word(block, entry + 2)
      entry += 4
      if offset == 0 || bytes == 0 {
        terminated = true
        break
      }
      guard offset >= 12, bytes >= 14, bytes <= maximumFrameBytes, offset + bytes <= length
      else { return nil }
      frames.append(offset..<offset + bytes)
    }
    guard terminated else { return nil }
    table = word(block, table + 6)
  }
  return frames
}

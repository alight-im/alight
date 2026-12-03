import FuzzCore
import UsbNetwork

/// Malformed-input harness for the transfer blocks of a USB network
/// function (CDC NCM 1.0 section 3). Every received block is bytes the
/// adapter chose, and the block the driver builds follows parameters the
/// adapter answered `GET_NTB_PARAMETERS` with.
///
/// Byte 0 picks the direction:
///
///   even  a received block: two bytes of frame limit, then the block
///   odd   a block to send: the 28-byte parameter answer, the transfer
///         limit, the packet size, then one frame length per two bytes
public enum UsbNetBlocksFuzz: FuzzTarget {
  public static let name = "usb-net-blocks"
  public static let surface = "usb-network-transfer-blocks"
  public static let maximumInputBytes = 768
  public static let failureVocabulary = [
    "sound-block-refused", "malformed-block-accepted", "block-frames-differ",
    "frame-outside-block", "frame-inside-header", "frame-over-limit", "frame-below-ethernet-header",
    "block-not-deterministic", "parameters-differ", "parameters-unusable-accepted",
    "sound-parameters-refused", "fits-differs-from-append", "refused-frame-changed-block",
    "block-over-limit", "block-over-function-limit", "block-ends-on-packet-boundary",
    "block-length-field-differs", "payload-misaligned", "table-misaligned",
    "block-over-datagram-limit", "built-block-not-readable", "built-frames-differ",
  ]

  public static func seeds() -> [[UInt8]] { UsbSeeds.blocks() }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    if reader.u8() & 1 == 0 {
      let limit = Int(reader.u16())
      return received(reader.rest(), limit: limit)
    }
    return built(&reader)
  }

  // MARK: Received blocks

  enum Reading: Equatable {
    case frames([Range<Int>])
    case malformed(String)
    case undecided(String)
  }

  static func word(_ bytes: [UInt8], _ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }

  /// The harness's reading of a 16-bit block: NTH16 (table 3-1), then the
  /// chain of NDP16 (table 3-3), each a list of datagrams ended by a zero
  /// entry.
  static func read(_ block: [UInt8], limit: Int) -> Reading {
    guard block.count >= 12, Array(block[0..<4]) == [0x4e, 0x43, 0x4d, 0x48], word(block, 4) == 12
    else { return .malformed("header") }
    let declared = word(block, 8)
    let length = declared == 0 ? block.count : declared
    guard length <= block.count, length >= 12 else { return .malformed("block-length") }
    var doubt: String?
    var frames: [Range<Int>] = []
    var visited: [Range<Int>] = []
    var table = word(block, 10)
    while table != 0 {
      guard table >= 12, table + 16 <= length else { return .malformed("table-outside-block") }
      guard Array(block[table..<table + 4]) == [0x4e, 0x43, 0x4d, 0x30] else {
        return .malformed("table-signature")
      }
      let size = word(block, table + 4)
      guard size >= 16, table + size <= length else { return .malformed("table-length") }
      if table % 4 != 0 || size % 4 != 0 { doubt = doubt ?? "table-alignment" }
      if visited.contains(where: { $0.lowerBound == table }) { return .malformed("table-loop") }
      if visited.contains(where: { $0.overlaps(table..<table + size) }) {
        doubt = doubt ?? "tables-overlap"
      }
      visited.append(table..<table + size)
      var entry = table + 8
      var ended = false
      while entry + 4 <= table + size {
        let offset = word(block, entry)
        let bytes = word(block, entry + 2)
        entry += 4
        if offset == 0, bytes == 0 {
          ended = true
          break
        }
        if offset == 0 || bytes == 0 {
          // Half a terminator: the text defines neither a frame nor an end.
          doubt = doubt ?? "half-terminator"
          ended = true
          break
        }
        guard offset + bytes <= length else { return .malformed("frame-outside-block") }
        guard offset >= 12 else { return .malformed("frame-inside-header") }
        if bytes < 14 { doubt = doubt ?? "frame-below-header" }
        if bytes > limit { doubt = doubt ?? "frame-over-limit" }
        frames.append(offset..<offset + bytes)
      }
      guard ended else { return .malformed("table-unterminated") }
      table = word(block, table + 6)
    }
    if let doubt { return .undecided(doubt) }
    return .frames(frames)
  }

  static func received(_ block: [UInt8], limit: Int) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "received")
    let found = networkBlockFrames(block, maximumFrameBytes: limit)
    result.require(
      networkBlockFrames(block, maximumFrameBytes: limit) == found, "block-not-deterministic")
    switch read(block, limit: limit) {
    case .frames(let frames):
      result.edge("block:sound:\(min(frames.count, 4))")
      result.require(found != nil, "sound-block-refused")
      if let found { result.require(found == frames, "block-frames-differ") }
    case .malformed(let why):
      result.edge("block:malformed:\(why)")
      result.require(found == nil, "malformed-block-accepted")
    case .undecided(let why):
      result.edge("block:undecided:\(why):\(found != nil)")
    }
    guard let found else { return result }
    let declared = block.count >= 10 ? word(block, 8) : 0
    let length = declared == 0 ? block.count : min(declared, block.count)
    for frame in found {
      result.require(frame.upperBound <= length, "frame-outside-block")
      result.require(frame.lowerBound >= 12, "frame-inside-header")
      result.require(frame.count <= limit, "frame-over-limit")
      result.require(frame.count >= 14, "frame-below-ethernet-header")
    }
    return result
  }

  // MARK: Built blocks

  static func built(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "built")
    let answer = reader.take(28)
    let parsed = NetworkBlockParameters(answer)
    // NCM 1.0 table 6-3.
    var sound = false
    if answer.count >= 28 {
      func long(_ at: Int) -> UInt32 { UInt32(word(answer, at)) | UInt32(word(answer, at + 2)) << 16 }
      let divisor = word(answer, 20)
      let alignment = word(answer, 24)
      let usable =
        word(answer, 2) & 1 != 0 && long(4) >= 2048 && long(16) >= 2048 && divisor > 0
        && word(answer, 22) < divisor && alignment >= 4 && alignment & (alignment - 1) == 0
      sound = usable && word(answer, 0) == 28
      if let parsed {
        result.require(usable, "parameters-unusable-accepted")
        result.require(
          parsed.inMaxBytes == long(4) && parsed.outMaxBytes == long(16)
            && parsed.outDivisor == divisor && parsed.outRemainder == word(answer, 22)
            && parsed.outAlignment == alignment && parsed.outMaxDatagrams == word(answer, 26),
          "parameters-differ")
      }
    } else {
      result.require(parsed == nil, "parameters-unusable-accepted")
    }
    if sound { result.require(parsed != nil, "sound-parameters-refused") }
    guard let parsed else {
      result.edge("parameters:refused")
      return result
    }
    let limit = Int(reader.u16()) + (reader.u8() & 1 == 0 ? 0 : 4096)
    let packet = [8, 64, 512, 1024, 16, 32][Int(reader.u8()) % 6]
    let sequence = reader.u16()
    var writer = NetworkBlockWriter(parameters: parsed, limit: limit, packetBytes: packet)
    var frames: [[UInt8]] = []
    var steps = 0
    while !reader.exhausted, steps < 24 {
      steps += 1
      let size = Int(reader.u16()) % 1600
      let fill = UInt8(truncatingIfNeeded: steps &* 37 &+ size)
      let frame = (0..<size).map { UInt8(truncatingIfNeeded: $0) ^ fill }
      let before = writer.frameCount
      let fits = writer.fits(size)
      let added = writer.append(frame)
      result.require(size < 14 || fits == added, "fits-differs-from-append")
      result.require(writer.frameCount == before + (added ? 1 : 0), "refused-frame-changed-block")
      if added { frames.append(frame) }
      result.edge("append:\(added)")
    }
    guard !frames.isEmpty else {
      result.edge("built:empty")
      return result
    }
    let block = writer.finish(sequence: sequence)
    result.edge("built:\(min(frames.count, 4))")
    result.require(block.count <= limit, "block-over-limit")
    result.require(UInt32(block.count) <= parsed.outMaxBytes, "block-over-function-limit")
    // A block shorter than the function's largest has to end in a short
    // packet (NCM 1.0 section 3.2.2).
    result.require(
      UInt32(block.count) == parsed.outMaxBytes || block.count % max(1, packet) != 0,
      "block-ends-on-packet-boundary")
    guard block.count >= 12 else {
      result.fail("built-block-not-readable")
      return result
    }
    let declared = word(block, 8)
    result.require(declared == block.count || declared == 0, "block-length-field-differs")
    result.require(word(block, 10) % parsed.outAlignment == 0, "table-misaligned")
    let limitBytes = frames.map(\.count).max() ?? 0
    guard case .frames(let ranges) = read(block, limit: limitBytes),
      let again = networkBlockFrames(block, maximumFrameBytes: limitBytes)
    else {
      result.fail("built-block-not-readable")
      return result
    }
    result.require(
      ranges == again && ranges.count == frames.count
        && zip(ranges, frames).allSatisfy { Array(block[$0]) == $1 }, "built-frames-differ")
    for range in ranges {
      result.require(
        (range.lowerBound + 14) % parsed.outDivisor == parsed.outRemainder, "payload-misaligned")
    }
    if parsed.outMaxDatagrams != 0 {
      result.require(frames.count <= parsed.outMaxDatagrams, "block-over-datagram-limit")
    }
    return result
  }
}

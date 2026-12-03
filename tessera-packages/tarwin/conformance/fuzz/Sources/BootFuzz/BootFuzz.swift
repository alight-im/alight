import FuzzCore
import TarwinBoot

/// Malformed-input harness for what the kernel is handed at boot (Tarwin
/// section 6 and Appendix A.1): everything here is produced by a boot loader,
/// firmware or a protected variable, before the kernel has checked anything.
///
/// Byte 0 picks the surface:
///
///   0  the boot information block, fed to the streaming decoder
///   1  the whole handoff: block, memory map, their placement and the train
///   2  a flattened device tree, walked item by item
///   3  the memory banks and reservations staged from a device tree
///   4  the protected slot variable, slot selection, rollback and the window
public enum BootFuzz: FuzzTarget {
  public static let name = "boot"
  public static let surface = "boot-handoff-tree-slots"
  public static let maximumInputBytes = 320
  public static let failureVocabulary = [
    "block-accepted-misplaced", "block-accepted-wrong-length", "block-accepted-bad-header",
    "block-accepted-reserved-bytes", "block-accepted-bad-slot", "block-accepted-bad-train",
    "block-accepted-no-memory-map", "block-accepted-bad-boot-set", "block-fields-differ",
    "block-not-canonical", "block-recovered-after-refusal", "sound-block-refused",
    "handoff-short-block-accepted", "handoff-map-address-differs", "handoff-map-outside-mapping",
    "handoff-map-invalid", "handoff-block-not-in-map", "handoff-boot-set-not-in-map",
    "handoff-train-outside-window", "sound-handoff-refused",
    "tree-read-outside-blob", "tree-walk-unbounded", "tree-item-outside-blob",
    "tree-unknown-token-served", "tree-ended-unbalanced", "tree-continued-after-end",
    "tree-items-differ", "sound-tree-refused",
    "bank-extent-invalid", "bank-refusal-ignored", "banks-differ", "sound-banks-refused",
    "slot-accepted-damaged", "slot-accepted-invalid-field", "slot-fields-differ",
    "slot-not-canonical", "valid-slot-variable-refused", "slot-encoded-invalid",
    "slot-encode-wrote-outside", "selection-outside-slots", "recovery-request-ignored",
    "corrupt-slot-state-booted", "abandoned-slot-booted", "attempt-not-counted",
    "bootable-active-slot-skipped", "unconfirmed-boots-unbounded",
    "unauthenticated-boot-set-accepted", "rollback-accepted", "valid-boot-set-refused",
    "floor-lowered", "floor-raised-unconfirmed", "floor-not-raised",
    "train-outside-window-accepted", "train-inside-window-refused",
  ]

  static let boundaries: [UInt64] = [
    0, 1, 2, 3, 4, 5, 8, 10, 11, 12, 13, 16, 31, 32, 33, 99, 100, 255, 4095, 4096, 4097, 0x2000,
    0xffff, 0x10_0000, 0x10_0fff, 0x10_1000, 0x20_0000, 0x40_0000, 0xffff_ffff, 0x1_0000_0000,
    0x07ff_ffff_ffff_ffff, 0x0800_0000_0000_0000, 0x7fff_ffff_ffff_f000, 0x8000_0000_0000_0000,
    0xffff_8000_0020_0000, 0xffff_ffff_ffff_f000, 0xffff_ffff_ffff_fffe, 0xffff_ffff_ffff_ffff,
  ]

  /// One arbitrary word in one to nine input bytes.
  static func word(_ bytes: inout FuzzBytes) -> UInt64 {
    let tag = bytes.u8()
    switch tag >> 6 {
    case 0: return UInt64(tag & 0x3f)
    case 1: return UInt64(tag & 0x3f) << 8 | UInt64(bytes.u8())
    case 2: return boundaries[Int(tag & 0x3f) % boundaries.count]
    default: return bytes.u64()
    }
  }

  static func little(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<width where at + index < bytes.count {
      value |= UInt64(bytes[at + index]) << (8 * UInt64(index))
    }
    return value
  }

  static func extent(_ base: UInt64, _ length: UInt64) -> Bool {
    length != 0 && !base.addingReportingOverflow(length).overflow
  }

  // MARK: The boot information block

  static let blockAddress: UInt64 = 0x10_0000
  static let mapAddress: UInt64 = 0x10_1000

  /// The fields of Appendix A.1 a patch can aim at: offset and width.
  static let fields: [(at: Int, width: Int)] = [
    (0, 4), (4, 1), (5, 1), (6, 1), (7, 1), (8, 8), (16, 8), (24, 8), (32, 8), (40, 8), (48, 8),
    (56, 8), (64, 4), (68, 4), (72, 4), (76, 4), (80, 8), (88, 8), (96, 8), (152, 8), (160, 8),
    (168, 8), (176, 1), (177, 1), (178, 2), (180, 4), (184, 8), (192, 8), (200, 8), (208, 8),
    (216, 8), (2048, 1), (4088, 8),
  ]

  /// A block a correct boot loader would hand over for `regions` map entries.
  static func soundBlock(regions: UInt64, log: Bool) -> [UInt8] {
    var out = FuzzWriter(count: 4096)
    out.put(0x4249_4254, at: 0, width: 4)
    out.put(26, at: 4, width: 1)
    out.put(11, at: 5, width: 1)
    out.put(1, at: 6, width: 1)
    out.put(1, at: 7, width: 1)
    out.put(4096, at: 8, width: 8)
    out.put(mapAddress, at: 16, width: 8)
    out.put(regions, at: 24, width: 8)
    out.put(0xe_0000, at: 32, width: 8)
    out.put(0x20_0000, at: 80, width: 8)
    out.put(0x8000, at: 88, width: 8)
    for index in 0..<8 { out.put(0x0123_4567_89ab_cdef &* UInt64(index + 1), at: 96 + 8 * index, width: 8) }
    if log {
      out.put(0x30_0000, at: 160, width: 8)
      out.put(0x1000, at: 168, width: 8)
    }
    out.put(0, at: 176, width: 1)
    out.put(1, at: 177, width: 1)
    out.put(0xffff_8000_0020_0000, at: 184, width: 8)
    out.put(0x40_0000, at: 192, width: 8)
    return out.bytes
  }

  /// What the harness reads from a block: the rule of Appendix A.1 an
  /// accepting reader would break, and whether the block is plainly one a
  /// reader must take.
  static func judge(block: [UInt8]) -> (violation: String?, sound: Bool) {
    func field(_ at: Int, _ width: Int = 8) -> UInt64 { little(block, at, width) }
    if field(0, 4) != 0x4249_4254 || field(7, 1) != 1 || field(8) != 4096 {
      return ("block-accepted-bad-header", false)
    }
    if field(178, 2) != 0 || field(180, 4) != 0 || block[216...].contains(where: { $0 != 0 }) {
      return ("block-accepted-reserved-bytes", false)
    }
    if field(4, 1) == 0 || !(1...12).contains(field(5, 1)) || !(1...5).contains(field(6, 1)) {
      return ("block-accepted-bad-train", false)
    }
    if field(176, 1) > 2 { return ("block-accepted-bad-slot", false) }
    let count = field(24)
    if field(16) == 0 || count == 0 || count > UInt64.max / 32 || !extent(field(16), count * 32) {
      return ("block-accepted-no-memory-map", false)
    }
    if field(80) == 0 || !extent(field(80), field(88)) { return ("block-accepted-bad-boot-set", false) }
    // What follows the specification leaves to the reader: a block that
    // fails one of these may be refused, and is not a defect if taken.
    var sound = field(4, 1) <= 99 && field(177, 1) < 0x20
    sound = sound && (field(32) != 0 || field(40) != 0)
    sound = sound && (field(160) == 0) == (field(168) == 0)
    sound = sound && (field(168) == 0 || extent(field(160), field(168)))
    let virtual = field(184)
    sound = sound && virtual >> 63 == 1 && virtual & 4095 == 0 && field(192) & 4095 == 0
    return (nil, sound)
  }

  static func same(_ info: BootInfo, _ block: [UInt8]) -> Bool {
    func field(_ at: Int, _ width: Int = 8) -> UInt64 { little(block, at, width) }
    let entropy = [
      info.entropy0, info.entropy1, info.entropy2, info.entropy3, info.entropy4, info.entropy5,
      info.entropy6, info.entropy7,
    ]
    for index in 0..<8 where entropy[index] != field(96 + 8 * index) { return false }
    return UInt64(info.year) == field(4, 1) && UInt64(info.month) == field(5, 1)
      && UInt64(info.week) == field(6, 1) && info.mapAddress == field(16) && info.mapCount == field(24)
      && info.rsdp == field(32) && info.deviceTree == field(40) && info.uefiTable == field(48)
      && info.framebuffer == field(56) && UInt64(info.width) == field(64, 4)
      && UInt64(info.height) == field(68, 4) && UInt64(info.stride) == field(72, 4)
      && UInt64(info.format) == field(76, 4) && info.bootSet == field(80)
      && info.bootSetSize == field(88) && info.logAddress == field(160) && info.logSize == field(168)
      && UInt64(info.slot) == field(176, 1) && UInt64(info.security) == field(177, 1)
      && info.kernelVirtual == field(184) && info.kernelPhysical == field(192)
      && info.options == field(200) && info.panicRecord == field(208)
  }

  /// Applies up to `limit` field patches; true when a byte changed.
  static func patch(_ block: inout [UInt8], _ bytes: inout FuzzBytes, limit: Int) -> Bool {
    var changed = false
    for _ in 0..<(Int(bytes.u8()) % (limit + 1)) {
      let target = fields[Int(bytes.u8()) % fields.count]
      let value = word(&bytes)
      for index in 0..<target.width {
        let byte = UInt8(truncatingIfNeeded: value >> (8 * UInt64(index)))
        if block[target.at + index] != byte { changed = true }
        block[target.at + index] = byte
      }
    }
    return changed
  }

  static func block(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "block")
    let placement = bytes.u8()
    let address: UInt64 = placement & 3 == 0 ? blockAddress : word(&bytes)
    let capacity: UInt64 = placement & 12 == 0 ? 4096 : word(&bytes)
    var block = soundBlock(regions: 6, log: placement & 16 != 0)
    _ = patch(&block, &bytes, limit: 4)
    let feed: Int
    switch bytes.u8() % 8 {
    case 1: feed = 4096 - 1 - Int(bytes.u8())
    case 2: feed = 4096 + 1 + Int(bytes.u8() % 16)
    default: feed = 4096
    }
    let placed = address % 4096 == 0 && capacity >= 4096 && extent(address, 4096)

    var decoder = beginBootInfo(address, capacity: capacity)
    var refusedAt: Int?
    for index in 0..<feed {
      let taken = acceptBootByte(&decoder, byte: index < 4096 ? block[index] : 0)
      if let refusedAt {
        if taken {
          evaluation.fail("block-recovered-after-refusal")
          evaluation.edge("block:recovered:\(index - refusedAt > 8)")
          break
        }
      } else if !taken {
        refusedAt = index
      }
    }
    let judged = judge(block: block)
    guard let info = decoder.decoded else {
      evaluation.outcome = "block:refused"
      evaluation.edge("outcome:block:refused")
      evaluation.require(!(placed && feed == 4096 && judged.sound), "sound-block-refused")
      let why = !placed ? "placement" : feed != 4096 ? "length" : judged.violation ?? (judged.sound ? "sound" : "reader-rule")
      evaluation.edge("block:refused:\(why):\(refusedAt == nil ? "at-end" : "early")")
      return evaluation
    }
    evaluation.outcome = "block:accepted"
    evaluation.edge("outcome:block:accepted")
    evaluation.require(refusedAt == nil, "block-recovered-after-refusal")
    evaluation.require(placed, "block-accepted-misplaced")
    evaluation.require(feed == 4096, "block-accepted-wrong-length")
    if let violation = judged.violation { evaluation.fail(violation) }
    evaluation.require(same(info, block), "block-fields-differ")
    // One block has one spelling: the writer gives back the bytes read.
    var rebuilt = true
    for offset in 0..<4096 where bootInfoByte(info, offset: UInt64(offset)) != block[offset] {
      rebuilt = false
    }
    evaluation.require(rebuilt, "block-not-canonical")
    evaluation.edge("block:accepted:slot\(info.slot):log\(info.logSize != 0):tree\(info.deviceTree != 0)")
    return evaluation
  }

  // MARK: The handoff

  static let history: [(UInt8, UInt8, UInt8)] = [(26, 9, 4), (26, 10, 1), (26, 10, 3), (26, 11, 1)]

  /// base, length, type of each entry of the map a correct loader writes.
  static let soundRegions: [(UInt64, UInt64, UInt64)] = [
    (0x1000, 0x9_e000, 0), (0x10_0000, 0x2000, 8), (0x20_0000, 0x8000, 7), (0x30_0000, 0x1000, 4),
    (0x40_0000, 0x10_0000, 1), (0x100_0000, 0x1000_0000, 0),
  ]

  static func handoff(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "handoff")
    let shape = bytes.u8()
    let trainShape = bytes.u8() % 6
    var block = soundBlock(regions: UInt64(soundRegions.count), log: shape & 1 != 0)
    var map = FuzzWriter()
    for region in soundRegions {
      map.u64(region.0)
      map.u64(region.1)
      map.u64(region.2)
      map.u64(0)
    }
    var changed = patch(&block, &bytes, limit: 2)
    for _ in 0..<Int(bytes.u8() % 4) {
      let at = Int(bytes.u8()) % (soundRegions.count * 4) * 8
      let value = word(&bytes)
      if little(map.bytes, at, 8) != value { changed = true }
      map.put(value, at: at, width: 8)
    }
    var mapping = map.bytes
    switch shape >> 1 & 7 {
    case 1: mapping.removeLast(32)
    case 2: mapping.removeLast(1)
    case 3: mapping += [UInt8](repeating: 0, count: 32)
    default: break
    }
    let givenAddress: UInt64 = shape >> 4 & 3 == 1 ? word(&bytes) : blockAddress
    let givenMap: UInt64 = shape >> 4 & 3 == 2 ? word(&bytes) : mapAddress
    let mapped = shape >> 6 == 1 ? Array(block.dropLast(1 + Int(bytes.u8()))) : block

    var trains: [TarwinTrainVersion] = []
    var window = history
    switch trainShape {
    case 1: window.remove(at: 0)  // still a window, without the oldest train
    case 2: window.swapAt(0, 1)  // not in release order
    case 3: window.removeLast()  // does not end at the running train
    case 4: window = (0..<49).map { (UInt8(20 + $0 / 12), UInt8(1 + $0 % 12), 1) } + history
    default: break
    }
    for train in window {
      if let version = TarwinTrainVersion(year: train.0, month: train.1, week: train.2) {
        trains.append(version)
      }
    }
    let current = TarwinTrainVersion(year: 26, month: 11, week: 1)!
    let producer = (block[4], block[5], block[6])
    var ordered = !window.isEmpty && window.count <= 52 && window.last! == (26, 11, 1)
    for index in window.indices.dropFirst() where !(window[index - 1] < window[index]) { ordered = false }
    let inWindow = ordered && window.contains { $0 == producer }

    let result: BootInfo? = mapped.withUnsafeBytes { blockBytes in
      mapping.withUnsafeBytes { mapBytes in
        trains.withUnsafeBufferPointer { trainBuffer in
          unsafe readHandoff(
            block: blockBytes, at: givenAddress, map: mapBytes, at: givenMap, currentTrain: current,
            trainHistory: trainBuffer)
        }
      }
    }
    let sound = !changed && mapping.count == map.bytes.count && mapped.count == 4096
      && givenAddress == blockAddress && givenMap == mapAddress && inWindow
    guard let info = result else {
      evaluation.outcome = "handoff:refused"
      evaluation.edge("outcome:handoff:refused")
      evaluation.require(!sound, "sound-handoff-refused")
      evaluation.edge("handoff:refused:shape\(shape >> 1 & 7):place\(shape >> 4 & 3):train\(trainShape):changed\(changed)")
      return evaluation
    }
    evaluation.outcome = "handoff:accepted"
    evaluation.edge("outcome:handoff:accepted")
    guard mapped.count == 4096 else {
      evaluation.fail("handoff-short-block-accepted")
      return evaluation
    }
    if let violation = judge(block: block).violation { evaluation.fail(violation) }
    evaluation.require(same(info, block), "block-fields-differ")
    evaluation.require(
      givenAddress != 0 && givenAddress % 4096 == 0 && extent(givenAddress, 4096),
      "block-accepted-misplaced")
    evaluation.require(little(block, 16, 8) == givenMap, "handoff-map-address-differs")
    evaluation.require(inWindow, "handoff-train-outside-window")
    let count = little(block, 24, 8)
    guard count <= UInt64(mapping.count / 32) else {
      evaluation.fail("handoff-map-outside-mapping")
      return evaluation
    }
    // The map is read from the mapping as it stands, patched or not.
    var end: UInt64 = 0
    var valid = true
    var holdsBlock = false
    var holdsBootSet = false
    func inside(_ base: UInt64, _ length: UInt64, _ region: (UInt64, UInt64)) -> Bool {
      extent(base, length) && base >= region.0 && base + length <= region.0 + region.1
    }
    for index in 0..<Int(count) {
      let base = little(mapping, index * 32, 8)
      let length = little(mapping, index * 32 + 8, 8)
      let kind = little(mapping, index * 32 + 16, 4)
      guard extent(base, length), kind <= 10, base >= end else {
        valid = false
        break
      }
      end = base + length
      if kind == 8 && inside(givenAddress, 4096, (base, length)) { holdsBlock = true }
      if kind == 7 && inside(little(block, 80, 8), little(block, 88, 8), (base, length)) {
        holdsBootSet = true
      }
    }
    evaluation.require(valid, "handoff-map-invalid")
    if valid {
      evaluation.require(holdsBlock, "handoff-block-not-in-map")
      evaluation.require(holdsBootSet, "handoff-boot-set-not-in-map")
    }
    evaluation.edge("handoff:accepted:changed\(changed):train\(trainShape):longer\(mapping.count > map.bytes.count)")
    return evaluation
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 5 {
    case 0: return block(&bytes)
    case 1: return handoff(&bytes)
    case 2: return tree(&bytes)
    case 3: return banks(&bytes)
    default: return slots(&bytes)
    }
  }

  public static func seeds() -> [[UInt8]] {
    blockSeeds + handoffSeeds + treeSeeds + bankSeeds + slotSeeds
  }

  static var blockSeeds: [[UInt8]] {
    var out: [[UInt8]] = [[0, 0, 0, 0], [0, 16, 0, 0]]
    // Every field, set to a value that is wrong for most of them and to one
    // that is right for most of them.
    for field in 0..<UInt8(fields.count) {
      out.append([0, 16, 1, field, 0, 0])
      out.append([0, 16, 1, field, 0x8f + (field & 1), 0])
      out.append([0, 16, 1, field, 0xa5, 0])
    }
    out.append([0, 16, 1, 1, 0x91, 0])  // a year of three digits
    out.append([0, 16, 1, 2, 13, 0])
    out.append([0, 16, 1, 3, 6, 0])
    out.append([0, 16, 1, 4, 2, 0])  // another revision
    out.append([0, 16, 1, 22, 3, 0])  // a fourth slot
    out.append([0, 16, 1, 22, 2, 0])
    out.append([0, 16, 1, 23, 0x20, 0])  // a security bit with no meaning
    out.append([0, 16, 1, 23, 0x1f, 0])
    out.append([0, 16, 1, 7, 0x9e, 0])  // a map count that wraps
    out.append([0, 16, 2, 8, 0, 9, 0x9a, 0])  // the device tree instead of the RSDP
    out.append([0, 16, 2, 8, 0, 9, 0, 0])  // neither
    out.append([0, 16, 1, 17, 0xa5, 0])  // a boot set past the end of memory
    out.append([0, 16, 1, 21, 0, 0])  // a log with an address and no size
    out.append([0, 16, 1, 26, 0x99, 0])  // a kernel base in the lower half
    out.append([0, 16, 1, 26, 0x94, 0])  // unaligned
    out.append([0, 1, 0x93, 0, 0])  // the block one byte off a page
    out.append([0, 1, 0xa3, 0, 0])  // at the last page
    out.append([0, 1, 0xa4, 0, 0])
    out.append([0, 4, 0x92, 0, 0])  // one byte too little room
    out.append([0, 4, 0x94, 0, 0])
    out.append([0, 0, 0, 1, 0])  // one byte short
    out.append([0, 0, 0, 1, 255])
    out.append([0, 0, 0, 2, 0])  // one byte long
    return out
  }

  static var handoffSeeds: [[UInt8]] {
    var out: [[UInt8]] = []
    for log in 0..<2 as Range<UInt8> {
      out.append([1, log, 0, 0, 0])
      for train in 1..<6 as Range<UInt8> { out.append([1, log, train, 0, 0]) }
      for shape in 1..<4 as Range<UInt8> { out.append([1, log | shape << 1, 0, 0, 0]) }
      // Each word of each region: zero, a page, a boundary.
      for at in 0..<UInt8(soundRegions.count * 4) {
        out.append([1, log, 0, 0, 1, at, 0])
        out.append([1, log, 0, 0, 1, at, 0x93])
        out.append([1, log, 0, 0, 1, at, 0xa5])
      }
    }
    out.append([1, 1, 0, 1, 1, 24, 0])  // a producer two years back
    out.append([1, 1, 0, 1, 2, 10, 0])  // a producer inside the window
    out.append([1, 1, 0, 1, 2, 9, 0])
    out.append([1, 1, 0, 1, 7, 7, 0])  // one region more than the mapping holds
    out.append([1, 1 | 3 << 1, 0, 1, 7, 7, 0])  // and a mapping that holds it
    out.append([1, 1, 0, 1, 7, 5, 0])  // a region fewer
    out.append([1, 1, 0, 1, 6, 0x9a, 0])  // the map somewhere else
    out.append([1, 1, 0, 0, 1, 6, 6])  // the boot information region as persistent memory
    out.append([1, 1, 0, 0, 1, 10, 8])  // the boot set region as boot information
    out.append([1, 1, 0, 0, 1, 10, 11])  // a type past the table
    out.append([1, 1, 0, 0, 1, 11, 1])  // a reserved word in use
    out.append([1, 1, 0, 0, 1, 9, 0x5f, 0xff])  // a boot set region too short for it
    out.append([1, 1, 0, 0, 2, 4, 0x9a, 5, 0x95])  // two regions that overlap
    out.append([1, 1, 0, 0, 1, 21, 0xa5])  // a last region that wraps
    out.append([1, 1 | 1 << 4, 0, 0, 0, 0x99])  // the block somewhere else
    out.append([1, 1 | 1 << 4, 0, 0, 0, 0])  // at zero
    out.append([1, 1 | 2 << 4, 0, 0, 0, 0x99])  // told the map is elsewhere
    out.append([1, 1 | 1 << 6, 0, 0, 0, 0])  // a block mapping one byte short
    return out
  }
}

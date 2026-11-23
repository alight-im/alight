import FuzzCore
import KCore
import TarwinBoot

/// A device tree blob that records every read past its end.
final class TreeBlob: ByteSource {
  let bytes: [UInt8]
  var outside = false
  init(_ bytes: [UInt8]) { self.bytes = bytes }
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 {
    guard offset < UInt64(bytes.count) else {
      outside = true
      return 0
    }
    return bytes[Int(offset)]
  }
}

/// The harness's own writer of the flattened format (version 17).
struct TreeWriter {
  var structure: [UInt8] = []
  var strings: [UInt8] = []

  static func big(_ value: UInt64, _ width: Int) -> [UInt8] {
    (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64(width - 1 - $0))) }
  }

  mutating func pad() { while structure.count % 4 != 0 { structure.append(0) } }

  mutating func begin(_ name: String) {
    structure += Self.big(1, 4) + Array(name.utf8) + [0]
    pad()
  }

  mutating func end() { structure += Self.big(2, 4) }
  mutating func nop() { structure += Self.big(4, 4) }

  mutating func property(_ name: String, _ value: [UInt8]) {
    structure += Self.big(3, 4) + Self.big(UInt64(value.count), 4) + Self.big(UInt64(strings.count), 4)
    structure += value
    strings += Array(name.utf8) + [0]
    pad()
  }

  func blob(reserved: [(UInt64, UInt64)] = []) -> [UInt8] {
    let body = structure + Self.big(9, 4)
    let start = 40 + 16 * (reserved.count + 1)
    var out = Self.big(0xd00d_feed, 4) + Self.big(UInt64(start + body.count + strings.count), 4)
    out += Self.big(UInt64(start), 4) + Self.big(UInt64(start + body.count), 4) + Self.big(40, 4)
    out += Self.big(17, 4) + Self.big(16, 4) + Self.big(0, 4)
    out += Self.big(UInt64(strings.count), 4) + Self.big(UInt64(body.count), 4)
    for entry in reserved { out += Self.big(entry.0, 8) + Self.big(entry.1, 8) }
    out += Self.big(0, 16)
    return out + body + strings
  }
}

extension BootFuzz {
  /// Patches, cuts or extends a blob; true when it is no longer the same.
  static func damage(_ blob: inout [UInt8], _ bytes: inout FuzzBytes) -> Bool {
    let original = blob
    for _ in 0..<Int(bytes.u8() % 5) {
      let at = Int(bytes.u16())
      let change = bytes.u8()
      if !blob.isEmpty { blob[at % blob.count] ^= change }
    }
    switch bytes.u8() % 8 {
    case 1: blob.removeLast(min(blob.count, 1 + Int(bytes.u8())))
    case 2: blob += [UInt8](repeating: bytes.u8(), count: 1 + Int(bytes.u8() % 32))
    default: break
    }
    return blob != original
  }

  // MARK: Walking a tree

  struct Item: Equatable {
    var token: UInt32
    var name: [UInt8] = []
    var value: [UInt8] = []
  }

  static let nodeNames = ["cpus", "memory@0", "chosen", "a", "soc@fe000000"]
  static let propertyNames = ["reg", "status", "compatible", "#address-cells", "x"]

  static func tree(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "tree")
    var writer = TreeWriter()
    var expected: [Item] = [Item(token: 1)]
    writer.begin("")
    var depth = 1
    var mayHoldProperty = true
    for _ in 0..<Int(bytes.u8() % 24) {
      let op = bytes.u8()
      switch op % 6 {
      case 0, 1:
        guard depth < 6 else { continue }
        let name = nodeNames[Int(op / 6) % nodeNames.count]
        writer.begin(name)
        expected.append(Item(token: 1, name: Array(name.utf8)))
        depth += 1
        mayHoldProperty = true
      case 2:
        guard depth > 1 else { continue }
        writer.end()
        expected.append(Item(token: 2))
        depth -= 1
        mayHoldProperty = false
      case 3, 4:
        guard mayHoldProperty else { continue }
        let name = propertyNames[Int(op / 6) % propertyNames.count]
        let value = bytes.take(Int(bytes.u8() % 10))
        writer.property(name, value)
        expected.append(Item(token: 3, name: Array(name.utf8), value: value))
      default:
        writer.nop()
        expected.append(Item(token: 4))
      }
    }
    while depth > 0 {
      writer.end()
      expected.append(Item(token: 2))
      depth -= 1
    }
    expected.append(Item(token: 9))
    var reserved: [(UInt64, UInt64)] = []
    for _ in 0..<Int(bytes.u8() % 3) { reserved.append((word(&bytes), word(&bytes))) }
    var bytesOfBlob = writer.blob(reserved: reserved)
    let damaged = damage(&bytesOfBlob, &bytes)
    let sound = !damaged && reserved.allSatisfy { extent($0.0, $0.1) }
    let blob = TreeBlob(bytesOfBlob)
    let count = UInt64(bytesOfBlob.count)

    var cursor = openTree(blob)
    var seen: [Item] = []
    var open = 0
    var began = false
    var balanced = true
    var servedOutside = false
    var unknown = false
    let limit = bytesOfBlob.count / 4 + 4
    while !cursor.failed && !cursor.ended && seen.count <= limit {
      let item = nextItem(blob, c: &cursor)
      if cursor.failed { break }
      var record = Item(token: item.token)
      func span(_ at: UInt64, _ length: UInt64) -> [UInt8]? {
        guard at <= count, length <= count - at else { return nil }
        return Array(bytesOfBlob[Int(at)..<Int(at + length)])
      }
      switch item.token {
      case 1, 3:
        // A name is a string inside the blob, ended by a zero inside it.
        if let name = span(item.nameAt, item.nameLength), item.nameAt + item.nameLength < count,
          bytesOfBlob[Int(item.nameAt + item.nameLength)] == 0, !name.contains(0)
        {
          record.name = name
        } else {
          servedOutside = true
        }
        if item.token == 3 {
          if let value = span(item.valueAt, item.valueLength) {
            record.value = value
          } else {
            servedOutside = true
          }
        } else {
          open += 1
          began = true
        }
      case 2:
        if open == 0 { balanced = false } else { open -= 1 }
      case 4: break
      case 9: if open != 0 || !began { balanced = false }
      default: unknown = true
      }
      seen.append(record)
    }
    evaluation.require(seen.count <= limit, "tree-walk-unbounded")
    evaluation.require(!servedOutside, "tree-item-outside-blob")
    evaluation.require(!unknown, "tree-unknown-token-served")
    evaluation.require(balanced, "tree-ended-unbalanced")
    // A walk that ended or failed stays that way.
    let ended = cursor.ended
    for _ in 0..<2 {
      let after = nextItem(blob, c: &cursor)
      evaluation.require(after.token == 0 && cursor.failed, "tree-continued-after-end")
    }
    evaluation.require(!blob.outside, "tree-read-outside-blob")
    if ended {
      evaluation.outcome = "tree:walked"
      evaluation.edge("outcome:tree:walked")
      if sound { evaluation.require(seen == expected, "tree-items-differ") }
      evaluation.edge("tree:walked:damaged\(damaged):depth\(min(expected.filter { $0.token == 1 }.count, 4))")
    } else {
      evaluation.outcome = "tree:refused"
      evaluation.edge("outcome:tree:refused")
      evaluation.require(!sound, "sound-tree-refused")
      evaluation.edge("tree:refused:\(seen.isEmpty ? "header" : seen.count < expected.count - 1 ? "inside" : "end"):damaged\(damaged)")
    }
    return evaluation
  }

  // MARK: Staging memory banks

  struct BankSink: MemoryBankSink {
    var banks: [[UInt64]] = []
    var reserves: [[UInt64]] = []
    var calls = 0
    var refuseAt: Int?
    var refused = false

    mutating func take() -> Bool {
      calls += 1
      if let refuseAt, calls > refuseAt {
        refused = true
        return false
      }
      return true
    }

    mutating func bank(_ base: UInt64, length: UInt64) -> Bool {
      guard take() else { return false }
      banks.append([base, length])
      return true
    }

    mutating func reserve(_ base: UInt64, length: UInt64) -> Bool {
      guard take() else { return false }
      reserves.append([base, length])
      return true
    }
  }

  static func cells(_ value: UInt64, _ count: UInt64) -> [UInt8] {
    TreeWriter.big(count == 1 ? value & 0xffff_ffff : value, Int(4 * min(count, 2)))
      + [UInt8](repeating: 0, count: Int(4 * (count > 2 ? count - 2 : 0)))
  }

  static func banks(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "banks")
    let cellShape = bytes.u8()
    let address = cellShape & 0x30 == 0x30 ? UInt64(cellShape & 3) : 1 + UInt64(cellShape & 1)
    let size = cellShape & 0x30 == 0x30 ? UInt64(cellShape >> 2 & 3) : 1 + UInt64(cellShape >> 1 & 1)
    func narrowed(_ value: UInt64, _ count: UInt64) -> UInt64 { count == 1 ? value & 0xffff_ffff : value }
    var plain = (1...2).contains(address) && (1...2).contains(size)
    var writer = TreeWriter()
    var banks: [[UInt64]] = []
    var reserves: [[UInt64]] = []
    func registers(_ bytes: inout FuzzBytes, _ selector: UInt8) -> (value: [UInt8], extents: [[UInt64]]) {
      var value: [UInt8] = []
      var extents: [[UInt64]] = []
      for _ in 0..<(1 + Int(selector & 1)) {
        let base = narrowed(word(&bytes), address)
        let length = narrowed(word(&bytes), size)
        value += cells(base, address) + cells(length, size)
        extents.append([base, length])
        if !extent(base, length) { plain = false }
      }
      if selector & 0x80 != 0 {
        value.append(0)
        plain = false
      }
      return (value, extents)
    }
    func status(_ selector: UInt8) -> Bool {
      switch selector % 4 {
      case 1:
        writer.property("status", Array("okay".utf8) + [0])
        return true
      case 2:
        writer.property("status", Array("disabled".utf8) + [0])
        return false
      default: return true
      }
    }

    writer.begin("")
    writer.property("#address-cells", TreeWriter.big(address, 4))
    writer.property("#size-cells", TreeWriter.big(size, 4))
    let shape = bytes.u8()
    for index in 0..<Int(shape & 3) {
      let selector = bytes.u8()
      writer.begin("memory@\(index)")
      let kind = selector >> 2 & 3
      if kind != 3 {
        writer.property("device_type", Array((kind == 2 ? "cpu" : "memory").utf8) + [0])
      }
      let enabled = status(selector >> 4)
      if selector & 0x40 == 0 {
        let reg = registers(&bytes, selector)
        writer.property("reg", reg.value)
        if kind < 2 && enabled { banks += reg.extents }
      } else if kind < 2 && enabled {
        plain = false  // memory without a register
      }
      writer.end()
    }
    if shape & 4 != 0 {
      let selector = bytes.u8()
      writer.begin("reserved-memory")
      // The parent restates the root's cells and maps one to one.
      if selector & 1 == 0 { writer.property("#address-cells", TreeWriter.big(address, 4)) }
      if selector & 2 == 0 { writer.property("#size-cells", TreeWriter.big(selector & 4 == 0 ? size : size ^ 3, 4)) }
      if selector & 8 == 0 { writer.property("ranges", []) }
      if selector & 15 != 0 { plain = false }
      for index in 0..<Int(selector >> 4 & 3) {
        let child = bytes.u8()
        writer.begin("carveout@\(index)")
        let enabled = status(child >> 4)
        if child & 0x40 == 0 {
          let reg = registers(&bytes, child)
          writer.property("reg", reg.value)
          if enabled { reserves += reg.extents }
        } else if enabled {
          plain = false  // a reservation the kernel would have to place itself
        }
        writer.end()
      }
      writer.end()
    }
    writer.end()
    var header: [(UInt64, UInt64)] = []
    for _ in 0..<Int(shape >> 3 & 3) {
      let entry = (word(&bytes), word(&bytes))
      header.append(entry)
      if !extent(entry.0, entry.1) { plain = false }
    }
    reserves += header.map { [$0.0, $0.1] }
    var bytesOfBlob = writer.blob(reserved: header)
    let refusing = bytes.u8()
    let damaged = shape & 0x80 != 0 && damage(&bytesOfBlob, &bytes)
    let blob = TreeBlob(bytesOfBlob)
    var sink = BankSink()
    if refusing & 0x80 != 0 { sink.refuseAt = Int(refusing & 7) }

    let staged = stageMemoryBanks(blob, sink: &sink)
    evaluation.require(!blob.outside, "tree-read-outside-blob")
    for delivered in sink.banks + sink.reserves {
      evaluation.require(extent(delivered[0], delivered[1]), "bank-extent-invalid")
    }
    evaluation.require(!(staged && sink.refused), "bank-refusal-ignored")
    if staged {
      evaluation.outcome = "banks:staged"
      evaluation.edge("outcome:banks:staged")
      if plain && !damaged {
        evaluation.require(sink.banks == banks && sink.reserves == reserves, "banks-differ")
      }
      evaluation.edge("banks:staged:banks\(min(sink.banks.count, 3)):reserves\(min(sink.reserves.count, 3)):plain\(plain):damaged\(damaged)")
      evaluation.edge("banks:cells:\(address):\(size)")
    } else {
      evaluation.outcome = "banks:refused"
      evaluation.edge("outcome:banks:refused")
      evaluation.require(!(plain && !damaged && !sink.refused), "sound-banks-refused")
      evaluation.edge("banks:refused:sink\(sink.refused):plain\(plain):damaged\(damaged):cells\((1...2).contains(address) && (1...2).contains(size))")
    }
    return evaluation
  }

  static var treeSeeds: [[UInt8]] {
    var out: [[UInt8]] = []
    // ops: 0 child, 2 end, 3 property (then length and bytes), 5 nop.
    let small: [UInt8] = [2, 6, 3, 4, 1, 2, 3, 4, 9, 2, 0xaa, 0xbb, 5, 0, 15, 0, 2]
    let deep: [UInt8] = [2, 7, 0, 6, 12, 18, 24, 0, 2]
    out.append(small + [0, 0, 0])
    out.append(deep + [0, 0, 0])
    out.append([2, 0, 0, 0, 0])
    out.append(small + [2, 0x99, 0x93, 0x9a, 0x93, 0, 0])  // two reserved ranges
    out.append(small + [1, 0x99, 0, 0, 0])  // a reserved range of no bytes
    out.append(small + [1, 0xa5, 2, 0, 0])  // one that wraps
    // Header words, then tokens and lengths in the structure block.
    for at in stride(from: 0, to: 40, by: 4) {
      out.append(small + [0, 1, UInt8(at + 3), 0, 1, 0])
      out.append(small + [0, 1, UInt8(at + 3), 0, 0x40, 0])
      out.append(small + [0, 1, UInt8(at), 0, 0x80, 0])
    }
    for at in stride(from: 56, to: 136, by: 4) {
      out.append(small + [0, 1, UInt8(at + 3), 0, 2, 0])
      out.append(small + [0, 1, UInt8(at + 3), 0, 8, 0])
      out.append(small + [0, 1, UInt8(at + 3), 0, 0x7f, 0])
      out.append(small + [0, 1, UInt8(at), 0, 0xff, 0])
    }
    for cut in [0, 3, 7, 15, 40, 80, 200] as [UInt8] { out.append(small + [0, 0, 1, cut]) }
    out.append(small + [0, 0, 2, 0, 3])
    return out
  }

  static var bankSeeds: [[UInt8]] {
    var out: [[UInt8]] = []
    for cellShape in [0, 1, 2, 3] as [UInt8] {
      // One memory node, then two with a reserved-memory node and a header range.
      out.append([3, cellShape, 1, 0, 0x99, 0x9a, 0])
      out.append([3, cellShape, 1, 1, 0x99, 0x9a, 0x9b, 0x93, 0])
      out.append([
        3, cellShape, 2 | 4 | 8, 0, 0x99, 0x9a, 0x10, 0x9b, 0x93, 0x10, 0, 0x93, 0x93, 0x9a, 0x93, 0,
      ])
      out.append([3, cellShape, 4, 0x20, 0, 0x93, 0x93, 1, 0x99, 0x93, 0x9a, 0x93, 0])
      for refuse in 0..<4 as Range<UInt8> {
        out.append([
          3, cellShape, 2 | 4 | 8, 0, 0x99, 0x9a, 0x10, 0x9b, 0x93, 0x10, 0, 0x93, 0x93, 0x9a, 0x93,
          0x80 | refuse,
        ])
      }
    }
    out.append([3, 0, 1, 0x20, 0x99, 0x9a, 0])  // disabled memory
    out.append([3, 0, 1, 8, 0x99, 0x9a, 0])  // a node that is not memory
    out.append([3, 0, 1, 12, 0x99, 0x9a, 0])  // no device type
    out.append([3, 0, 1, 0x40, 0])  // memory without a register
    out.append([3, 0, 1, 0x80, 0x99, 0x9a, 0])  // a register of odd length
    out.append([3, 0, 1, 0, 0x99, 0, 0])  // a bank of no bytes
    out.append([3, 3, 1, 0, 0xa5, 0xa5, 0])  // a bank that wraps
    for cells in 0..<16 as Range<UInt8> { out.append([3, 0x30 | cells, 1, 0, 0x99, 0x9a, 0]) }
    for parent in 1..<16 as Range<UInt8> { out.append([3, 0, 4, 0x10 | parent, 0, 0x93, 0x93, 0]) }
    out.append([3, 0, 4, 0x10, 0x40, 0])  // a reservation without a register
    out.append([3, 0, 4, 0x10, 0x60, 0])  // the same, disabled
    out.append([3, 0, 8, 0x99, 0, 0])  // a header range of no bytes
    out.append([3, 0, 0x81, 0, 0x99, 0x9a, 0, 1, 90, 0, 0xff, 0])  // a damaged tree
    out.append([3, 0, 0x81, 0, 0x99, 0x9a, 0, 0, 1, 20])
    return out
  }
}

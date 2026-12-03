import FuzzCore

/// The harness's own reading of a HID report descriptor (Device Class
/// Definition for HID 1.11, section 6.2.2), written from the class
/// definition and sharing nothing with the package under test.
///
/// The verdict has three values. `sound` is a descriptor the class definition
/// gives exactly one meaning and that stays inside the published limits: it
/// must be accepted with this layout. `malformed` is one no host can read
/// (an item cut short, a Pop without a Push, a collection never opened or
/// never closed, a field with no size or count, report ID zero, fields with
/// and without report IDs): it must be refused. `undecided` is everything
/// the class definition leaves to the host or that the package bounds with a
/// limit of its own; there only the properties of an accepted descriptor are
/// checked.
enum HidVerdict {
  case sound(HidLayout)
  case malformed(String)
  case undecided(String)
}

/// Usages in declaration order: single usages and inclusive ranges.
struct HidUsages: Equatable {
  var segments: [(first: UInt32, last: UInt32)] = []
  var count: Int { segments.reduce(0) { $0 + Int($1.last - $1.first) + 1 } }
  func usage(at index: Int) -> UInt32? {
    guard index >= 0 else { return nil }
    var left = index
    for segment in segments {
      let length = Int(segment.last - segment.first) + 1
      if left < length { return segment.first + UInt32(left) }
      left -= length
    }
    return nil
  }
  static func == (a: HidUsages, b: HidUsages) -> Bool {
    a.segments.count == b.segments.count
      && zip(a.segments, b.segments).allSatisfy { $0.first == $1.first && $0.last == $1.last }
  }
}

struct HidModelField {
  var kind: UInt8
  var id: UInt8
  var offset: Int
  var size: Int
  var count: Int
  var flags: UInt32
  var minimum: Int64
  var maximum: Int64
  var usages: HidUsages
  var constant: Bool { flags & 1 != 0 }
  var variable: Bool { flags & 2 != 0 }
}

struct HidModelCollection: Equatable {
  var kind: UInt8
  var usage: UInt32
  var parent: Int?
}

struct HidLayout {
  var fields: [HidModelField] = []
  var collections: [HidModelCollection] = []
  /// (kind, report ID, bits) in the order each report first appears.
  var reports: [(kind: UInt8, id: UInt8, bits: Int)] = []
  var usesIDs = false
}

enum HidModel {
  /// Limits of the package under test, by reference: a descriptor past one of
  /// them is the package's to refuse, never the model's to call sound.
  struct Limits {
    var reportBits: Int
    var fields: Int
    var depth: Int
    var stack: Int
    var usages: Int
    var elementBits: Int
    var descriptorBytes: Int
  }

  private struct Globals {
    var page: UInt32 = 0
    var minimum: Int64 = 0
    var maximum: Int64 = 0
    var size: Int?
    var count: Int?
    var id: UInt8 = 0
  }

  static func read(_ bytes: [UInt8], limits: Limits) -> HidVerdict {
    if bytes.count > limits.descriptorBytes { return .undecided("size") }
    var layout = HidLayout()
    var globals = Globals()
    var stack: [Globals] = []
    var usages = HidUsages()
    var ranges = 0
    var pendingMinimum: UInt32?
    var open: [Int] = []
    var sawID = false
    var sawNoID = false
    var doubt: String?
    func undecided(_ why: String) { if doubt == nil { doubt = why } }

    var at = 0
    while at < bytes.count {
      let prefix = bytes[at]
      at += 1
      if prefix == 0xfe {
        guard at + 2 <= bytes.count, at + 2 + Int(bytes[at]) <= bytes.count else {
          return .malformed("truncated")
        }
        at += 2 + Int(bytes[at])
        continue
      }
      let size = prefix & 3 == 3 ? 4 : Int(prefix & 3)
      guard at + size <= bytes.count else { return .malformed("truncated") }
      var raw: UInt32 = 0
      for index in 0..<size { raw |= UInt32(bytes[at + index]) << UInt32(8 * index) }
      at += size
      var signed = Int64(raw)
      if size > 0, size < 4, raw >> UInt32(size * 8 - 1) & 1 != 0 {
        signed -= Int64(1) << Int64(size * 8)
      } else if size == 4 {
        signed = Int64(Int32(bitPattern: raw))
      }
      let tag = prefix >> 4
      switch prefix >> 2 & 3 {
      case 0:
        switch tag {
        case 0x8, 0x9, 0xb:
          let kind: UInt8 = tag == 0x8 ? 0 : tag == 0x9 ? 1 : 2
          guard let bits = globals.size, let count = globals.count else {
            return .malformed("geometry")
          }
          if open.isEmpty { undecided("outside-collection") }
          if globals.id == 0 { sawNoID = true }
          if sawID && sawNoID { return .malformed("mixed-ids") }
          let known = layout.reports.firstIndex { $0.kind == kind && $0.id == globals.id }
          let offset = known.map { layout.reports[$0].bits } ?? 0
          if bits == 0 || count == 0 { undecided("empty-field") }
          guard offset + bits * count <= limits.reportBits else {
            undecided("report-size")
            break
          }
          if let known {
            layout.reports[known].bits = offset + bits * count
          } else {
            layout.reports.append((kind, globals.id, offset + bits * count))
          }
          let constant = raw & 1 != 0
          if !constant {
            if bits > limits.elementBits { undecided("element-size") }
            if globals.minimum > globals.maximum { undecided("logical-range") }
          }
          if ranges > 1 { undecided("several-ranges") }
          if usages.count > limits.usages { undecided("usages") }
          if bits != 0, count != 0 {
            layout.fields.append(
              HidModelField(
                kind: kind, id: globals.id, offset: offset, size: bits, count: count,
                flags: raw & 0x1ff, minimum: globals.minimum, maximum: globals.maximum,
                usages: constant ? HidUsages() : usages))
          }
          if layout.fields.count > limits.fields { undecided("fields") }
        case 0xa:
          let kind = UInt8(truncatingIfNeeded: raw)
          if open.count >= limits.depth { undecided("depth") }
          if kind > 6 && kind < 0x80 { undecided("collection-kind") }
          if open.isEmpty && kind != 1 { undecided("top-level-kind") }
          // A collection is named by one usage; which of several names it
          // the class definition does not say.
          if usages.count > 1 { undecided("collection-usages") }
          layout.collections.append(
            HidModelCollection(kind: kind, usage: usages.usage(at: 0) ?? 0, parent: open.last))
          open.append(layout.collections.count - 1)
        case 0xc:
          guard open.popLast() != nil else { return .malformed("end-collection") }
        default:
          undecided("main-tag")
        }
        usages = HidUsages()
        ranges = 0
        pendingMinimum = nil
      case 1:
        switch tag {
        case 0x0:
          if raw > 0xffff { undecided("page") }
          globals.page = raw & 0xffff
        case 0x1: globals.minimum = signed
        case 0x2: globals.maximum = signed
        case 0x3, 0x4, 0x5, 0x6: break
        case 0x7:
          if raw > UInt32(limits.reportBits) {
            undecided("report-size")
            globals.size = limits.reportBits + 1
          } else {
            globals.size = Int(raw)
          }
        case 0x8:
          guard raw != 0, raw <= 255 else { return .malformed("report-id") }
          if sawNoID { return .malformed("mixed-ids") }
          globals.id = UInt8(raw)
          sawID = true
        case 0x9:
          if raw > UInt32(limits.reportBits) {
            undecided("report-size")
            globals.count = limits.reportBits + 1
          } else {
            globals.count = Int(raw)
          }
        case 0xa:
          if stack.count >= limits.stack { undecided("stack") }
          stack.append(globals)
        case 0xb:
          guard let saved = stack.popLast() else { return .malformed("pop") }
          globals = saved
        default: undecided("global-tag")
        }
      case 2:
        let usage = size == 4 ? raw : globals.page << 16 | raw & 0xffff
        switch tag {
        case 0x0:
          usages.segments.append((usage, usage))
          if usages.segments.count > limits.usages { undecided("usages") }
        case 0x1: pendingMinimum = usage
        case 0x2:
          guard let first = pendingMinimum, first >> 16 == usage >> 16, first <= usage else {
            undecided("usage-range")
            break
          }
          usages.segments.append((first, usage))
          ranges += 1
          pendingMinimum = nil
          if usages.segments.count > limits.usages { undecided("usages") }
        case 0x3, 0x4, 0x5, 0x7, 0x8, 0x9: break
        default: undecided("local-tag")
        }
      default:
        undecided("reserved-type")
      }
    }
    guard open.isEmpty else { return .malformed("unclosed-collection") }
    if layout.reports.isEmpty { undecided("no-reports") }
    if let doubt { return .undecided(doubt) }
    layout.usesIDs = sawID
    return .sound(layout)
  }

  /// `count` bits at `offset` of `body`, least significant first, one bit at
  /// a time; `nil` when any of them lies outside the body.
  static func bits(_ body: [UInt8], at offset: Int, count: Int) -> UInt64? {
    guard offset >= 0, count >= 1, count <= 64, offset + count <= body.count * 8 else {
      return nil
    }
    var value: UInt64 = 0
    for bit in 0..<count where body[(offset + bit) / 8] >> UInt8((offset + bit) % 8) & 1 != 0 {
      value |= 1 << UInt64(bit)
    }
    return value
  }

  static func signExtend(_ raw: UInt64, bits: Int) -> Int64 {
    guard bits < 64, raw >> UInt64(bits - 1) & 1 != 0 else { return Int64(bitPattern: raw) }
    return Int64(bitPattern: raw | ~UInt64(0) << UInt64(bits))
  }
}

/// Writes short items of a report descriptor in their smallest encoding.
struct HidWriter {
  var bytes: [UInt8] = []

  mutating func item(type: UInt8, tag: UInt8, _ value: UInt32, size: Int? = nil) {
    let width = size ?? (value == 0 ? 0 : value < 0x100 ? 1 : value < 0x1_0000 ? 2 : 4)
    bytes.append(tag << 4 | type << 2 | UInt8(width == 4 ? 3 : width))
    for index in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(8 * index))) }
  }
  mutating func signed(type: UInt8, tag: UInt8, _ value: Int64) {
    let width = value >= -128 && value <= 127 ? 1 : value >= -32768 && value <= 32767 ? 2 : 4
    item(type: type, tag: tag, UInt32(truncatingIfNeeded: value), size: width)
  }
  mutating func page(_ value: UInt16) { item(type: 1, tag: 0x0, UInt32(value), size: value < 0x100 ? 1 : 2) }
  mutating func logical(_ minimum: Int64, _ maximum: Int64) {
    signed(type: 1, tag: 0x1, minimum)
    signed(type: 1, tag: 0x2, maximum)
  }
  mutating func size(_ value: UInt32) { item(type: 1, tag: 0x7, value, size: value < 0x100 ? 1 : 2) }
  mutating func count(_ value: UInt32) { item(type: 1, tag: 0x9, value, size: value < 0x100 ? 1 : 2) }
  mutating func id(_ value: UInt8) { item(type: 1, tag: 0x8, UInt32(value), size: 1) }
  mutating func usage(_ value: UInt32) {
    item(type: 2, tag: 0x0, value, size: value < 0x100 ? 1 : value < 0x1_0000 ? 2 : 4)
  }
  mutating func range(_ first: UInt32, _ last: UInt32) {
    let width = last < 0x100 ? 1 : last < 0x1_0000 ? 2 : 4
    item(type: 2, tag: 0x1, first, size: width)
    item(type: 2, tag: 0x2, last, size: width)
  }
  mutating func collection(_ kind: UInt8) { item(type: 0, tag: 0xa, UInt32(kind), size: 1) }
  mutating func end() { item(type: 0, tag: 0xc, 0, size: 0) }
  /// Input (0), Output (1) or Feature (2) with the given data bits.
  mutating func main(_ kind: UInt8, _ flags: UInt32) {
    item(type: 0, tag: [0x8, 0x9, 0xb][Int(kind % 3)], flags, size: flags < 0x100 ? 1 : 2)
  }

  /// A descriptor grown from fuzz bytes out of items that each have one
  /// meaning, so most results are sound by the model's reading.
  static func generated(_ reader: inout FuzzBytes) -> [UInt8] {
    var w = HidWriter()
    let plan = reader.u8()
    let useIDs = plan & 1 != 0
    let steps = Int(plan >> 1 & 31)
    let applications: [(UInt16, UInt32)] = [(1, 6), (1, 2), (0x0d, 5), (0x0d, 4), (0x0c, 1), (1, 5)]
    let application = applications[Int(plan >> 6) % applications.count]
    w.page(application.0)
    w.usage(application.1)
    w.collection(1)
    if useIDs { w.id(1) }
    w.logical(0, 255)
    w.size(8)
    w.count(1)
    var depth = 1
    var pushes = 0
    var mains = 0
    let pages: [UInt16] = [1, 7, 9, 0x0c, 0x0d, 0xff00]
    let ranges: [(Int64, Int64)] = [
      (0, 1), (0, 255), (-127, 127), (0, 1023), (-32768, 32767), (0, 0x7fff_ffff), (1, 8),
      (-1, 1), (0, 101), (-2_147_483_648, 2_147_483_647),
    ]
    let sizes: [UInt32] = [1, 2, 3, 4, 7, 8, 12, 16, 24, 31, 32]
    let flags: [UInt32] = [0x02, 0x00, 0x01, 0x06, 0x03, 0x42, 0x102, 0x22]
    for _ in 0..<steps {
      let op = reader.u8()
      let value = reader.u8()
      switch op % 12 {
      case 0: w.page(pages[Int(value) % pages.count])
      case 1:
        let range = ranges[Int(value) % ranges.count]
        w.logical(range.0, range.1)
      case 2: w.size(sizes[Int(value) % sizes.count])
      case 3: w.count(value & 0x80 != 0 ? 64 + UInt32(value & 0x3f) : 1 + UInt32(value % 8))
      case 4:
        w.usage(value & 0x80 != 0 ? 0x000d_0000 | 0x50 + UInt32(value & 0xf) : 1 + UInt32(value & 0x7f))
      case 5: w.range(1 + UInt32(value & 0xf), 1 + UInt32(value & 0xf) + UInt32(value >> 4))
      case 6, 7:
        w.main(value, flags[Int(value / 3) % flags.count])
        mains += 1
      case 8:
        if depth < 5 {
          w.usage(UInt32(value & 0x7f))
          w.collection(value & 1 == 0 ? 0 : 2)
          depth += 1
        }
      case 9:
        if depth > 1 {
          w.end()
          depth -= 1
        }
      case 10:
        if useIDs { w.id(1 + value % 4) }
      default:
        if value & 1 == 0, pushes < 3 {
          w.item(type: 1, tag: 0xa, 0, size: 0)
          pushes += 1
        } else if pushes > 0, !useIDs {
          w.item(type: 1, tag: 0xb, 0, size: 0)
          pushes -= 1
        } else {
          // A string index and a long item: both carry nothing a host reads.
          w.item(type: 2, tag: 0x7, UInt32(value), size: 1)
          w.bytes += [0xfe, 2, 0xf0, value, value]
        }
      }
    }
    if mains == 0 {
      w.usage(0x30)
      w.main(0, 0x02)
    }
    while depth > 0 {
      w.end()
      depth -= 1
    }
    return w.bytes
  }
}

// HID report descriptor parsing (Device Class Definition for HID 1.11,
// section 6.2.2). DeviceKit presents every input device as HID
// (DeviceKit.md section 13.2), so this is the one place the layout of an
// input report is learned, for USB, I2C and Bluetooth devices and for the
// descriptors Tessera's own translating drivers publish.
//
// Every byte is device-controlled. Parsing is fail-closed and bounded: a
// descriptor that is malformed, ambiguous or larger than the limits below is
// refused whole, never repaired into a partly usable device.

public enum HIDLimits {
  /// Longest report descriptor accepted, in bytes.
  public static let descriptorBytes = 4096
  /// Most fields (main items that carry data) in one descriptor.
  public static let fields = 1024
  /// Deepest collection nesting.
  public static let collectionDepth = 16
  /// Deepest Push nesting of the global item table.
  public static let globalStackDepth = 8
  /// Longest single report, in bytes, excluding the report ID prefix.
  public static let reportBytes = 4096
  /// Most local usages queued for one main item.
  public static let usagesPerItem = 1024
  /// Widest field element whose value is extracted as a number.
  public static let elementBits = 32
}

public enum HIDReportKind: UInt8, Equatable, Hashable, Sendable {
  case input = 0
  case output = 1
  case feature = 2
}

/// A 32-bit extended usage: usage page in the high half, usage ID in the low.
public struct HIDUsage: Equatable, Hashable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public init(page: UInt16, id: UInt16) { rawValue = UInt32(page) << 16 | UInt32(id) }
  public var page: UInt16 { UInt16(rawValue >> 16) }
  public var id: UInt16 { UInt16(truncatingIfNeeded: rawValue) }
}

/// The data bits of an Input, Output or Feature main item.
public struct HIDFieldFlags: OptionSet, Equatable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let constant = HIDFieldFlags(rawValue: 1 << 0)
  public static let variable = HIDFieldFlags(rawValue: 1 << 1)
  public static let relative = HIDFieldFlags(rawValue: 1 << 2)
  public static let wrap = HIDFieldFlags(rawValue: 1 << 3)
  public static let nonLinear = HIDFieldFlags(rawValue: 1 << 4)
  public static let noPreferred = HIDFieldFlags(rawValue: 1 << 5)
  public static let nullState = HIDFieldFlags(rawValue: 1 << 6)
  public static let volatile = HIDFieldFlags(rawValue: 1 << 7)
  public static let bufferedBytes = HIDFieldFlags(rawValue: 1 << 8)
}

/// The usages of one field: an explicit list, or an inclusive range that is
/// never expanded (a keyboard's key array names hundreds of usages).
public enum HIDUsageSet: Equatable, Sendable {
  case list([HIDUsage])
  case range(first: HIDUsage, last: HIDUsage)

  public var count: Int {
    switch self {
    case .list(let usages): return usages.count
    case .range(let first, let last): return Int(last.rawValue - first.rawValue) + 1
    }
  }
  public subscript(index: Int) -> HIDUsage? {
    guard index >= 0, index < count else { return nil }
    switch self {
    case .list(let usages): return usages[index]
    case .range(let first, _): return HIDUsage(rawValue: first.rawValue + UInt32(index))
    }
  }
}

/// One Input, Output or Feature main item: `count` elements of `bitSize`
/// bits starting `bitOffset` bits into the report body (after the report ID
/// byte, when the device uses report IDs).
public struct HIDField: Equatable, Sendable {
  public let kind: HIDReportKind
  public let reportID: UInt8
  public let bitOffset: Int
  public let bitSize: Int
  public let count: Int
  public let flags: HIDFieldFlags
  public let logicalMinimum: Int64
  public let logicalMaximum: Int64
  public let physicalMinimum: Int64
  public let physicalMaximum: Int64
  public let unitExponent: Int8
  public let unit: UInt32
  /// Empty for padding.
  public let usages: HIDUsageSet
  /// Index into `HIDReportDescriptor.collections` of the innermost enclosing
  /// collection.
  public let collection: Int

  public var isArray: Bool { !flags.contains(.variable) && !flags.contains(.constant) }

  /// The usage of element `index` of a variable field. When there are fewer
  /// usages than elements the last usage repeats (HID 1.11 section 6.2.2.8).
  public func usage(ofElement index: Int) -> HIDUsage? {
    guard index >= 0, index < count, usages.count != 0 else { return nil }
    return usages[min(index, usages.count - 1)]
  }
}

public struct HIDCollection: Equatable, Sendable {
  public enum Kind: UInt8, Equatable, Sendable {
    case physical = 0
    case application = 1
    case logical = 2
    case report = 3
    case namedArray = 4
    case usageSwitch = 5
    case usageModifier = 6
  }
  /// The raw collection type: 0x00 to 0x06 are `Kind`, 0x80 to 0xFF are
  /// vendor-defined.
  public let rawKind: UInt8
  public let usage: HIDUsage
  /// Index of the enclosing collection, or `nil` at the top level.
  public let parent: Int?
  public var kind: Kind? { Kind(rawValue: rawKind) }
}

/// The identity and size of one report a device can send or receive.
public struct HIDReportShape: Equatable, Sendable {
  public let kind: HIDReportKind
  public let reportID: UInt8
  /// Size of the report body in bits, excluding the report ID byte.
  public let bitLength: Int
  public var byteLength: Int { (bitLength + 7) / 8 }
}

public enum HIDDescriptorError: Error, Equatable, Sendable {
  case tooLarge
  case truncatedItem
  case reservedItem
  case unbalancedCollection
  case collectionTooDeep
  case globalStackOverflow
  case globalStackUnderflow
  case missingReportGeometry
  case invalidReportID
  case mixedReportIDs
  case invalidLogicalRange
  case invalidUsageRange
  case unsupportedElementSize
  case reportTooLarge
  case tooManyFields
  case tooManyUsages
  case mainItemOutsideApplication
  case unbalancedDelimiter
  case invalidDelimiter
  case noReports
}

public struct HIDReportDescriptor: Equatable, Sendable {
  public let fields: [HIDField]
  public let collections: [HIDCollection]
  public let reports: [HIDReportShape]
  /// Whether reports carry a leading report ID byte.
  public let usesReportIDs: Bool
  /// Field indices per report, so reading one report never walks the fields
  /// of the others.
  private let fieldIndex: [UInt16: Range<Int>]
  private let fieldOrder: [Int]
  private let shapeIndex: [UInt16: Int]

  /// The fields of one report, in descriptor order.
  public func fieldIndices(_ kind: HIDReportKind, reportID: UInt8) -> ArraySlice<Int> {
    guard let range = fieldIndex[UInt16(kind.rawValue) << 8 | UInt16(reportID)] else { return [] }
    return fieldOrder[range]
  }

  /// The usages of the top-level application collections, in descriptor
  /// order: what the device is (keyboard, mouse, touch screen, …).
  /// `primaryApplication` is the one published as `hid.usagePage` and
  /// `hid.usage`.
  public var applications: [HIDUsage] {
    collections.filter { $0.parent == nil }.map(\.usage)
  }

  public func shape(_ kind: HIDReportKind, reportID: UInt8) -> HIDReportShape? {
    shapeIndex[UInt16(kind.rawValue) << 8 | UInt16(reportID)].map { reports[$0] }
  }

  /// The outermost (application) collection a field belongs to.
  public func application(of field: HIDField) -> HIDUsage {
    var index = field.collection
    while let parent = collections[index].parent { index = parent }
    return collections[index].usage
  }

  private struct Globals {
    var usagePage: UInt16 = 0
    var logicalMinimum: Int64 = 0
    var logicalMaximum: Int64 = 0
    var logicalMaximumRaw: UInt32 = 0
    var physicalMinimum: Int64 = 0
    var physicalMaximum: Int64 = 0
    var unitExponent: Int8 = 0
    var unit: UInt32 = 0
    var reportSize: Int?
    var reportCount: Int?
    var reportID: UInt8 = 0
  }
  /// One usage-carrying local item in declaration order: a single usage or
  /// one Usage Minimum/Maximum pair. HID 1.11 section 6.2.2.8 assigns
  /// usages to controls in declaration order, so singles and a range must
  /// keep their relative positions rather than sorting every single before
  /// the range.
  private enum UsageEntry: Equatable {
    case usage(HIDUsage)
    case range(first: HIDUsage, last: HIDUsage)

    var firstUsage: HIDUsage {
      switch self {
      case .usage(let usage): return usage
      case .range(let first, _): return first
      }
    }
  }
  private struct Locals {
    var entries: [UsageEntry] = []
    var minimum: HIDUsage?
    var maximum: HIDUsage?
    var delimiterDepth = 0
    var sawDelimiter = false
    var inFirstAlternative = false
    var alternativeSeen = false
  }
  private struct ReportKey: Hashable {
    let kind: HIDReportKind
    let id: UInt8
  }

  public init(bytes: [UInt8]) throws(HIDDescriptorError) {
    guard bytes.count <= HIDLimits.descriptorBytes else { throw .tooLarge }
    var globals = Globals()
    var stack: [Globals] = []
    var locals = Locals()
    var fields: [HIDField] = []
    var collections: [HIDCollection] = []
    var open: [Int] = []
    var bitLengths: [ReportKey: Int] = [:]
    var order: [ReportKey] = []
    var sawReportID = false
    var sawFieldWithoutID = false

    var at = 0
    while at < bytes.count {
      let prefix = bytes[at]
      at += 1
      if prefix == 0xfe {
        // Long item: size byte, tag byte, data. No long item is defined; it
        // is skipped as the class definition requires.
        guard at + 2 <= bytes.count, at + 2 + Int(bytes[at]) <= bytes.count else {
          throw .truncatedItem
        }
        at += 2 + Int(bytes[at])
        continue
      }
      let size = [0, 1, 2, 4][Int(prefix & 3)]
      guard at + size <= bytes.count else { throw .truncatedItem }
      var raw: UInt32 = 0
      for index in 0..<size { raw |= UInt32(bytes[at + index]) << (8 * UInt32(index)) }
      at += size
      let signed: Int64
      switch size {
      case 1: signed = Int64(Int8(truncatingIfNeeded: raw))
      case 2: signed = Int64(Int16(truncatingIfNeeded: raw))
      case 4: signed = Int64(Int32(truncatingIfNeeded: raw))
      default: signed = 0
      }
      let tag = prefix >> 4

      switch (prefix >> 2) & 3 {
      case 0:  // Main
        switch tag {
        case 0x8, 0x9, 0xb:
          let kind: HIDReportKind = tag == 0x8 ? .input : tag == 0x9 ? .output : .feature
          guard let collection = open.last else { throw .mainItemOutsideApplication }
          guard let bitSize = globals.reportSize, let count = globals.reportCount else {
            throw .missingReportGeometry
          }
          if globals.reportID == 0 { sawFieldWithoutID = true }
          guard !(sawReportID && sawFieldWithoutID) else { throw .mixedReportIDs }
          let flags = HIDFieldFlags(rawValue: raw & 0x1ff)
          let key = ReportKey(kind: kind, id: globals.reportID)
          let offset = bitLengths[key] ?? 0
          let (span, overflow) = bitSize.multipliedReportingOverflow(by: count)
          guard !overflow, offset + span <= HIDLimits.reportBytes * 8 else { throw .reportTooLarge }
          if bitLengths[key] == nil { order.append(key) }
          bitLengths[key] = offset + span
          if count != 0, bitSize != 0 {
            // Delimiters name aliases of one variable control. The class
            // definition forbids them on array items, whose usages already
            // name independent controls.
            guard !locals.sawDelimiter || flags.contains(.variable) || flags.contains(.constant)
            else { throw .invalidDelimiter }
            let minimum = globals.logicalMinimum
            var maximum = globals.logicalMaximum
            if !flags.contains(.constant) {
              guard bitSize <= HIDLimits.elementBits || flags.contains(.bufferedBytes) else {
                throw .unsupportedElementSize
              }
              // A maximum written in fewer bytes than its value needs reads
              // as negative; with a non-negative minimum it is the unsigned
              // value the author meant (a near-universal descriptor habit).
              if minimum >= 0, maximum < minimum { maximum = Int64(globals.logicalMaximumRaw) }
              guard minimum <= maximum else { throw .invalidLogicalRange }
            }
            let usages: HIDUsageSet
            if flags.contains(.constant) {
              usages = .list([])
            } else if locals.entries.count == 1, case .range(let first, let last) = locals.entries[0] {
              // A lone range stays unexpanded: a keyboard's key array names
              // hundreds of usages.
              usages = .range(first: first, last: last)
            } else {
              // Singles and a range expand in declaration order, bounded.
              var list: [HIDUsage] = []
              for entry in locals.entries {
                switch entry {
                case .usage(let usage):
                  list.append(usage)
                case .range(let first, let last):
                  let extra = Int(last.rawValue - first.rawValue) + 1
                  guard list.count + extra <= HIDLimits.usagesPerItem else {
                    throw .tooManyUsages
                  }
                  for offset in 0..<extra {
                    list.append(HIDUsage(rawValue: first.rawValue + UInt32(offset)))
                  }
                }
              }
              usages = .list(list)
            }
            guard fields.count < HIDLimits.fields else { throw .tooManyFields }
            fields.append(
              HIDField(
                kind: kind, reportID: globals.reportID, bitOffset: offset, bitSize: bitSize,
                count: count, flags: flags, logicalMinimum: minimum, logicalMaximum: maximum,
                physicalMinimum: globals.physicalMinimum, physicalMaximum: globals.physicalMaximum,
                unitExponent: globals.unitExponent, unit: globals.unit, usages: usages,
                collection: collection))
          }
        case 0xa:
          guard open.count < HIDLimits.collectionDepth else { throw .collectionTooDeep }
          let rawKind = UInt8(truncatingIfNeeded: raw)
          guard rawKind <= 0x06 || rawKind >= 0x80 else { throw .reservedItem }
          // Data lives inside an application collection; anything else at the
          // top level is not a device the input service can name. Aliases are
          // not defined for an application collection's usage.
          guard !open.isEmpty || rawKind == HIDCollection.Kind.application.rawValue else {
            throw .mainItemOutsideApplication
          }
          guard rawKind != HIDCollection.Kind.application.rawValue || !locals.sawDelimiter
          else { throw .invalidDelimiter }
          collections.append(
            HIDCollection(
              rawKind: rawKind,
              usage: locals.entries.first?.firstUsage ?? HIDUsage(rawValue: 0),
              parent: open.last))
          open.append(collections.count - 1)
        case 0xc:
          guard open.popLast() != nil else { throw .unbalancedCollection }
        default:
          throw .reservedItem
        }
        guard locals.delimiterDepth == 0 else { throw .unbalancedDelimiter }
        locals = Locals()

      case 1:  // Global
        switch tag {
        case 0x0: globals.usagePage = UInt16(truncatingIfNeeded: raw)
        case 0x1:
          globals.logicalMinimum = signed
        case 0x2:
          globals.logicalMaximum = signed
          globals.logicalMaximumRaw = raw
        case 0x3: globals.physicalMinimum = signed
        case 0x4: globals.physicalMaximum = signed
        case 0x5:
          // A four-bit two's complement exponent in the low nibble.
          let nibble = Int8(truncatingIfNeeded: raw & 0xf)
          globals.unitExponent = nibble > 7 ? nibble - 16 : nibble
        case 0x6: globals.unit = raw
        case 0x7:
          guard raw <= UInt32(HIDLimits.reportBytes * 8) else { throw .reportTooLarge }
          globals.reportSize = Int(raw)
        case 0x8:
          guard raw != 0, raw <= 255 else { throw .invalidReportID }
          guard !sawFieldWithoutID else { throw .mixedReportIDs }
          globals.reportID = UInt8(raw)
          sawReportID = true
        case 0x9:
          guard raw <= UInt32(HIDLimits.reportBytes * 8) else { throw .reportTooLarge }
          globals.reportCount = Int(raw)
        case 0xa:
          guard stack.count < HIDLimits.globalStackDepth else { throw .globalStackOverflow }
          stack.append(globals)
        case 0xb:
          guard let saved = stack.popLast() else { throw .globalStackUnderflow }
          globals = saved
        default:
          throw .reservedItem
        }

      case 2:  // Local
        // A four-byte usage carries its own page; shorter ones take the
        // current usage page.
        let usage =
          size == 4 ? HIDUsage(rawValue: raw) : HIDUsage(page: globals.usagePage, id: UInt16(raw))
        // Inside a delimited set only the first alternative is used, as
        // every host does; the others name the same control differently.
        let ignored = locals.delimiterDepth != 0 && !locals.inFirstAlternative
        switch tag {
        case 0x0:
          if ignored { break }
          guard locals.entries.count < HIDLimits.usagesPerItem else { throw .tooManyUsages }
          locals.entries.append(.usage(usage))
          if locals.delimiterDepth != 0 { locals.inFirstAlternative = false }
        case 0x1:
          if !ignored { locals.minimum = usage }
        case 0x2:
          if ignored { break }
          guard let first = locals.minimum, first.page == usage.page,
            first.rawValue <= usage.rawValue
          else { throw .invalidUsageRange }
          // One range per item; a later one replaces an earlier one only
          // when nothing consumed it, which is how hosts read it too. The
          // replacement keeps the later pair's declaration position.
          if let earlier = locals.entries.firstIndex(where: {
            if case .range = $0 { return true }
            return false
          }) {
            locals.entries.remove(at: earlier)
          }
          guard locals.entries.count < HIDLimits.usagesPerItem else { throw .tooManyUsages }
          locals.entries.append(.range(first: first, last: usage))
          locals.minimum = nil
          if locals.delimiterDepth != 0 { locals.inFirstAlternative = false }
        case 0xa:
          switch raw {
          case 1:
            guard locals.delimiterDepth == 0 else { throw .unbalancedDelimiter }
            locals.delimiterDepth = 1
            locals.sawDelimiter = true
            locals.inFirstAlternative = !locals.alternativeSeen
            locals.alternativeSeen = true
          case 0:
            guard locals.delimiterDepth == 1 else { throw .unbalancedDelimiter }
            locals.delimiterDepth = 0
          default: throw .unbalancedDelimiter
          }
        case 0x3, 0x4, 0x5, 0x7, 0x8, 0x9:
          break  // Designator and string indices: not needed to read reports.
        default:
          throw .reservedItem
        }

      default:
        throw .reservedItem
      }
    }
    guard open.isEmpty else { throw .unbalancedCollection }
    guard locals.delimiterDepth == 0 else { throw .unbalancedDelimiter }
    guard !order.isEmpty else { throw .noReports }
    self.fields = fields
    self.collections = collections
    self.reports = order.map {
      HIDReportShape(kind: $0.kind, reportID: $0.id, bitLength: bitLengths[$0]!)
    }
    self.usesReportIDs = sawReportID
    // Group field indices by report with a stable counting pass.
    var counts: [UInt16: Int] = [:]
    for field in fields {
      counts[UInt16(field.kind.rawValue) << 8 | UInt16(field.reportID), default: 0] += 1
    }
    var starts: [UInt16: Int] = [:]
    var index: [UInt16: Range<Int>] = [:]
    var next = 0
    for key in order {
      let packed = UInt16(key.kind.rawValue) << 8 | UInt16(key.id)
      let count = counts[packed] ?? 0
      starts[packed] = next
      index[packed] = next..<next + count
      next += count
    }
    var grouped = [Int](repeating: 0, count: fields.count)
    for (position, field) in fields.enumerated() {
      let packed = UInt16(field.kind.rawValue) << 8 | UInt16(field.reportID)
      grouped[starts[packed]!] = position
      starts[packed]! += 1
    }
    fieldIndex = index
    var shapes: [UInt16: Int] = [:]
    for (position, key) in order.enumerated() {
      shapes[UInt16(key.kind.rawValue) << 8 | UInt16(key.id)] = position
    }
    shapeIndex = shapes
    fieldOrder = grouped
  }
}

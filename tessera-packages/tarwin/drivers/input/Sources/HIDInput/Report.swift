// Reading and building reports against a parsed descriptor. Report bytes come
// from the device and are never trusted: a report whose ID the descriptor
// does not declare, or that is shorter than its declared size, is refused.

public enum HIDReportError: Error, Equatable, Sendable {
  case empty
  case unknownReport
  case truncated
  case noSuchControl
  case valueOutOfRange
}

extension HIDReportDescriptor {
  /// Checks that `bytes` is a report this descriptor declares, at least at
  /// its declared size, and returns its report ID. Copies nothing.
  public func check(_ bytes: borrowing [UInt8], kind: HIDReportKind) -> Result<UInt8, HIDReportError>
  {
    guard bytes.count > 0 else { return .failure(.empty) }
    let id = usesReportIDs ? bytes[0] : 0
    guard let shape = shape(kind, reportID: id) else { return .failure(.unknownReport) }
    guard bytes.count - (usesReportIDs ? 1 : 0) >= shape.byteLength else {
      return .failure(.truncated)
    }
    return .success(id)
  }
}

/// One report as it travelled on the bus (with its report ID prefix when the
/// device uses report IDs), checked against the descriptor.
public struct HIDReport: Sendable {
  public let kind: HIDReportKind
  public let reportID: UInt8
  /// The report body, after the report ID byte.
  public let body: ArraySlice<UInt8>

  public init(
    _ bytes: [UInt8], kind: HIDReportKind, descriptor: borrowing HIDReportDescriptor
  ) throws(HIDReportError) {
    guard let first = bytes.first else { throw .empty }
    let id = descriptor.usesReportIDs ? first : 0
    guard let shape = descriptor.shape(kind, reportID: id) else { throw .unknownReport }
    let body = descriptor.usesReportIDs ? bytes.dropFirst() : bytes[...]
    // Trailing bytes beyond the declared size are ignored (devices pad to
    // the endpoint's packet size); missing bytes are never invented.
    guard body.count >= shape.byteLength else { throw .truncated }
    self.kind = kind
    self.reportID = id
    self.body = body.prefix(shape.byteLength)
  }

  private func bits(at offset: Int, count: Int) -> UInt32 {
    var value: UInt64 = 0
    let firstByte = offset / 8
    let lastByte = (offset + count - 1) / 8
    var shift: UInt64 = 0
    for index in firstByte...lastByte {
      value |= UInt64(body[body.startIndex + index]) << shift
      shift += 8
    }
    value >>= UInt64(offset % 8)
    return UInt32(truncatingIfNeeded: count == 32 ? value : value & ((1 << UInt64(count)) - 1))
  }

  /// The raw contents of element `index` of `field`, sign-extended when the
  /// field's logical range is signed. No range check is applied.
  public func rawValue(of field: HIDField, element index: Int) -> Int64? {
    guard field.kind == kind, field.reportID == reportID, index >= 0, index < field.count,
      field.bitSize <= HIDLimits.elementBits
    else { return nil }
    let raw = bits(at: field.bitOffset + index * field.bitSize, count: field.bitSize)
    if field.logicalMinimum < 0, field.bitSize < 64 {
      let shift = UInt32(32 - field.bitSize)
      return Int64(Int32(bitPattern: raw << shift) >> shift)
    }
    return Int64(raw)
  }

  /// The value of a variable field's element, or `nil` when the device
  /// reports no value there: a value outside the logical range is the HID
  /// null state (section 6.2.2.5), never a number to act on.
  public func value(of field: HIDField, element index: Int) -> Int64? {
    guard !field.isArray, !field.flags.contains(.constant),
      let raw = rawValue(of: field, element: index),
      raw >= field.logicalMinimum, raw <= field.logicalMaximum
    else { return nil }
    return raw
  }

  /// Calls `body` for every control the report carries a value for: each
  /// in-range element of a variable field, and each asserted selector of an
  /// array field (with value 1).
  public func forEachControl(
    in descriptor: borrowing HIDReportDescriptor,
    _ body: (_ usage: HIDUsage, _ value: Int64, _ field: HIDField) -> Void
  ) {
    for position in descriptor.fieldIndices(kind, reportID: reportID) {
      let field = descriptor.fields[position]
      if field.flags.contains(.constant) || field.bitSize > HIDLimits.elementBits { continue }
      for element in 0..<field.count {
        if field.isArray {
          guard let raw = rawValue(of: field, element: element),
            raw >= field.logicalMinimum, raw <= field.logicalMaximum,
            let usage = field.usages[Int(raw - field.logicalMinimum)],
            usage.id != 0
          else { continue }
          body(usage, 1, field)
        } else if let value = value(of: field, element: element),
          let usage = field.usage(ofElement: element)
        {
          body(usage, value, field)
        }
      }
    }
  }
}

/// Builds an output or feature report: every control starts at zero (for an
/// array, no selection) and is set by usage.
public struct HIDReportBuilder: Sendable {
  public let kind: HIDReportKind
  public let reportID: UInt8
  private var body: [UInt8]
  private let usesReportIDs: Bool

  public init?(_ kind: HIDReportKind, reportID: UInt8, descriptor: borrowing HIDReportDescriptor) {
    guard let shape = descriptor.shape(kind, reportID: reportID) else { return nil }
    self.kind = kind
    self.reportID = reportID
    body = [UInt8](repeating: 0, count: shape.byteLength)
    usesReportIDs = descriptor.usesReportIDs
  }

  /// Starts from a report as the device holds it, so that setting some
  /// controls leaves the others as they were. Nil unless `bytes` is a report
  /// the descriptor declares, at its declared size or longer.
  public init?(
    modifying bytes: [UInt8], kind: HIDReportKind, descriptor: borrowing HIDReportDescriptor
  ) {
    guard let report = try? HIDReport(bytes, kind: kind, descriptor: descriptor) else {
      return nil
    }
    self.kind = kind
    reportID = report.reportID
    body = Array(report.body)
    usesReportIDs = descriptor.usesReportIDs
  }

  private mutating func store(_ value: UInt32, at offset: Int, count: Int) {
    for bit in 0..<count {
      let position = offset + bit
      let mask = UInt8(1) << UInt8(position % 8)
      if value >> UInt32(bit) & 1 != 0 {
        body[position / 8] |= mask
      } else {
        body[position / 8] &= ~mask
      }
    }
  }

  /// Sets the first variable control named `usage` in this report.
  public mutating func set(
    _ usage: HIDUsage, to value: Int64, descriptor: borrowing HIDReportDescriptor
  ) throws(HIDReportError) {
    for position in descriptor.fieldIndices(kind, reportID: reportID) {
      let field = descriptor.fields[position]
      if field.isArray || field.flags.contains(.constant) || field.bitSize > HIDLimits.elementBits {
        continue
      }
      for element in 0..<field.count where field.usage(ofElement: element) == usage {
        guard value >= field.logicalMinimum, value <= field.logicalMaximum else {
          throw .valueOutOfRange
        }
        store(
          UInt32(truncatingIfNeeded: value), at: field.bitOffset + element * field.bitSize,
          count: field.bitSize)
        return
      }
    }
    throw .noSuchControl
  }

  /// The report as it travels on the bus.
  public var bytes: [UInt8] { usesReportIDs ? [reportID] + body : body }
}

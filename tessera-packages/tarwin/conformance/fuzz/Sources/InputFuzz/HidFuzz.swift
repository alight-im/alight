import FuzzCore
import HIDInput

/// Malformed-input harness for HID report descriptors and reports (Tarwin
/// sections 25.2 and 30: a device is outside the trusted computing base, and
/// an input device's descriptor and every report are bytes it chose).
///
/// Byte 0 picks how the descriptor is made:
///
///   even  a length byte and that many descriptor bytes, as given
///   odd   a descriptor grown from the following bytes out of well-formed
///         items (`HidWriter.generated`)
///
/// The rest is a list of reports and controls to set, each judged against
/// the accepted descriptor with the harness's own bit arithmetic.
public enum HidFuzz: FuzzTarget {
  public static let name = "hid"
  public static let surface = "hid-report-descriptors-and-reports"
  public static let maximumInputBytes = 512
  public static let failureVocabulary = [
    "sound-descriptor-refused", "malformed-descriptor-accepted", "descriptor-not-deterministic",
    "fields-differ", "field-usages-differ", "collections-differ", "report-shapes-differ",
    "report-id-use-differs", "accepted-over-limits", "accepted-empty-field",
    "accepted-field-outside-report", "accepted-fields-overlap", "accepted-report-not-tiled",
    "accepted-duplicate-report", "accepted-collection-invalid", "accepted-logical-range-empty",
    "accepted-element-too-wide", "accepted-mixed-report-ids", "field-index-differs",
    "application-differs", "report-check-differs", "report-accept-differs",
    "report-body-differs", "element-value-differs", "element-range-ignored",
    "element-outside-field-read", "element-of-other-report-read", "controls-differ",
    "builder-refused-declared-report", "builder-not-zeroed", "builder-for-undeclared-report",
    "builder-modifying-differs", "builder-set-outcome-differs", "builder-wrote-other-bits",
    "builder-changed-on-refusal",
  ]

  static var limits: HidModel.Limits {
    HidModel.Limits(
      reportBits: HIDLimits.reportBytes * 8, fields: HIDLimits.fields,
      depth: HIDLimits.collectionDepth, stack: HIDLimits.globalStackDepth,
      usages: HIDLimits.usagesPerItem, elementBits: HIDLimits.elementBits,
      descriptorBytes: HIDLimits.descriptorBytes)
  }

  public static func seeds() -> [[UInt8]] { HidSeeds.seeds() }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let selector = reader.u8()
    let bytes: [UInt8]
    var result: FuzzEvaluation
    if selector & 1 == 0 {
      result = FuzzEvaluation(outcome: "raw")
      bytes = reader.take(Int(reader.u8()))
    } else {
      result = FuzzEvaluation(outcome: "generated")
      bytes = HidWriter.generated(&reader)
    }
    result.edge("outcome:\(result.outcome)")
    let verdict = HidModel.read(bytes, limits: limits)
    var parsed: HIDReportDescriptor?
    do {
      parsed = try HIDReportDescriptor(bytes: bytes)
    } catch {
      result.edge("refused:\(error)")
    }
    switch verdict {
    case .sound(let layout):
      result.edge("model:sound")
      result.require(parsed != nil, "sound-descriptor-refused")
      if let parsed { compare(layout, parsed, &result) }
    case .malformed(let why):
      result.edge("model:malformed:\(why)")
      result.require(parsed == nil, "malformed-descriptor-accepted")
    case .undecided(let why):
      result.edge("model:undecided:\(why):\(parsed != nil)")
    }
    guard let parsed else { return result }
    result.require((try? HIDReportDescriptor(bytes: bytes)) == parsed, "descriptor-not-deterministic")
    guard invariants(parsed, &result) else { return result }
    result.edge("fields:\(min(parsed.fields.count, 6))")
    result.edge("reports:\(min(parsed.reports.count, 5)):ids:\(parsed.usesReportIDs)")
    result.edge("kind:\(parsed.kinds.first.map { "\($0)" } ?? "none")")
    var steps = 0
    while !reader.exhausted, steps < 6 {
      steps += 1
      exercise(parsed, &reader, &result)
    }
    return result
  }

  // MARK: Descriptor

  static func compare(_ layout: HidLayout, _ parsed: HIDReportDescriptor, _ result: inout FuzzEvaluation) {
    result.require(parsed.usesReportIDs == layout.usesIDs, "report-id-use-differs")
    let shapes = parsed.reports
    result.require(
      shapes.count == layout.reports.count
        && zip(shapes, layout.reports).allSatisfy {
          $0.kind.rawValue == $1.kind && $0.reportID == $1.id && $0.bitLength == $1.bits
        }, "report-shapes-differ")
    let collections = parsed.collections.map {
      HidModelCollection(kind: $0.rawKind, usage: $0.usage.rawValue, parent: $0.parent)
    }
    result.require(collections == layout.collections, "collections-differ")
    guard parsed.fields.count == layout.fields.count else {
      result.fail("fields-differ")
      return
    }
    for (field, model) in zip(parsed.fields, layout.fields) {
      var same =
        field.kind.rawValue == model.kind && field.reportID == model.id
        && field.bitOffset == model.offset && field.bitSize == model.size
        && field.count == model.count && field.flags.rawValue == model.flags
      if !model.constant {
        same = same && field.logicalMinimum == model.minimum && field.logicalMaximum == model.maximum
      }
      result.require(same, "fields-differ")
      var usagesSame = field.usages.count == model.usages.count
      let total = model.usages.count
      for index in 0..<min(total, 4096) where index < 48 || index >= total - 2 {
        usagesSame = usagesSame && field.usages[index]?.rawValue == model.usages.usage(at: index)
      }
      if model.usages.segments.count > 1 { result.edge("usages:mixed") }
      result.require(usagesSame, "field-usages-differ")
    }
  }

  /// What must hold of any descriptor the package accepts, whatever the
  /// model made of it. False when later steps could not rely on it.
  static func invariants(_ parsed: HIDReportDescriptor, _ result: inout FuzzEvaluation) -> Bool {
    var sound = true
    func require(_ condition: Bool, _ name: String, _ result: inout FuzzEvaluation) {
      if !condition {
        result.fail(name)
        sound = false
      }
    }
    require(parsed.fields.count <= HIDLimits.fields, "accepted-over-limits", &result)
    var seen: Set<UInt16> = []
    for shape in parsed.reports {
      require(
        seen.insert(UInt16(shape.kind.rawValue) << 8 | UInt16(shape.reportID)).inserted,
        "accepted-duplicate-report", &result)
      require(
        shape.bitLength >= 0 && shape.bitLength <= HIDLimits.reportBytes * 8,
        "accepted-over-limits", &result)
    }
    for (index, collection) in parsed.collections.enumerated() {
      require(
        collection.parent.map { $0 >= 0 && $0 < index } ?? true, "accepted-collection-invalid",
        &result)
    }
    var ends: [UInt16: Int] = [:]
    var withID = false
    var withoutID = false
    for field in parsed.fields {
      if field.reportID == 0 { withoutID = true } else { withID = true }
      require(field.bitSize >= 1 && field.count >= 1, "accepted-empty-field", &result)
      require(
        field.collection >= 0 && field.collection < parsed.collections.count,
        "accepted-collection-invalid", &result)
      guard sound else { return false }
      let key = UInt16(field.kind.rawValue) << 8 | UInt16(field.reportID)
      let shape = parsed.reports.first { $0.kind == field.kind && $0.reportID == field.reportID }
      let (span, overflow) = field.bitSize.multipliedReportingOverflow(by: field.count)
      guard let shape, !overflow, field.bitOffset >= 0,
        field.bitOffset + span <= shape.bitLength
      else {
        require(false, "accepted-field-outside-report", &result)
        return false
      }
      require(field.bitOffset >= ends[key] ?? 0, "accepted-fields-overlap", &result)
      // A report is its fields one after another: nothing lies between two.
      require(field.bitOffset <= ends[key] ?? 0, "accepted-report-not-tiled", &result)
      ends[key] = field.bitOffset + span
      if !field.flags.contains(.constant) {
        require(field.logicalMinimum <= field.logicalMaximum, "accepted-logical-range-empty", &result)
        require(
          field.bitSize <= HIDLimits.elementBits || field.flags.contains(.bufferedBytes),
          "accepted-element-too-wide", &result)
      }
      var top = field.collection
      while let parent = parsed.collections[top].parent { top = parent }
      require(
        parsed.application(of: field) == parsed.collections[top].usage, "application-differs",
        &result)
    }
    require(!(withID && withoutID), "accepted-mixed-report-ids", &result)
    require(parsed.fields.isEmpty || parsed.usesReportIDs == withID, "accepted-mixed-report-ids", &result)
    for shape in parsed.reports {
      let key = UInt16(shape.kind.rawValue) << 8 | UInt16(shape.reportID)
      require((ends[key] ?? 0) == shape.bitLength, "accepted-report-not-tiled", &result)
      let own = parsed.fields.indices.filter {
        parsed.fields[$0].kind == shape.kind && parsed.fields[$0].reportID == shape.reportID
      }
      require(
        Array(parsed.fieldIndices(shape.kind, reportID: shape.reportID)) == own,
        "field-index-differs", &result)
      require(parsed.shape(shape.kind, reportID: shape.reportID) == shape, "field-index-differs", &result)
    }
    return sound
  }

  // MARK: Reports

  /// The harness's own answer to "is this a report the descriptor declares".
  static func judge(_ bytes: [UInt8], _ kind: HIDReportKind, _ d: HIDReportDescriptor)
    -> Result<(id: UInt8, body: [UInt8]), HIDReportError>
  {
    guard let first = bytes.first else { return .failure(.empty) }
    let id = d.usesReportIDs ? first : 0
    guard let shape = d.reports.first(where: { $0.kind == kind && $0.reportID == id }) else {
      return .failure(.unknownReport)
    }
    let skip = d.usesReportIDs ? 1 : 0
    let length = (shape.bitLength + 7) / 8
    guard bytes.count - skip >= length else { return .failure(.truncated) }
    return .success((id, Array(bytes[skip..<skip + length])))
  }

  static func expectedRaw(_ field: HIDField, _ element: Int, _ body: [UInt8]) -> Int64? {
    guard
      let raw = HidModel.bits(body, at: field.bitOffset + element * field.bitSize, count: field.bitSize)
    else { return nil }
    return field.logicalMinimum < 0 ? HidModel.signExtend(raw, bits: field.bitSize) : Int64(raw)
  }

  static func exercise(
    _ d: HIDReportDescriptor, _ reader: inout FuzzBytes, _ result: inout FuzzEvaluation
  ) {
    let op = reader.u8()
    var kind = HIDReportKind(rawValue: op % 3)!
    var bytes: [UInt8]
    if op & 0x40 != 0, !d.reports.isEmpty {
      // A report of a declared identity and about its declared size.
      let shape = d.reports[Int(reader.u8()) % d.reports.count]
      kind = shape.kind
      let wanted = max(0, shape.byteLength + [0, 0, 0, 1, 3, -1, 0, 0][Int(op >> 3 & 7)])
      bytes = (d.usesReportIDs ? [shape.reportID] : []) + reader.take(wanted)
      if op & 0x80 != 0 { while bytes.count < wanted + (d.usesReportIDs ? 1 : 0) { bytes.append(0) } }
    } else {
      bytes = reader.take(Int(reader.u8() & 0x3f))
    }
    let expected = judge(bytes, kind, d)
    switch (d.check(bytes, kind: kind), expected) {
    case (.success(let id), .success(let own)): result.require(id == own.id, "report-check-differs")
    case (.failure(let error), .failure(let own)): result.require(error == own, "report-check-differs")
    default: result.fail("report-check-differs")
    }
    let report: HIDReport
    do {
      report = try HIDReport(bytes, kind: kind, descriptor: d)
    } catch {
      if case .failure(let own) = expected {
        result.require(error == own, "report-accept-differs")
        result.edge("report:\(error)")
      } else {
        result.fail("report-accept-differs")
      }
      result.require(
        HIDReportBuilder(modifying: bytes, kind: kind, descriptor: d) == nil,
        "builder-modifying-differs")
      return
    }
    guard case .success(let own) = expected else {
      result.fail("report-accept-differs")
      return
    }
    result.edge("report:accepted:\(kind)")
    result.require(report.kind == kind && report.reportID == own.id, "report-accept-differs")
    guard Array(report.body) == own.body else {
      result.fail("report-body-differs")
      return
    }
    let body = own.body
    let fields = d.fields.filter { $0.kind == kind && $0.reportID == own.id }
    var controls: [UInt64] = []
    for field in fields {
      result.require(
        report.rawValue(of: field, element: field.count) == nil
          && report.rawValue(of: field, element: -1) == nil, "element-outside-field-read")
      guard field.bitSize <= HIDLimits.elementBits else { continue }
      for element in 0..<field.count {
        guard let raw = expectedRaw(field, element, body) else {
          result.fail("accepted-field-outside-report")
          return
        }
        let inRange = raw >= field.logicalMinimum && raw <= field.logicalMaximum
        if element < 64 || element >= field.count - 8 {
          result.require(report.rawValue(of: field, element: element) == raw, "element-value-differs")
          let value = !field.isArray && !field.flags.contains(.constant) && inRange ? raw : nil
          result.require(report.value(of: field, element: element) == value, "element-range-ignored")
          if field.logicalMinimum < 0 { result.edge("element:signed:\(raw < 0)") }
          if !inRange { result.edge("element:null") }
        }
        guard !field.flags.contains(.constant), inRange else { continue }
        if field.isArray {
          if let usage = field.usages[Int(raw - field.logicalMinimum)], usage.id != 0 {
            controls.append(UInt64(usage.rawValue) << 32 | 1)
            result.edge("control:array")
          }
        } else if let usage = field.usage(ofElement: element) {
          controls.append(UInt64(usage.rawValue) << 32 | UInt64(UInt32(truncatingIfNeeded: raw)))
        }
      }
    }
    if let other = d.fields.first(where: { $0.kind != kind || $0.reportID != own.id }) {
      result.require(report.rawValue(of: other, element: 0) == nil, "element-of-other-report-read")
    }
    var seen: [UInt64] = []
    report.forEachControl(in: d) { usage, value, _ in
      seen.append(UInt64(usage.rawValue) << 32 | UInt64(UInt32(truncatingIfNeeded: value)))
    }
    result.require(seen == controls, "controls-differ")
    result.edge("controls:\(min(controls.count, 4))")

    // Building: a fresh report is zero, a modified one is the report.
    let prefix: [UInt8] = d.usesReportIDs ? [own.id] : []
    if let fresh = HIDReportBuilder(kind, reportID: own.id, descriptor: d) {
      result.require(
        fresh.bytes == prefix + [UInt8](repeating: 0, count: body.count), "builder-not-zeroed")
    } else {
      result.fail("builder-refused-declared-report")
    }
    let absent = reader.u8()
    if !d.reports.contains(where: { $0.kind == kind && $0.reportID == absent }) {
      result.require(
        HIDReportBuilder(kind, reportID: absent, descriptor: d) == nil,
        "builder-for-undeclared-report")
    }
    guard var builder = HIDReportBuilder(modifying: bytes, kind: kind, descriptor: d) else {
      result.fail("builder-modifying-differs")
      return
    }
    result.require(builder.bytes == prefix + body, "builder-modifying-differs")
    let pick = Int(reader.u8())
    let value =
      pick & 0x80 != 0 ? Int64(Int32(bitPattern: reader.u32())) : Int64(Int8(bitPattern: reader.u8()))
    var usage = HIDUsage(rawValue: reader.u32())
    if pick & 0x40 == 0, !fields.isEmpty {
      let field = fields[pick % fields.count]
      usage = field.usage(ofElement: Int(reader.u8()) % field.count) ?? usage
    }
    var target: (field: HIDField, element: Int)?
    search: for field in fields
    where !field.isArray && !field.flags.contains(.constant) && field.bitSize <= HIDLimits.elementBits {
      for element in 0..<field.count where field.usage(ofElement: element) == usage {
        target = (field, element)
        break search
      }
    }
    var outcome: HIDReportError?
    do { try builder.set(usage, to: value, descriptor: d) } catch { outcome = error }
    guard let target else {
      result.require(outcome == .noSuchControl, "builder-set-outcome-differs")
      result.require(builder.bytes == prefix + body, "builder-changed-on-refusal")
      result.edge("set:no-control")
      return
    }
    guard value >= target.field.logicalMinimum, value <= target.field.logicalMaximum else {
      result.require(outcome == .valueOutOfRange, "builder-set-outcome-differs")
      result.require(builder.bytes == prefix + body, "builder-changed-on-refusal")
      result.edge("set:out-of-range")
      return
    }
    result.require(outcome == nil, "builder-set-outcome-differs")
    var wanted = body
    let start = target.field.bitOffset + target.element * target.field.bitSize
    for bit in 0..<target.field.bitSize {
      let mask = UInt8(1) << UInt8((start + bit) % 8)
      if UInt64(bitPattern: value) >> UInt64(bit) & 1 != 0 {
        wanted[(start + bit) / 8] |= mask
      } else {
        wanted[(start + bit) / 8] &= ~mask
      }
    }
    result.require(builder.bytes == prefix + wanted, "builder-wrote-other-bits")
    result.edge("set:stored")
  }
}

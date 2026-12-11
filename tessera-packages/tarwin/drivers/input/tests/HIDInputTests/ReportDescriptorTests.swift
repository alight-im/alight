import HIDInput
import XCTest

final class ReportDescriptorTests: XCTestCase {
  private func controls(_ bytes: [UInt8], _ descriptor: HIDReportDescriptor) throws
    -> [UInt32: Int64]
  {
    var found: [UInt32: Int64] = [:]
    try HIDReport(bytes, kind: .input, descriptor: descriptor).forEachControl(in: descriptor) {
      usage, value, _ in found[usage.rawValue] = value
    }
    return found
  }

  /// HID 1.11 Appendix B.1: byte 0 modifiers, byte 1 reserved, bytes 2-7 keys.
  func testBootKeyboardReportsReadAsTheClassDefinitionLaysThemOut() throws {
    let descriptor = try HIDReportDescriptor(bytes: Fixtures.keyboard)
    XCTAssertEqual(descriptor.applications, [HIDUsage(page: 0x01, id: 0x06)])
    XCTAssertFalse(descriptor.usesReportIDs)
    XCTAssertEqual(descriptor.shape(.input, reportID: 0)?.byteLength, 8)
    XCTAssertEqual(descriptor.shape(.output, reportID: 0)?.byteLength, 1)

    // Left shift and right alt held, keys A and Enter down.
    let down = try controls([0x42, 0, 0x04, 0x28, 0, 0, 0, 0], descriptor)
    XCTAssertEqual(down[HIDUsage(page: 0x07, id: 0xe1).rawValue], 1)
    XCTAssertEqual(down[HIDUsage(page: 0x07, id: 0xe6).rawValue], 1)
    XCTAssertEqual(down[HIDUsage(page: 0x07, id: 0xe0).rawValue], 0)
    XCTAssertEqual(down[HIDUsage(page: 0x07, id: 0x04).rawValue], 1)
    XCTAssertEqual(down[HIDUsage(page: 0x07, id: 0x28).rawValue], 1)
    XCTAssertNil(down[HIDUsage(page: 0x07, id: 0x05).rawValue])

    // Nothing down: only the eight modifier bits carry a value, all zero.
    let idle = try controls([UInt8](repeating: 0, count: 8), descriptor)
    XCTAssertEqual(idle.count, 8)
    XCTAssertTrue(idle.values.allSatisfy { $0 == 0 })
  }

  /// HID 1.11 Appendix B.2: buttons in byte 0, signed X and Y after it.
  func testBootMouseReportsCarrySignedRelativeMotion() throws {
    let descriptor = try HIDReportDescriptor(bytes: Fixtures.mouse)
    let moved = try controls([0b101, 0xfb, 0x7f], descriptor)
    XCTAssertEqual(moved[HIDUsage(page: 0x09, id: 1).rawValue], 1)
    XCTAssertEqual(moved[HIDUsage(page: 0x09, id: 2).rawValue], 0)
    XCTAssertEqual(moved[HIDUsage(page: 0x09, id: 3).rawValue], 1)
    XCTAssertEqual(moved[HIDUsage(page: 0x01, id: 0x30).rawValue], -5)
    XCTAssertEqual(moved[HIDUsage(page: 0x01, id: 0x31).rawValue], 127)
    let motion = try XCTUnwrap(descriptor.fields.first { $0.usages[0]?.id == 0x30 })
    XCTAssertTrue(motion.flags.contains(.relative))
    XCTAssertEqual(descriptor.application(of: motion), HIDUsage(page: 0x01, id: 0x02))
    // -128 is outside the declared -127...127: the device reports no value.
    XCTAssertNil(try controls([0, 0x80, 0], descriptor)[HIDUsage(page: 0x01, id: 0x30).rawValue])
  }

  func testReportIDsSeparateReportsAndGlobalsSurvivePushAndPop() throws {
    let descriptor = try HIDReportDescriptor(bytes: Fixtures.pen)
    XCTAssertTrue(descriptor.usesReportIDs)
    XCTAssertEqual(
      descriptor.applications, [HIDUsage(page: 0x0d, id: 0x02), HIDUsage(page: 0x0c, id: 0x01)])
    XCTAssertEqual(descriptor.shape(.input, reportID: 1)?.byteLength, 7)
    XCTAssertEqual(descriptor.shape(.input, reportID: 2)?.byteLength, 2)
    XCTAssertEqual(descriptor.shape(.feature, reportID: 3)?.byteLength, 4)

    // Tip down, in range, X = 0xfffe, Y = 0x8001, pressure 0xabc.
    let pen = try controls([1, 0b11, 0xfe, 0xff, 0x01, 0x80, 0xbc, 0x0a], descriptor)
    XCTAssertEqual(pen[HIDUsage(page: 0x0d, id: 0x42).rawValue], 1)
    XCTAssertEqual(pen[HIDUsage(page: 0x0d, id: 0x32).rawValue], 1)
    XCTAssertEqual(pen[HIDUsage(page: 0x01, id: 0x30).rawValue], 0xfffe)
    XCTAssertEqual(pen[HIDUsage(page: 0x01, id: 0x31).rawValue], 0x8001)
    // After Pop the usage page is Digitizers again: 0x30 there is pressure.
    XCTAssertEqual(pen[HIDUsage(page: 0x0d, id: 0x30).rawValue], 0xabc)
    let x = try XCTUnwrap(descriptor.fields.first { $0.usages[0] == HIDUsage(page: 1, id: 0x30) })
    XCTAssertEqual(x.unitExponent, -3)
    let pressure = try XCTUnwrap(
      descriptor.fields.first { $0.usages[0] == HIDUsage(page: 0x0d, id: 0x30) })
    XCTAssertEqual(pressure.unitExponent, 0)

    // A consumer selector names its usage by index into the range.
    let volumeUp = try controls([2, 0xe9, 0x00], descriptor)
    XCTAssertEqual(volumeUp, [HIDUsage(page: 0x0c, id: 0xe9).rawValue: 1])
    XCTAssertEqual(try controls([2, 0, 0], descriptor), [:])
  }

  func testReportsTheDescriptorDoesNotDeclareAreRefused() throws {
    let pen = try HIDReportDescriptor(bytes: Fixtures.pen)
    let keyboard = try HIDReportDescriptor(bytes: Fixtures.keyboard)
    func refusal(_ bytes: [UInt8], _ kind: HIDReportKind, _ descriptor: HIDReportDescriptor)
      -> HIDReportError?
    {
      do {
        _ = try HIDReport(bytes, kind: kind, descriptor: descriptor)
        return nil
      } catch { return error }
    }
    XCTAssertEqual(refusal([], .input, pen), .empty)
    XCTAssertEqual(refusal([9, 0, 0], .input, pen), .unknownReport)
    XCTAssertEqual(refusal([3, 0, 0, 0, 0], .input, pen), .unknownReport)
    XCTAssertEqual(refusal([1, 0, 0, 0, 0, 0, 0], .input, pen), .truncated)
    XCTAssertEqual(refusal([0, 0, 0, 0, 0, 0, 0], .input, keyboard), .truncated)
    // Padding to the endpoint's packet size is tolerated and ignored.
    XCTAssertNil(refusal([UInt8](repeating: 0, count: 16), .input, keyboard))
    XCTAssertEqual(
      try HIDReport([UInt8](repeating: 0, count: 16), kind: .input, descriptor: keyboard).body
        .count, 8)
  }

  func testBuiltOutputReportsReadBackThroughTheSameDescriptor() throws {
    let descriptor = try HIDReportDescriptor(bytes: Fixtures.keyboard)
    var builder = try XCTUnwrap(HIDReportBuilder(.output, reportID: 0, descriptor: descriptor))
    try builder.set(HIDUsage(page: 0x08, id: 2), to: 1, descriptor: descriptor)  // Caps Lock
    try builder.set(HIDUsage(page: 0x08, id: 5), to: 1, descriptor: descriptor)  // Kana
    var lit: [UInt16] = []
    try HIDReport(builder.bytes, kind: .output, descriptor: descriptor).forEachControl(
      in: descriptor
    ) { usage, value, _ in if value != 0 { lit.append(usage.id) } }
    XCTAssertEqual(lit, [2, 5])
    try builder.set(HIDUsage(page: 0x08, id: 2), to: 0, descriptor: descriptor)
    XCTAssertEqual(builder.bytes, [0b1_0000])

    XCTAssertThrowsError(try builder.set(HIDUsage(page: 0x08, id: 9), to: 1, descriptor: descriptor))
    XCTAssertThrowsError(try builder.set(HIDUsage(page: 0x08, id: 1), to: 2, descriptor: descriptor))
    XCTAssertNil(HIDReportBuilder(.feature, reportID: 0, descriptor: descriptor))

    // With report IDs the prefix is part of what travels.
    let pen = try HIDReportDescriptor(bytes: Fixtures.pen)
    var feature = try XCTUnwrap(HIDReportBuilder(.feature, reportID: 3, descriptor: pen))
    try feature.set(HIDUsage(page: 0x0c, id: 0xff00), to: 0x7f, descriptor: pen)
    XCTAssertEqual(feature.bytes, [3, 0x7f, 0, 0, 0])
  }

  func testMalformedDescriptorsAreRefusedWhole() {
    func refusal(_ bytes: [UInt8]) -> HIDDescriptorError? {
      do {
        _ = try HIDReportDescriptor(bytes: bytes)
        return nil
      } catch { return error }
    }
    let open: [UInt8] = [0x05, 0x01, 0x09, 0x02, 0xa1, 0x01]
    let field: [UInt8] = [0x09, 0x30, 0x15, 0x00, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x01, 0x81, 0x02]
    XCTAssertNil(refusal(open + field + [0xc0]))
    XCTAssertEqual(refusal(open + field), .unbalancedCollection)
    XCTAssertEqual(refusal(open + field + [0xc0, 0xc0]), .unbalancedCollection)
    XCTAssertEqual(refusal(open + field.dropLast(1)), .truncatedItem)
    XCTAssertEqual(refusal(field), .mainItemOutsideApplication)
    XCTAssertEqual(refusal(open + [0x09, 0x30, 0x81, 0x02, 0xc0]), .missingReportGeometry)
    XCTAssertEqual(refusal(open + [0xc0]), .noReports)
    XCTAssertEqual(refusal(open + [0xb4] + field + [0xc0]), .globalStackUnderflow)
    XCTAssertEqual(refusal(open + [0x85, 0x00] + field + [0xc0]), .invalidReportID)
    // Some reports with an ID and some without cannot be told apart on the bus.
    XCTAssertEqual(refusal(open + field + [0x85, 0x01] + field + [0xc0]), .mixedReportIDs)
    // Minimum above maximum, both negative, has no unsigned reading.
    XCTAssertEqual(
      refusal(open + [0x09, 0x30, 0x15, 0xff, 0x25, 0xfe, 0x75, 0x08, 0x95, 0x01, 0x81, 0x02, 0xc0]),
      .invalidLogicalRange)
    // A usage range that runs backwards.
    XCTAssertEqual(
      refusal(open + [0x19, 0x05, 0x29, 0x01, 0x75, 0x01, 0x95, 0x05, 0x81, 0x02, 0xc0]),
      .invalidUsageRange)
    // A report larger than any real device sends.
    XCTAssertEqual(
      refusal(open + [0x09, 0x30, 0x75, 0x20, 0x96, 0x00, 0x10, 0x81, 0x02, 0xc0]), .reportTooLarge)
    // Collections nested without end.
    XCTAssertEqual(
      refusal(open + [UInt8](repeating: 0, count: 0) + Array(repeating: [0xa1, 0x00], count: 64).flatMap { $0 }),
      .collectionTooDeep)
    // Delimiters alias one variable control; they are not usages of an
    // application collection or independent array elements.
    XCTAssertEqual(
      refusal([0x05, 0x01, 0xa9, 0x01, 0x09, 0x02, 0xa9, 0x00, 0xa1, 0x01] + field + [0xc0]),
      .invalidDelimiter)
    XCTAssertEqual(
      refusal(
        open + [0xa9, 0x01, 0x19, 0x01, 0x29, 0x03, 0xa9, 0x00]
          + [0x15, 0x01, 0x25, 0x03, 0x75, 0x08, 0x95, 0x01, 0x81, 0x00, 0xc0]),
      .invalidDelimiter)
    // A set opened after the last main item still has to close.
    XCTAssertEqual(refusal(open + field + [0xc0, 0xa9, 0x01]), .unbalancedDelimiter)
    XCTAssertEqual(refusal([UInt8](repeating: 0x05, count: 1 << 16)), .tooLarge)
  }

  func testLongItemsAndAlternateUsagesAreSkippedWithoutLosingPlace() throws {
    let descriptor = try HIDReportDescriptor(
      bytes: [0x05, 0x01, 0x09, 0x02, 0xa1, 0x01]
        + [0xfe, 0x03, 0xf0, 0xaa, 0xbb, 0xcc]  // long item, three data bytes
        + [0xa9, 0x01, 0x09, 0x30, 0x09, 0x33, 0xa9, 0x00]  // delimited alternatives
        + [0x15, 0x00, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x01, 0x81, 0x02, 0xc0])
    XCTAssertEqual(descriptor.fields.count, 1)
    XCTAssertEqual(descriptor.fields[0].usages, .list([HIDUsage(page: 1, id: 0x30)]))
  }

  /// HID 1.11 section 6.2.2.8: usages are assigned to controls in
  /// declaration order, whether a Usage Minimum/Maximum pair precedes the
  /// single usages, follows them or is declared between two of them.
  func testUsageRangesKeepTheirDeclarationOrderAmongSingleUsages() throws {
    func field(_ bytes: [UInt8], _ reportCount: UInt8) throws -> HIDField {
      let descriptor = try HIDReportDescriptor(
        bytes: [0x05, 0x09, 0x09, 0x05, 0xa1, 0x01]  // button-page application
          + bytes
          + [0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, reportCount, 0x81, 0x02, 0xc0])
      return try XCTUnwrap(descriptor.fields.first)
    }
    // Range first, then a single: buttons 1 to 3 then button 9.
    XCTAssertEqual(
      try field([0x19, 0x01, 0x29, 0x03, 0x09, 0x09], 4).usages,
      .list([1, 2, 3, 9].map { HIDUsage(page: 0x09, id: UInt16($0)) }))
    // A single first, then the range.
    XCTAssertEqual(
      try field([0x09, 0x0c, 0x19, 0x04, 0x29, 0x06], 4).usages,
      .list([12, 4, 5, 6].map { HIDUsage(page: 0x09, id: UInt16($0)) }))
    // The range between two singles.
    XCTAssertEqual(
      try field([0x09, 0x0c, 0x19, 0x04, 0x29, 0x05, 0x09, 0x09], 4).usages,
      .list([12, 4, 5, 9].map { HIDUsage(page: 0x09, id: UInt16($0)) }))
    // A lone range still keeps its unexpanded form.
    XCTAssertEqual(
      try field([0x19, 0x01, 0x29, 0x04], 4).usages,
      .range(first: HIDUsage(page: 0x09, id: 1), last: HIDUsage(page: 0x09, id: 4)))
  }

  /// A collection is named by the first usage declared for it, whichever
  /// kind of usage item that was.
  func testCollectionUsageFollowsDeclarationOrder() throws {
    let rangeFirst = try HIDReportDescriptor(
      bytes: [0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x09, 0x09, 0xa1, 0x01]
        + [0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x01, 0x81, 0x02, 0xc0])
    XCTAssertEqual(rangeFirst.collections[0].usage, HIDUsage(page: 0x09, id: 1))
    let singleFirst = try HIDReportDescriptor(
      bytes: [0x05, 0x09, 0x09, 0x09, 0x19, 0x01, 0x29, 0x03, 0xa1, 0x01]
        + [0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x01, 0x81, 0x02, 0xc0])
    XCTAssertEqual(singleFirst.collections[0].usage, HIDUsage(page: 0x09, id: 9))
  }

  /// Any byte string either parses or is refused; whatever parses reads any
  /// report of the right size without touching memory outside it.
  func testArbitraryDescriptorsNeverEscapeTheirBounds() throws {
    var random = Lehmer(state: 0x7a11_5eed)
    let seeds = [Fixtures.keyboard, Fixtures.mouse, Fixtures.pen]
    var parsed = 0
    for round in 0..<20_000 {
      var bytes = seeds[round % seeds.count]
      switch round % 4 {
      case 0:
        for _ in 0..<1 + Int(random.next() % 4) {
          bytes[Int(random.next() % UInt64(bytes.count))] = UInt8(truncatingIfNeeded: random.next())
        }
      case 1: bytes.removeLast(Int(random.next() % UInt64(bytes.count)))
      case 2:
        bytes.insert(
          UInt8(truncatingIfNeeded: random.next()), at: Int(random.next() % UInt64(bytes.count)))
      default:
        bytes = (0..<Int(random.next() % 96)).map { _ in UInt8(truncatingIfNeeded: random.next()) }
      }
      guard let descriptor = try? HIDReportDescriptor(bytes: bytes) else { continue }
      parsed += 1
      for shape in descriptor.reports {
        var report = (0..<shape.byteLength).map { _ in UInt8(truncatingIfNeeded: random.next()) }
        if descriptor.usesReportIDs { report.insert(shape.reportID, at: 0) }
        guard let view = try? HIDReport(report, kind: shape.kind, descriptor: descriptor) else {
          // A zero-length report with no ID prefix has no bytes to present.
          XCTAssertTrue(report.isEmpty)
          continue
        }
        view.forEachControl(in: descriptor) { usage, value, field in
          XCTAssertGreaterThanOrEqual(value, field.isArray ? 1 : field.logicalMinimum)
          XCTAssertLessThanOrEqual(value, field.isArray ? 1 : field.logicalMaximum)
        }
      }
    }
    XCTAssertGreaterThan(parsed, 0, "the mutations never produced a valid descriptor")
  }
}

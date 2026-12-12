import TarwinPowerACPI
import XCTest

private func feedbackCollaborativeEntries() -> [CpcFixtureEntry] {
  func register(
    _ address: UInt64, width: UInt8 = 32, offset: UInt8 = 0, access: UInt8 = 4
  ) -> CpcFixtureEntry {
    .register(
      space: 0x7f, bitWidth: width, bitOffset: offset, address: address,
      accessSize: access)
  }
  return [
    .integer(23), .integer(3),
    .integer(300), .integer(200), .integer(100), .integer(50),
    register(0x1000), register(0x1004), register(0x1008), register(0x100c),
    register(0x1010), register(0x1014), .integer(90),
    register(0x1020, width: 64, access: 4), register(0x1028, width: 64, access: 4),
    register(0x1030, width: 8, access: 1), register(0x1031, width: 1, access: 1),
    .integer(1), register(0x1032, width: 10, access: 2),
    register(0x1034, width: 8, access: 1),
    .integer(150), .integer(800), .integer(2_400),
  ]
}

private func feedbackControl(
  _ entries: [CpcFixtureEntry]
) throws -> AcpiCollaborativeControl {
  var acpi = loaded(collaborativeControlBlock(uid: 0, entries: entries))
  let decoded = try performance(&acpi, uids: [0]).get()
  return try XCTUnwrap(decoded.cpus[0].collaborative)
}

final class AcpiCollaborativeFeedbackTests: XCTestCase {
  /// Counter reads select exactly the descriptor bitfields, ignore unrelated
  /// bits in the enclosing machine word and use one fixed reference-then-
  /// delivered order.
  func testCounterReadsExtractExactBitfieldsInFixedOrder() throws {
    var entries = feedbackCollaborativeEntries()
    entries[13] = .register(
      space: 0x7f, bitWidth: 32, bitOffset: 4, address: 0x5000, accessSize: 4)
    entries[14] = .register(
      space: 0x7f, bitWidth: 32, bitOffset: 8, address: 0x5004, accessSize: 4)
    let control = try feedbackControl(entries)
    var order: [UInt64] = []
    let reading = try acpiReadCollaborativeFeedbackCounters(control) { register in
      order.append(register.address)
      switch register.address {
      case 0x5000:
        return (UInt64(1) << 63) | (UInt64(0x1234_5678) << 4) | 0xf
      case 0x5004:
        return (UInt64(0xabcd_ef01) << 8) | 0x7f
      default:
        return nil
      }
    }.get()
    XCTAssertEqual(order, [0x5000, 0x5004])
    XCTAssertEqual(reading.referenceCounter, 0x1234_5678)
    XCTAssertEqual(reading.deliveredCounter, 0xabcd_ef01)
    XCTAssertEqual(reading.referenceBitWidth, 32)
    XCTAssertEqual(reading.deliveredBitWidth, 32)

    let unavailable = acpiReadCollaborativeFeedbackCounters(control) { _ in nil }
    XCTAssertEqual(unavailable.failure, .registerUnavailable(.referenceCounter))

    let wideControl = try feedbackControl(feedbackCollaborativeEntries())
    let wide = try acpiReadCollaborativeFeedbackCounters(wideControl) { register in
      register.address == 0x1020 ? 0xffff_ffff_ffff_fffe : 0xffff_ffff_ffff_fffd
    }.get()
    XCTAssertEqual(wide.referenceCounter, 0xffff_ffff_ffff_fffe)
    XCTAssertEqual(wide.deliveredCounter, 0xffff_ffff_ffff_fffd)
    XCTAssertEqual(wide.referenceBitWidth, 64)
    XCTAssertEqual(wide.deliveredBitWidth, 64)
  }

  /// Feedback scale resolution implements ACPI's reference-performance
  /// fallback and preserves the rollover bound without reinterpreting the
  /// Time Window control as feedback arithmetic.
  func testFeedbackScaleResolvesRegistersAndNominalFallback() throws {
    var entries = feedbackCollaborativeEntries()
    entries[12] = .register(
      space: 0x7f, bitWidth: 32, bitOffset: 0, address: 0x5100, accessSize: 4)
    entries[20] = .register(
      space: 0x7f, bitWidth: 8, bitOffset: 4, address: 0x5104, accessSize: 4)
    let control = try feedbackControl(entries)
    let scale = try acpiResolveCollaborativeFeedbackScale(control) { register in
      switch register.address {
      case 0x5100: return 90
      case 0x5104: return UInt64(150) << 4
      default: return nil
      }
    }.get()
    XCTAssertEqual(scale.referencePerformance, 150)
    XCTAssertEqual(scale.counterWraparoundTime, 90)

    entries[20] = .integer(0)
    let fallbackControl = try feedbackControl(entries)
    let fallback = try acpiResolveCollaborativeFeedbackScale(fallbackControl) { register in
      register.address == 0x5100 ? 90 : nil
    }.get()
    XCTAssertEqual(fallback.referencePerformance, 200)

    let unavailable = acpiResolveCollaborativeFeedbackScale(control) { _ in nil }
    XCTAssertEqual(unavailable.failure, .registerUnavailable(.referencePerformance))
  }

  /// The sticky performance-limited field keeps ACPI's two excursion bits
  /// distinct, ignores unrelated bits of the enclosing machine word and
  /// refuses reserved input instead of masking it away.
  func testPerformanceLimitedReadDecodesExactStickyField() throws {
    var entries = feedbackCollaborativeEntries()
    entries[15] = .register(
      space: 0x7f, bitWidth: 4, bitOffset: 4, address: 0x5200, accessSize: 1)
    let control = try feedbackControl(entries)
    let limited = try acpiReadCollaborativePerformanceLimitation(control) { register in
      XCTAssertEqual(register.address, 0x5200)
      return (UInt64(1) << 63) | (UInt64(0x2) << 4) | 0xf
    }.get()
    XCTAssertEqual(limited?.desiredExcursion, false)
    XCTAssertEqual(limited?.minimumExcursion, true)

    let reserved = acpiReadCollaborativePerformanceLimitation(control) { _ in
      UInt64(0x4) << 4
    }
    XCTAssertEqual(reserved.failure, .malformedValue(.performanceLimited))
    let unavailable = acpiReadCollaborativePerformanceLimitation(control) { _ in nil }
    XCTAssertEqual(unavailable.failure, .registerUnavailable(.performanceLimited))

    entries[15] = .nullRegister
    let unsupportedControl = try feedbackControl(entries)
    let unsupported = try acpiReadCollaborativePerformanceLimitation(unsupportedControl) { _ in
      XCTFail("unsupported performance limitation was read")
      return nil
    }.get()
    XCTAssertNil(unsupported)
  }

  /// Modulo deltas are correct across one wrap even when the reference and
  /// delivered counters use different ACPI widths, and the exact ratio uses
  /// the resolved reference performance.
  func testFeedbackComputationUsesIndependentModuloWidths() throws {
    let previous = AcpiCollaborativeCounterReading(
      referenceCounter: UInt64.max - 9, deliveredCounter: UInt64(UInt32.max) - 15,
      referenceBitWidth: 64, deliveredBitWidth: 32)
    let current = AcpiCollaborativeCounterReading(
      referenceCounter: 9, deliveredCounter: 4,
      referenceBitWidth: 64, deliveredBitWidth: 32)
    let feedback = try acpiResolveCollaborativeFeedback(
      previous: previous, current: current, elapsedNanoseconds: 10_000_000,
      scale: AcpiCollaborativeFeedbackScale(
        referencePerformance: 190, counterWraparoundTime: 90))
    .get()
    XCTAssertEqual(feedback.referenceDelta, 19)
    XCTAssertEqual(feedback.deliveredDelta, 20)
    XCTAssertEqual(feedback.referencePerformance, 190)
    XCTAssertEqual(feedback.deliveredPerformance, 200)
    XCTAssertEqual(
      acpiCollaborativeDeliveredPerformance(
        referenceDelta: 3, deliveredDelta: 2, referencePerformance: 301), 200)
  }

  /// Firmware's rollover evidence is exact: equality to the stated bound is
  /// still a detectable single wrap, a longer interval is ambiguous, and zero
  /// is ACPI's never-wraps answer rather than a missing bound.
  func testFeedbackRejectsOnlyIntervalsLongerThanTheRolloverBound() throws {
    let previous = AcpiCollaborativeCounterReading(
      referenceCounter: 0, deliveredCounter: 0,
      referenceBitWidth: 32, deliveredBitWidth: 32)
    let current = AcpiCollaborativeCounterReading(
      referenceCounter: 10, deliveredCounter: 20,
      referenceBitWidth: 32, deliveredBitWidth: 32)
    let scale = AcpiCollaborativeFeedbackScale(
      referencePerformance: 100, counterWraparoundTime: 1)
    XCTAssertNoThrow(
      try acpiResolveCollaborativeFeedback(
        previous: previous, current: current, elapsedNanoseconds: 1_000_000_000,
        scale: scale).get())
    let ambiguous = acpiResolveCollaborativeFeedback(
      previous: previous, current: current, elapsedNanoseconds: 1_000_000_001,
      scale: scale)
    XCTAssertEqual(ambiguous.failure, .counterWraparoundAmbiguous)

    XCTAssertFalse(
      acpiPerformanceCounterIntervalMayHaveWrapped(
        elapsedNanoseconds: UInt64.max, counterWraparoundTime: UInt64.max))

    let neverWraps = AcpiCollaborativeFeedbackScale(
      referencePerformance: 100, counterWraparoundTime: 0)
    XCTAssertNoThrow(
      try acpiResolveCollaborativeFeedback(
        previous: previous, current: current, elapsedNanoseconds: UInt64.max,
        scale: neverWraps).get())
  }

  /// Manually supplied readings cannot be widened, mixed or divided at a
  /// zero reference delta into feedback the machine never measured.
  func testFeedbackRejectsInvalidSamplesAndImpossibleQuotients() throws {
    let beginning = AcpiCollaborativeCounterReading(
      referenceCounter: 0, deliveredCounter: 0,
      referenceBitWidth: 32, deliveredBitWidth: 32)
    let end = AcpiCollaborativeCounterReading(
      referenceCounter: 10, deliveredCounter: 20,
      referenceBitWidth: 32, deliveredBitWidth: 32)
    let scale = AcpiCollaborativeFeedbackScale(
      referencePerformance: 100, counterWraparoundTime: 0)
    XCTAssertEqual(
      acpiResolveCollaborativeFeedback(
        previous: beginning, current: end, elapsedNanoseconds: 0, scale: scale).failure,
      .invalidInterval)

    let wide = AcpiCollaborativeCounterReading(
      referenceCounter: UInt64(UInt32.max) + 1, deliveredCounter: 20,
      referenceBitWidth: 32, deliveredBitWidth: 32)
    XCTAssertEqual(
      acpiResolveCollaborativeFeedback(
        previous: beginning, current: wide, elapsedNanoseconds: 1, scale: scale).failure,
      .invalidCounterReading(.referenceCounter))

    let mixed = AcpiCollaborativeCounterReading(
      referenceCounter: 10, deliveredCounter: 20,
      referenceBitWidth: 64, deliveredBitWidth: 32)
    XCTAssertEqual(
      acpiResolveCollaborativeFeedback(
        previous: beginning, current: mixed, elapsedNanoseconds: 1, scale: scale).failure,
      .inconsistentCounterWidths)

    XCTAssertEqual(
      acpiResolveCollaborativeFeedback(
        previous: beginning, current: beginning, elapsedNanoseconds: 1, scale: scale).failure,
      .referenceCounterDidNotAdvance)

    let narrowEnd = AcpiCollaborativeCounterReading(
      referenceCounter: 1, deliveredCounter: UInt64(UInt32.max),
      referenceBitWidth: 32, deliveredBitWidth: 32)
    let hugeScale = AcpiCollaborativeFeedbackScale(
      referencePerformance: UInt32.max, counterWraparoundTime: 0)
    XCTAssertEqual(
      acpiResolveCollaborativeFeedback(
        previous: beginning, current: narrowEnd, elapsedNanoseconds: 1,
        scale: hugeScale).failure,
      .deliveredPerformanceUnavailable)

    let invalidWidthEnd = AcpiCollaborativeCounterReading(
      referenceCounter: 1, deliveredCounter: 20,
      referenceBitWidth: 16, deliveredBitWidth: 32)
    XCTAssertEqual(
      acpiResolveCollaborativeFeedback(
        previous: beginning, current: invalidWidthEnd, elapsedNanoseconds: 1,
        scale: scale).failure,
      .invalidCounterReading(.referenceCounter))
  }
}

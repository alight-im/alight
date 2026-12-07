import Testing

@testable import TarwinTrace

private struct CrashFixture: CrashSnapshot {
  var process: UInt64 = 77
  var thread: UInt64 = 88
  var runtimeCode: UInt32 = 12
  var crashCause: CrashReportCause = .exception
  var faultAddress: UInt64 = 0x1122_3344_5566_7788
  var retiredMemoryPage: UInt64 = 0
  var signingSource: UInt8 = 2
  var developerMode: UInt8 = 0
  var applicationIdentifierBytes: UInt16 = 4
  var developerTeamBytes: UInt16 = 3
  func applicationIdentifierByte(_ offset: UInt16) -> UInt8 { UInt8(97 + Int(offset)) }
  func developerTeamByte(_ offset: UInt16) -> UInt8 { UInt8(120 + Int(offset)) }
  var registerBytes: UInt32 = 2
  func registerByte(_ offset: UInt32) -> UInt8 { UInt8(40 + Int(offset)) }
  var frameCount: UInt16 = 2
  func frame(_ index: UInt16) -> UInt64 { UInt64(0x1000 + Int(index) * 0x20) }
}

@Test
func crashReportCommitsCompleteIdentityFaultRegistersAndBacktrace() {
  var bytes = [UInt8](repeating: 0, count: 106)
  var persists = 0
  let written = captureCrashReport(
    CrashFixture(), capacity: 106, put: { bytes[Int($0)] = $1 }, persist: { persists += 1 })
  #expect(written)
  #expect(crashReportSize(106, { bytes[Int($0)] }) == 106)
  #expect(bytes[0] == CrashReportLayout.committed && persists == 3)
  #expect(bytes[12] == 1 && bytes[13] == 40)
  #expect(bytes[17] == 12 && bytes[21] == 2 && bytes[22] == 0 && bytes[23] == 0)
  #expect(bytes[25] == 77 && bytes[33] == 88)
  #expect(bytes[41] == 0x88 && bytes[42] == 0x77 && bytes[48] == 0x11)
  #expect(bytes[49] == 4 && bytes[51] == 3)
  #expect(bytes[57] == 2 && Array(bytes[62..<66]) == [97, 98, 99, 100])
  #expect(bytes[66] == 3 && Array(bytes[71..<74]) == [120, 121, 122])
  #expect(bytes[74] == 4 && Array(bytes[79..<81]) == [40, 41])
  #expect(bytes[81] == 5 && bytes[86] == 2 && bytes[88] == 2)
  #expect(bytes[90] == 0x00 && bytes[91] == 0x10 && bytes[98] == 0x20 && bytes[99] == 0x10)
  bytes[105] ^= 1
  #expect(crashReportSize(106, { bytes[Int($0)] }) == 0)
}

@Test
func crashReportPreservesTheWholeLibTesseraFaultReason() {
  var fixture = CrashFixture()
  fixture.runtimeCode = 0x8000_0012
  var bytes = [UInt8](repeating: 0, count: 106)
  #expect(captureCrashReport(
    fixture, capacity: 106, put: { bytes[Int($0)] = $1 }, persist: {}))
  #expect(crashReportSize(106, { bytes[Int($0)] }) == 106)
  // The LibTessera CrashReport reason is a UInt32. The train-private record
  // must carry its high bits rather than narrowing the exception identity to
  // the small numeric values currently listed for Swift runtime traps.
  #expect(Array(bytes[17..<21]) == [0x12, 0, 0, 0x80])
}

@Test
func memoryErrorCrashReportCarriesItsCauseAndRetiredPhysicalPage() {
  var fixture = CrashFixture()
  fixture.crashCause = .memoryError
  fixture.retiredMemoryPage = 0x0000_0004_2000_0000
  let ordinaryBytes = untruncatedCrashReportBytes(CrashFixture())
  let memoryErrorBytes = untruncatedCrashReportBytes(fixture)
  #expect(ordinaryBytes == 106 && memoryErrorBytes == 119)

  var bytes = [UInt8](repeating: 0, count: 119)
  #expect(captureCrashReport(
    fixture, capacity: 119, put: { bytes[Int($0)] = $1 }, persist: {}))
  let validation = validateCrashReport(119, { bytes[Int($0)] })
  #expect(
    validation?.length == 119 && validation?.cause == .memoryError
      && validation?.retiredMemoryPage == 0x0000_0004_2000_0000
      && validation?.process == 77 && validation?.storedFrameCount == 2)

  // The cause/page relation is input validity, not a rendering convention:
  // neither an ordinary exception claiming a retired page nor a memory error
  // without one can become transport evidence.
  fixture.crashCause = .exception
  #expect(!captureCrashReport(fixture, capacity: 119, put: { _, _ in }, persist: {}))
  #expect(untruncatedCrashReportBytes(fixture) == nil)
  fixture.crashCause = .memoryError
  fixture.retiredMemoryPage = 0
  #expect(!captureCrashReport(fixture, capacity: 119, put: { _, _ in }, persist: {}))
  #expect(untruncatedCrashReportBytes(fixture) == nil)
}

@Test
func crashReportTruncatesOnlyFramesAndMarksThatTruncation() {
  var bytes = [UInt8](repeating: 0, count: 98)
  #expect(captureCrashReport(
    CrashFixture(), capacity: 98, put: { bytes[Int($0)] = $1 }, persist: {}))
  #expect(crashReportSize(98, { bytes[Int($0)] }) == 98)
  #expect(bytes[23] == 1)
  #expect(bytes[86] == 2 && bytes[88] == 1)
  var fixture = CrashFixture()
  fixture.frameCount = 257
  #expect(!captureCrashReport(fixture, capacity: 4096, put: { _, _ in }, persist: {}))
  fixture = CrashFixture()
  fixture.applicationIdentifierBytes = 129
  #expect(!captureCrashReport(fixture, capacity: 4096, put: { _, _ in }, persist: {}))
  fixture = CrashFixture()
  fixture.developerMode = 2
  #expect(!captureCrashReport(fixture, capacity: 4096, put: { _, _ in }, persist: {}))
}

@Test
func crashReportValidationRejectsNoncanonicalOrderAndInconsistentFrameCounts() {
  var ordered = [UInt8](repeating: 0, count: 32)
  var writer = CrashReportWriter(capacity: 32)
  let orderedBegan = writer.begin({ ordered[Int($0)] = $1 }, {})
  #expect(orderedBegan)
  let empty: (UInt64) -> UInt8 = { _ in 0 }
  let sectionWritten = writer.section(2, 0, empty, { ordered[Int($0)] = $1 })
  #expect(sectionWritten)
  let committed = writer.commit({ ordered[Int($0)] = $1 }, {})
  #expect(committed)
  #expect(crashReportSize(32, { ordered[Int($0)] }) == 0)

  var canonical = [UInt8](repeating: 0, count: 106)
  let canonicalWritten = captureCrashReport(
    CrashFixture(), capacity: 106, put: { canonical[Int($0)] = $1 }, persist: {})
  #expect(canonicalWritten)
  var inconsistent = [UInt8](repeating: 0, count: 106)
  var rewrite = CrashReportWriter(capacity: 106)
  let rewriteBegan = rewrite.begin({ inconsistent[Int($0)] = $1 }, {})
  #expect(rewriteBegan)
  let fixed = rewrite.section(1, 40, { canonical[17 + Int($0)] }, { inconsistent[Int($0)] = $1 })
  let application = rewrite.section(2, 4, { canonical[62 + Int($0)] }, { inconsistent[Int($0)] = $1 })
  let team = rewrite.section(3, 3, { canonical[71 + Int($0)] }, { inconsistent[Int($0)] = $1 })
  let registers = rewrite.section(4, 2, { canonical[79 + Int($0)] }, { inconsistent[Int($0)] = $1 })
  let frames = rewrite.section(
    5, 20,
    { index in
      // Declared frame count two, stored count one, but space for two frames.
      if index == 2 { return 1 }
      return canonical[86 + Int(index)]
    }, { inconsistent[Int($0)] = $1 })
  #expect(fixed && application && team && registers && frames)
  let rewriteCommitted = rewrite.commit({ inconsistent[Int($0)] = $1 }, {})
  #expect(rewriteCommitted)
  #expect(crashReportSize(106, { inconsistent[Int($0)] }) == 0)
}

@Test
func crashReportValidationRejectsAnUnknownCauseEvenWithAValidContainerChecksum() {
  var canonical = [UInt8](repeating: 0, count: 106)
  #expect(captureCrashReport(
    CrashFixture(), capacity: 106, put: { canonical[Int($0)] = $1 }, persist: {}))

  var unknown = [UInt8](repeating: 0, count: 106)
  var rewrite = CrashReportWriter(capacity: 106)
  let rewriteBegan = rewrite.begin({ unknown[Int($0)] = $1 }, {})
  #expect(rewriteBegan)
  let fixed = rewrite.section(
    1, 40,
    { index in
      // Same report, same lengths and a valid fresh CRC; only the cause byte
      // is outside the version-3 enumeration.
      index == 7 ? 2 : canonical[17 + Int(index)]
    }, { unknown[Int($0)] = $1 })
  let application = rewrite.section(2, 4, { canonical[62 + Int($0)] }, { unknown[Int($0)] = $1 })
  let team = rewrite.section(3, 3, { canonical[71 + Int($0)] }, { unknown[Int($0)] = $1 })
  let registers = rewrite.section(4, 2, { canonical[79 + Int($0)] }, { unknown[Int($0)] = $1 })
  let frames = rewrite.section(5, 20, { canonical[86 + Int($0)] }, { unknown[Int($0)] = $1 })
  #expect(fixed && application && team && registers && frames)
  let rewriteCommitted = rewrite.commit({ unknown[Int($0)] = $1 }, {})
  #expect(rewriteCommitted)
  #expect(validateCrashReport(106, { unknown[Int($0)] }) == nil)
}

@Test
func crashReportValidationDecodesItsWholeCanonicalShapeAndPayloadAccessors() {
  var bytes = [UInt8](repeating: 0, count: 106)
  #expect(captureCrashReport(
    CrashFixture(), capacity: 106, put: { bytes[Int($0)] = $1 }, persist: {}))
  let validation = validateCrashReport(106, { bytes[Int($0)] })
  #expect(
    validation != nil && validation?.length == 106 && validation?.process == 77
      && validation?.thread == 88 && validation?.runtimeCode == 12
      && validation?.cause == .exception && validation?.retiredMemoryPage == 0
      && validation?.faultAddress == 0x1122_3344_5566_7788
      && validation?.signingSource == 2 && validation?.developerMode == false
      && validation?.truncated == false
      && validation?.applicationOffset == 62 && validation?.applicationBytes == 4
      && validation?.teamOffset == 71 && validation?.teamBytes == 3
      && validation?.registerOffset == 79 && validation?.registerBytes == 2
      && validation?.frameOffset == 90 && validation?.frameCount == 2
      && validation?.storedFrameCount == 2
      && validation.map { crashReportApplicationByte($0, 0, { bytes[Int($0)] }) } == 97
      && validation.map { crashReportApplicationByte($0, 3, { bytes[Int($0)] }) } == 100
      && validation.map { crashReportTeamByte($0, 0, { bytes[Int($0)] }) } == 120
      && validation.map { crashReportRegisterByte($0, 1, { bytes[Int($0)] }) } == 41
      && validation.flatMap { crashReportFrame($0, 0, { bytes[Int($0)] }) } == 0x1000
      && validation.flatMap { crashReportFrame($0, 1, { bytes[Int($0)] }) } == 0x1020)
}

@Test
func crashReportPayloadAccessorsDoNotReadOutsideTheirSections() {
  var bytes = [UInt8](repeating: 0, count: 106)
  #expect(captureCrashReport(
    CrashFixture(), capacity: 106, put: { bytes[Int($0)] = $1 }, persist: {}))
  guard let validation = validateCrashReport(106, { bytes[Int($0)] }) else {
    Issue.record("canonical report did not validate")
    return
  }
  #expect(
    crashReportApplicationByte(validation, 4, { bytes[Int($0)] }) == nil
      && crashReportTeamByte(validation, 3, { bytes[Int($0)] }) == nil
      && crashReportRegisterByte(validation, 2, { bytes[Int($0)] }) == nil
      && crashReportFrame(validation, 2, { bytes[Int($0)] }) == nil)
}

@Test
func crashReportValidationCarriesExplicitFrameTruncation() {
  var bytes = [UInt8](repeating: 0, count: 98)
  #expect(captureCrashReport(
    CrashFixture(), capacity: 98, put: { bytes[Int($0)] = $1 }, persist: {}))
  let validation = validateCrashReport(98, { bytes[Int($0)] })
  #expect(
    validation?.truncated == true && validation?.frameCount == 2
      && validation?.storedFrameCount == 1
      && validation.flatMap { crashReportFrame($0, 0, { bytes[Int($0)] }) } == 0x1000
      && validation.flatMap { crashReportFrame($0, 1, { bytes[Int($0)] }) } == nil)
}

@Test
func crashReportValidationNeverReadsBeyondTheCommittedLength() {
  var bytes = [UInt8](repeating: 0, count: 128)
  #expect(captureCrashReport(
    CrashFixture(), capacity: 106, put: { bytes[Int($0)] = $1 }, persist: {}))
  var highestRead: UInt64 = 0
  let validation = validateCrashReport(128, {
    highestRead = max(highestRead, $0)
    return bytes[Int($0)]
  })
  #expect(validation?.length == 106 && highestRead == 105)
}

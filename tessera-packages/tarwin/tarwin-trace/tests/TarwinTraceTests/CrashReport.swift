import Testing

@testable import TarwinTrace

private struct CrashFixture: CrashSnapshot {
  var process: UInt64 = 77
  var thread: UInt64 = 88
  var runtimeCode: UInt16 = 12
  var faultAddress: UInt64 = 0x1122_3344_5566_7788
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
  #expect(bytes[17] == 12 && bytes[19] == 2 && bytes[20] == 0 && bytes[21] == 0)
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
func crashReportTruncatesOnlyFramesAndMarksThatTruncation() {
  var bytes = [UInt8](repeating: 0, count: 98)
  #expect(captureCrashReport(
    CrashFixture(), capacity: 98, put: { bytes[Int($0)] = $1 }, persist: {}))
  #expect(crashReportSize(98, { bytes[Int($0)] }) == 98)
  #expect(bytes[21] == 1)
  #expect(bytes[86] == 2 && bytes[88] == 1)
  var fixture = CrashFixture()
  fixture.frameCount = 257
  #expect(!captureCrashReport(fixture, capacity: 4096, put: { _, _ in }, persist: {}))
  fixture = CrashFixture()
  fixture.applicationIdentifierBytes = 129
  #expect(!captureCrashReport(fixture, capacity: 4096, put: { _, _ in }, persist: {}))
}

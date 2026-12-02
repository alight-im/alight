import XCTest
@testable import TarwinLoader

private func syscallRangeFixture(twoExecutableSegments: Bool = false) -> [UInt8] {
  var file = [UInt8](repeating: 0, count: 512)
  func put(_ value: UInt64, at: Int, bytes: Int) {
    for index in 0..<bytes { file[at + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
  }
  put(UInt64(ElfMachine.x64), at: 18, bytes: 2)
  // Executable PT_LOAD: file and memory bytes 0x40 at image RVA 0x100.
  put(1, at: 64, bytes: 4)
  put(5, at: 68, bytes: 4)
  put(0x80, at: 72, bytes: 8)
  put(0x100, at: 80, bytes: 8)
  put(0x40, at: 96, bytes: 8)
  put(0x40, at: 104, bytes: 8)
  put(4096, at: 112, bytes: 8)
  // A data PT_LOAD, or a second executable one in the malformed variant.
  put(1, at: 120, bytes: 4)
  put(twoExecutableSegments ? 5 : 6, at: 124, bytes: 4)
  put(0x100, at: 128, bytes: 8)
  put(0x200, at: 136, bytes: 8)
  put(0x40, at: 152, bytes: 8)
  put(0x40, at: 160, bytes: 8)
  put(4096, at: 168, bytes: 8)
  // Note 7: system profile (1), framework kind (1).
  file[400] = 1
  file[401] = 1
  return file
}

private func syscallRangeImage() -> InspectedImage {
  InspectedImage(
    entry: 0,
    notes: ImageNotes(
      buildID: nil, signature: nil, buildIDRecord: nil, signatureRecord: nil,
      entitlements: nil, train: nil, target: nil, finalizer: nil, profile: 400..<402),
    programHeaders: 64..<176, loaderRecords: nil)
}

final class SystemCallRangeTests: XCTestCase {
  func testLibTesseraSystemCallRangeIsExactExecutableMemoryAtFinalBias() {
    let file = syscallRangeFixture()
    file.withUnsafeBytes { bytes in
      XCTAssertEqual(
        libTesseraSystemCallRange(
          syscallRangeImage(), file: bytes, machine: UInt16(ElfMachine.x64),
          imageBase: 0x20_0000, reservationBytes: 4096),
        0x20_0100..<0x20_0140)
    }
  }

  func testSystemCallRangeFailsClosedForWrongProfileNoCodeOrSplitCode() {
    var wrongProfile = syscallRangeFixture()
    wrongProfile[400] = 0
    var noCode = syscallRangeFixture()
    noCode[68] = 6
    let splitCode = syscallRangeFixture(twoExecutableSegments: true)
    for file in [wrongProfile, noCode, splitCode] {
      file.withUnsafeBytes { bytes in
        XCTAssertNil(
          libTesseraSystemCallRange(
            syscallRangeImage(), file: bytes, machine: UInt16(ElfMachine.x64),
            imageBase: 0x20_0000, reservationBytes: 4096))
      }
    }
  }

  func testSystemCallRangeCannotEscapeItsReservation() {
    let file = syscallRangeFixture()
    file.withUnsafeBytes { bytes in
      XCTAssertNil(
        libTesseraSystemCallRange(
          syscallRangeImage(), file: bytes, machine: UInt16(ElfMachine.x64),
          imageBase: 0x20_0000, reservationBytes: 0x100))
      XCTAssertNil(
        libTesseraSystemCallRange(
          syscallRangeImage(), file: bytes, machine: UInt16(ElfMachine.x64),
          imageBase: UInt64.max - 0x100, reservationBytes: 4096))
    }
  }
}

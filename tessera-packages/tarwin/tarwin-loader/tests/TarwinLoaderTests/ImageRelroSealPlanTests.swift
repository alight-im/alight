import XCTest
@testable import TarwinLoader

final class ImageRelroSealPlanTests: XCTestCase {
  private func fixture() -> [UInt8] {
    var file = [UInt8](repeating: 0, count: 0x5000)
    func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
      for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(UInt64(ElfMachine.x64), 18, 2)
    put(1, 64, 4)
    put(6, 68, 4)
    put(0x1000, 72, 8)
    put(0x1000, 80, 8)
    put(0x1000, 96, 8)
    put(0x1000, 104, 8)
    put(0x1000, 112, 8)
    for (index, start, length) in [(0, 0x1000, 0x1000), (1, 0x2000, 0)] {
      let at = 120 + index * 56
      put(0x6474_e552, at, 4)
      put(UInt64(start), at + 8, 8)
      put(UInt64(start), at + 16, 8)
      put(UInt64(length), at + 32, 8)
      put(UInt64(length), at + 40, 8)
    }
    return file
  }

  private func setRelro(_ file: inout [UInt8], _ index: Int, start: UInt64, length: UInt64) {
    let at = 120 + index * 56
    for i in 0..<8 {
      file[at + 8 + i] = UInt8(truncatingIfNeeded: start >> (8 * i))
      file[at + 16 + i] = UInt8(truncatingIfNeeded: start >> (8 * i))
      file[at + 32 + i] = UInt8(truncatingIfNeeded: length >> (8 * i))
      file[at + 40 + i] = UInt8(truncatingIfNeeded: length >> (8 * i))
    }
  }

  private func plan(_ file: [UInt8]) -> (ok: Bool, output: [UInt8]) {
    let image = InspectedImage(entry: 0, notes: ImageNotes(), programHeaders: 64..<232,
      loaderRecords: nil)
    var sharing = [UInt8](repeating: 0, count: 3)
    var output = [UInt8](repeating: 0xaa, count: 3)
    var coverage = [UInt16](repeating: 0, count: 3)
    return file.withUnsafeBytes { fileBytes in
      let classified = sharing.withUnsafeMutableBufferPointer { sharingOut in
        classifyImageSharing(
          image, file: fileBytes, machine: ElfMachine.x64, reservationBytes: 0x3000,
          output: sharingOut)
      }
      guard classified else { return (false, output) }
      return sharing.withUnsafeBufferPointer { sharingIn in
        var ok = false
        output.withUnsafeMutableBufferPointer { outputOut in
          coverage.withUnsafeMutableBufferPointer { coverageOut in
            ok = planImageRelroSealing(
              image, file: fileBytes, machine: ElfMachine.x64, reservationBytes: 0x3000,
              sharing: sharingIn, output: outputOut, coverage: coverageOut)
          }
        }
        return (ok, output)
      }
    }
  }

  func testFullWritableRelroPageSeals() {
    let result = plan(fixture())
    XCTAssertTrue(result.ok)
    XCTAssertEqual(result.output, [
      ImageRelroPagePlan.unchanged.rawValue,
      ImageRelroPagePlan.sealReadOnly.rawValue,
      ImageRelroPagePlan.unchanged.rawValue,
    ])
  }

  func testAdjacentRangesCanExactlyCoverPage() {
    var file = fixture()
    setRelro(&file, 0, start: 0x1000, length: 0x800)
    setRelro(&file, 1, start: 0x1800, length: 0x800)
    let result = plan(file)
    XCTAssertTrue(result.ok)
    XCTAssertEqual(result.output[1], ImageRelroPagePlan.sealReadOnly.rawValue)
  }

  func testPartialCoverageFailsWithoutWritingOutput() {
    var file = fixture()
    setRelro(&file, 0, start: 0x1000, length: 0x800)
    let result = plan(file)
    XCTAssertFalse(result.ok)
    XCTAssertEqual(result.output, [UInt8](repeating: 0xaa, count: 3))
  }

  func testOverlappingRangesFail() {
    var file = fixture()
    setRelro(&file, 0, start: 0x1000, length: 0x900)
    setRelro(&file, 1, start: 0x1800, length: 0x800)
    XCTAssertFalse(plan(file).ok)
  }

  func testRelroInReadOnlyLoadFails() {
    var file = fixture()
    for i in 0..<4 { file[68 + i] = UInt8(truncatingIfNeeded: UInt64(4) >> (8 * i)) }
    XCTAssertFalse(plan(file).ok)
  }
}

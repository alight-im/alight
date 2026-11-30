import XCTest
@testable import TarwinLoader

final class ImageFinalProtectionTests: XCTestCase {
  private func fixture() -> [UInt8] {
    var file = [UInt8](repeating: 0, count: 0x5000)
    func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
      for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(UInt64(ElfMachine.x64), 18, 2)
    func segment(_ index: Int, _ flags: UInt64, _ offset: UInt64, _ address: UInt64, _ bytes: UInt64) {
      let at = 64 + index * 56
      put(1, at, 4)
      put(flags, at + 4, 4)
      put(offset, at + 8, 8)
      put(address, at + 16, 8)
      put(bytes, at + 32, 8)
      put(bytes, at + 40, 8)
      put(0x1000, at + 48, 8)
    }
    segment(0, 5, 0x1000, 0, 0x1000)
    segment(1, 4, 0x2000, 0x1000, 0x800)
    segment(2, 6, 0x3000, 0x2000, 0x1000)
    return file
  }

  private func plan(_ file: [UInt8], relro: [UInt8]) -> (ok: Bool, output: [UInt8]) {
    let image = InspectedImage(entry: 0, notes: ImageNotes(), programHeaders: 64..<232,
      loaderRecords: nil)
    var output = [UInt8](repeating: 0xaa, count: 4)
    return file.withUnsafeBytes { fileBytes in
      relro.withUnsafeBufferPointer { relroPlan in
        var ok = false
        output.withUnsafeMutableBufferPointer { out in
          ok = planImageFinalProtections(
            image, file: fileBytes, machine: ElfMachine.x64, reservationBytes: 0x4000,
            relroPlan: relroPlan, output: out)
        }
        return (ok, output)
      }
    }
  }

  func testFinalProtectionsCombineSegmentFlagsAndRelroSeal() {
    let result = plan(fixture(), relro: [
      ImageRelroPagePlan.unchanged.rawValue,
      ImageRelroPagePlan.unchanged.rawValue,
      ImageRelroPagePlan.sealReadOnly.rawValue,
      ImageRelroPagePlan.unchanged.rawValue,
    ])
    XCTAssertTrue(result.ok)
    XCTAssertEqual(result.output, [
      ImagePageProtection.present.union([.read, .execute]).rawValue,
      ImagePageProtection.present.union(.read).rawValue,
      ImagePageProtection.present.union(.read).rawValue,
      0,
    ])
  }

  func testInvalidOrInconsistentRelroPlanLeavesOutputUnchanged() {
    var result = plan(fixture(), relro: [
      ImageRelroPagePlan.unchanged.rawValue,
      ImageRelroPagePlan.sealReadOnly.rawValue,
      ImageRelroPagePlan.unchanged.rawValue,
      ImageRelroPagePlan.unchanged.rawValue,
    ])
    XCTAssertFalse(result.ok)
    XCTAssertEqual(result.output, [UInt8](repeating: 0xaa, count: 4))
    result = plan(fixture(), relro: [0, 0, 99, 0])
    XCTAssertFalse(result.ok)
    XCTAssertEqual(result.output, [UInt8](repeating: 0xaa, count: 4))
  }

  func testUnknownLoadFlagsAreRejected() {
    XCTAssertFalse(LoadSegment(
      fileOffset: 0, fileBytes: 0x1000, virtualAddress: 0, memoryBytes: 0x1000,
      alignment: 0x1000, flags: 8
    ).valid(ElfMachine.x64, 0x1000, 0x1000))
    XCTAssertTrue(LoadSegment(
      fileOffset: 0, fileBytes: 0x1000, virtualAddress: 0, memoryBytes: 0x1000,
      alignment: 0x1000, flags: 5
    ).valid(ElfMachine.x64, 0x1000, 0x1000))
  }
}

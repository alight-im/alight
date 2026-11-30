import XCTest
@testable import TarwinLoader

final class ImageLoadProtectionPlanTests: XCTestCase {
  private func fixture(relroBytes: UInt64 = 0x1000) -> [UInt8] {
    var file = [UInt8](repeating: 0, count: 0x5000)
    func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
      for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(UInt64(ElfMachine.x64), 18, 2)
    func segment(_ index: Int, _ type: UInt64, _ flags: UInt64, _ offset: UInt64,
      _ address: UInt64, _ bytes: UInt64)
    {
      let at = 64 + index * 56
      put(type, at, 4)
      put(flags, at + 4, 4)
      put(offset, at + 8, 8)
      put(address, at + 16, 8)
      put(bytes, at + 32, 8)
      put(bytes, at + 40, 8)
      put(0x1000, at + 48, 8)
    }
    segment(0, 1, 5, 0x1000, 0, 0x1000)
    segment(1, 1, 4, 0x2000, 0x1000, 0x800)
    segment(2, 1, 6, 0x3000, 0x2000, 0x1000)
    segment(3, 0x6474_e552, 0, 0x3000, 0x2000, relroBytes)
    return file
  }

  private func plan(_ file: [UInt8]) -> (ok: Bool, final: [UInt8], relro: [UInt8]) {
    let image = InspectedImage(entry: 0, notes: ImageNotes(), programHeaders: 64..<288,
      loaderRecords: nil)
    var sharing = [UInt8](repeating: 0, count: 4)
    var relro = [UInt8](repeating: 0, count: 4)
    var coverage = [UInt16](repeating: 0, count: 4)
    var output = [UInt8](repeating: 0xaa, count: 4)
    return file.withUnsafeBytes { fileBytes in
      var ok = false
      sharing.withUnsafeMutableBufferPointer { sharingOut in
        relro.withUnsafeMutableBufferPointer { relroOut in
          coverage.withUnsafeMutableBufferPointer { coverageOut in
            output.withUnsafeMutableBufferPointer { outputOut in
              ok = planImageLoadProtections(
                image, file: fileBytes, machine: ElfMachine.x64, reservationBytes: 0x4000,
                sharingPlan: sharingOut, relroPlan: relroOut, coverage: coverageOut,
                output: outputOut)
            }
          }
        }
      }
      return (ok, output, relro)
    }
  }

  func testComposedPlanProducesFinalProtections() {
    let result = plan(fixture())
    XCTAssertTrue(result.ok)
    XCTAssertEqual(result.relro, [
      ImageRelroPagePlan.unchanged.rawValue,
      ImageRelroPagePlan.unchanged.rawValue,
      ImageRelroPagePlan.sealReadOnly.rawValue,
      ImageRelroPagePlan.unchanged.rawValue,
    ])
    XCTAssertEqual(result.final, [
      ImagePageProtection.present.union([.read, .execute]).rawValue,
      ImagePageProtection.present.union(.read).rawValue,
      ImagePageProtection.present.union(.read).rawValue,
      0,
    ])
  }

  func testComposedFailureLeavesFinalOutputUnchanged() {
    let result = plan(fixture(relroBytes: 0x800))
    XCTAssertFalse(result.ok)
    XCTAssertEqual(result.final, [UInt8](repeating: 0xaa, count: 4))
  }
}

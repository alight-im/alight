import XCTest
@testable import TarwinLoader

final class SVecAdmissionTests: XCTestCase {
  private func admits(_ note: [UInt8], machine: UInt16, process scale: UInt8?) -> Bool {
    note.withUnsafeBytes { targetSVecIsAdmitted($0, machine: machine, processVScale: scale) }
  }

  func testFixedSVecRequiresExactlyTheProcessScale() {
    let note = targetNote("aarch64.v86", [], 1)
    XCTAssertTrue(admits(note, machine: ElfMachine.aarch64, process: 1))
    XCTAssertFalse(admits(note, machine: ElfMachine.aarch64, process: nil))
    XCTAssertFalse(admits(note, machine: ElfMachine.aarch64, process: 0))
    XCTAssertFalse(admits(note, machine: ElfMachine.aarch64, process: 2))

    let wide = targetNote("x64.v4", [], 4)
    XCTAssertTrue(admits(wide, machine: ElfMachine.x64, process: 4))
    XCTAssertFalse(admits(wide, machine: ElfMachine.x64, process: 2))
  }

  func testAgnosticSVecAdmitsEveryProcessScale() {
    let note = targetNote("rv64.zvk", [], 0)
    for scale in [nil, 0, 1, 4, 255] as [UInt8?] {
      XCTAssertTrue(admits(note, machine: ElfMachine.rv64, process: scale))
    }
  }

  func testMalformedOrWrongArchitectureIsNeverAdmitted() {
    let note = targetNote("aarch64.v86", [], 1)
    XCTAssertFalse(admits(note, machine: ElfMachine.x64, process: 1))
    XCTAssertFalse(admits(note + [0], machine: ElfMachine.aarch64, process: 1))
    for end in note.indices {
      XCTAssertFalse(admits(Array(note[..<end]), machine: ElfMachine.aarch64, process: 1))
    }
    var wrongMode = note
    wrongMode[wrongMode.count - 2] = 0
    XCTAssertFalse(admits(wrongMode, machine: ElfMachine.aarch64, process: 1))
  }
}

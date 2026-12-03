import XCTest
@testable import Tarboot

private let aarch64V86Features =
  "aes bf16 bti crc dotprod fcma fhm flagm flagm2 fp16 frintts i8mm jscvt lse lse2 pauth pmull rcpc rcpc2 rdm sb sha1 sha2 sha3 sha512 ssbs"
  .split(separator: " ").map(String.init)
private let x64V4Features =
  "aes avx avx2 avx512bw avx512cd avx512dq avx512f avx512vl bmi1 bmi2 cx16 erms f16c fma ibt lahf_sahf lzcnt movbe pclmul popcnt rdrand rdseed shstk sse3 sse4_1 sse4_2 ssse3 vaes vpclmulqdq xsave"
  .split(separator: " ").map(String.init)
private let rv64ZvkFeatures =
  "supm v zacas zawrs zba zbb zbc zbs zcb zcmop zfa zfh zfhmin zicbom zicbop zicboz zicfilp zicfiss zicond zihintntl zihintpause zimop zvbb zvbc zvfh zvfhmin zvkg zvkned zvknhb zvkt"
  .split(separator: " ").map(String.init)

final class SVecAdmissionTests: XCTestCase {
  private func admits(_ note: [UInt8], machine: UInt16, process scale: UInt8?) -> Bool {
    note.withUnsafeBytes { targetSVecIsAdmitted($0, machine: machine, processVScale: scale) }
  }

  private func admission(
    _ note: [UInt8], machine: UInt16, process scale: UInt8?
  ) -> LoaderSVecAdmissionResult {
    note.withUnsafeBytes { targetSVecAdmission($0, machine: machine, processVScale: scale) }
  }

  /// The scale tarboot admits boot-set images at accepts each architecture's
  /// baseline target, the target every W0 boot set is built for.
  func testBootVectorScaleAdmitsEachArchitectureBaseline() {
    for (machine, name) in [
      (ElfMachine.aarch64, "aarch64.base"), (ElfMachine.x64, "x64.v3"),
      (ElfMachine.rv64, "rv64.base"),
    ] {
      var features = [UInt8](repeating: 0, count: baselineCPUFeatureSetByteCount(machine))
      _ = features.withUnsafeMutableBytes { writeBaselineCPUFeatureSet(machine, into: $0) }
      let field = [UInt8(name.utf8.count), 0] + Array(name.utf8)
      let fixed = admits(
        field + features + [1, machine == ElfMachine.x64 ? 2 : 1], machine: machine,
        process: bootVectorScale(machine: machine))
      let agnostic = admits(
        field + features + [0, 0], machine: machine, process: bootVectorScale(machine: machine))
      XCTAssertTrue(fixed || agnostic, name)
    }
  }

  func testFixedSVecRequiresExactlyTheProcessScale() {
    let note = targetNote("aarch64.v86", aarch64V86Features, 1)
    XCTAssertTrue(admits(note, machine: ElfMachine.aarch64, process: 1))
    XCTAssertFalse(admits(note, machine: ElfMachine.aarch64, process: nil))
    XCTAssertFalse(admits(note, machine: ElfMachine.aarch64, process: 0))
    XCTAssertFalse(admits(note, machine: ElfMachine.aarch64, process: 2))

    let wide = targetNote("x64.v4", x64V4Features, 4)
    XCTAssertTrue(admits(wide, machine: ElfMachine.x64, process: 4))
    XCTAssertFalse(admits(wide, machine: ElfMachine.x64, process: 2))
  }

  func testSVecAdmissionCarriesExactProcessScaleCause() {
    let note = targetNote("aarch64.v86", aarch64V86Features, 1)
    XCTAssertEqual(admission(note, machine: ElfMachine.aarch64, process: 1), .admitted)
    XCTAssertEqual(admission(note, machine: ElfMachine.aarch64, process: nil), .incompatibleProcessVScale)
    XCTAssertEqual(admission(note, machine: ElfMachine.aarch64, process: 2), .incompatibleProcessVScale)
    XCTAssertEqual(admission(note, machine: ElfMachine.x64, process: 1), .invalid)
    XCTAssertEqual(
      admission(Array(note.dropLast()), machine: ElfMachine.aarch64, process: 1), .invalid)
  }

  func testAgnosticSVecAdmitsEveryProcessScale() {
    let note = targetNote("rv64.zvk", rv64ZvkFeatures, 0)
    for scale in [nil, 0, 1, 4, 255] as [UInt8?] {
      XCTAssertTrue(admits(note, machine: ElfMachine.rv64, process: scale))
    }
  }

  func testMalformedOrWrongArchitectureIsNeverAdmitted() {
    let note = targetNote("aarch64.v86", aarch64V86Features, 1)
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

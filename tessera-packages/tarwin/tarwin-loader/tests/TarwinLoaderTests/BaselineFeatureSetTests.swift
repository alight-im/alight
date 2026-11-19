import TarwinLoader
import XCTest

private func featureSetBytes(_ features: [String]) -> [UInt8] {
  var bytes = [UInt8(features.count), 0]
  for feature in features {
    bytes += [UInt8(feature.utf8.count), 0] + Array(feature.utf8)
  }
  return bytes
}

final class BaselineFeatureSetTests: XCTestCase {
  private func encoded(_ machine: UInt16) -> [UInt8]? {
    let count = baselineCPUFeatureSetByteCount(machine)
    guard count > 0 else { return nil }
    var bytes = [UInt8](repeating: 0xA5, count: count)
    let written = bytes.withUnsafeMutableBytes { writeBaselineCPUFeatureSet(machine, into: $0) }
    XCTAssertEqual(written, count)
    return written == count ? bytes : nil
  }

  func testCanonicalBaselineFeatureSetsMatchTheirTargetClosures() throws {
    let arm =
      "crc lse lse2 rdm rcpc rcpc2 jscvt fcma dotprod frintts flagm flagm2 sb ssbs bti pauth fp16"
      .split(separator: " ").map(String.init).sorted()
    let rv =
      "v zba zbb zbs zicond zfa zfhmin zvfhmin zvbb zvkt zawrs zicboz zicbom zicbop zihintntl zihintpause zimop zcmop zcb supm zicfiss zicfilp"
      .split(separator: " ").map(String.init).sorted()
    for (machine, target, features, scale): (UInt16, String, [String], UInt8) in [
      (ElfMachine.aarch64, "aarch64.base", arm, 1),
      (ElfMachine.x64, "x64.v3", x64Features, 2),
      (ElfMachine.rv64, "rv64.base", rv, 0),
    ] {
      let encoded = try XCTUnwrap(encoded(machine))
      XCTAssertEqual(encoded, featureSetBytes(features))
      targetNote(target, features, scale).withUnsafeBytes { note in
        encoded.withUnsafeBytes { trusted in
          XCTAssertTrue(targetFeatureSetIsSupported(note, machine: machine, trustedFeatures: trusted))
        }
      }
    }
  }

  func testWriterPreflightsOutputAndRejectsUnknownMachines() {
    XCTAssertEqual(baselineCPUFeatureSetByteCount(0), 0)
    var byte = [UInt8(0xA5)]
    XCTAssertNil(byte.withUnsafeMutableBytes { writeBaselineCPUFeatureSet(0, into: $0) })

    let needed = baselineCPUFeatureSetByteCount(ElfMachine.x64)
    XCTAssertGreaterThan(needed, 2)
    var short = [UInt8](repeating: 0xA5, count: needed - 1)
    XCTAssertNil(short.withUnsafeMutableBytes { writeBaselineCPUFeatureSet(ElfMachine.x64, into: $0) })
    XCTAssertEqual(short, [UInt8](repeating: 0xA5, count: needed - 1))

    var exact = [UInt8](repeating: 0, count: needed)
    var wider = exact + [0xA5]
    let written = wider.withUnsafeMutableBytes { writeBaselineCPUFeatureSet(ElfMachine.x64, into: $0) }
    XCTAssertEqual(written, needed)
    XCTAssertEqual(Array(wider[..<needed]), exact.withUnsafeMutableBytes { output in
      XCTAssertEqual(writeBaselineCPUFeatureSet(ElfMachine.x64, into: output), needed)
      return Array(output)
    })
    XCTAssertEqual(wider[needed], 0xA5)

    let wrapping = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(bitPattern: UInt.max - 1), count: needed)
    XCTAssertNil(writeBaselineCPUFeatureSet(ElfMachine.x64, into: wrapping))
  }
}

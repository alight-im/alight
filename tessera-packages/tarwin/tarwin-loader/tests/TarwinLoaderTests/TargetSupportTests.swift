import TarwinLoader
import XCTest

private func featureSet(_ features: [String]) -> [UInt8] {
  var bytes = [UInt8(features.count), 0]
  for feature in features {
    bytes += [UInt8(feature.utf8.count), 0] + Array(feature.utf8)
  }
  return bytes
}

private func supported(
  _ target: [UInt8], machine: UInt16, trustedFeatures: [UInt8]
) -> Bool {
  target.withUnsafeBytes { note in
    trustedFeatures.withUnsafeBytes { features in
      targetFeatureSetIsSupported(note, machine: machine, trustedFeatures: features)
    }
  }
}

final class TargetSupportTests: XCTestCase {
  func testTargetFeatureSetMustBeCoveredByIndependentTrustedFeatures() {
    let baseline = targetNote("x64.v3", x64Features, 2)
    XCTAssertTrue(supported(baseline, machine: ElfMachine.x64, trustedFeatures: featureSet(x64Features)))
    XCTAssertTrue(supported(
      baseline, machine: ElfMachine.x64,
      trustedFeatures: featureSet(["aaa"] + x64Features + ["zzz"])))
    var missing = x64Features
    missing.remove(at: 2)
    XCTAssertFalse(supported(baseline, machine: ElfMachine.x64, trustedFeatures: featureSet(missing)))
    XCTAssertFalse(supported(
      baseline, machine: ElfMachine.x64,
      trustedFeatures: featureSet(Array(x64Features.reversed()))))
    XCTAssertFalse(supported(
      baseline, machine: ElfMachine.x64,
      trustedFeatures: featureSet(x64Features) + [0]))
    XCTAssertFalse(supported(
      baseline, machine: ElfMachine.x64,
      trustedFeatures: Array(featureSet(x64Features).dropLast())))
    XCTAssertFalse(supported(baseline, machine: ElfMachine.rv64, trustedFeatures: featureSet(x64Features)))
    XCTAssertFalse(supported(
      targetNote("x64.v3", Array(x64Features.reversed()), 2), machine: ElfMachine.x64,
      trustedFeatures: featureSet(x64Features)))
  }

  func testNonbaselineTargetUsesItsExplicitFeatureClosure() {
    let required = ["avx512f", "vaes"]
    let target = targetNote("x64.v4", required, 4)
    XCTAssertTrue(supported(target, machine: ElfMachine.x64, trustedFeatures: featureSet(required)))
    XCTAssertTrue(supported(
      target, machine: ElfMachine.x64, trustedFeatures: featureSet(required + ["zzz"])))
    XCTAssertFalse(supported(target, machine: ElfMachine.x64, trustedFeatures: featureSet(["avx512f"])))
    XCTAssertFalse(supported(target, machine: ElfMachine.aarch64, trustedFeatures: featureSet(required)))
  }

  func testWrappingViewsAreRejectedBeforeInspection() {
    let target = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 32)
    let trusted = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 5), count: 32)
    XCTAssertFalse(targetFeatureSetIsSupported(target, machine: ElfMachine.x64, trustedFeatures: trusted))
  }
}

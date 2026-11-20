import Tarboot
import XCTest

private func featureSet(_ features: [String]) -> [UInt8] {
  var bytes = [UInt8(truncatingIfNeeded: features.count), UInt8(truncatingIfNeeded: features.count >> 8)]
  for feature in features {
    bytes += [UInt8(truncatingIfNeeded: feature.utf8.count), UInt8(truncatingIfNeeded: feature.utf8.count >> 8)] + Array(feature.utf8)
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

private func featureAdmission(
  _ target: [UInt8], machine: UInt16, trustedFeatures: [UInt8]
) -> LoaderTargetFeatureAdmissionResult {
  target.withUnsafeBytes { note in
    trustedFeatures.withUnsafeBytes { features in
      targetFeatureSetAdmission(note, machine: machine, trustedFeatures: features)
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

  func testFeatureAdmissionCarriesExactUnsupportedCPUCause() {
    let baseline = targetNote("x64.v3", x64Features, 2)
    XCTAssertEqual(
      featureAdmission(baseline, machine: ElfMachine.x64, trustedFeatures: featureSet(x64Features)),
      .admitted)
    var missing = x64Features
    missing.remove(at: 2)
    XCTAssertEqual(
      featureAdmission(baseline, machine: ElfMachine.x64, trustedFeatures: featureSet(missing)),
      .unsupportedCPUFeature)
    XCTAssertEqual(
      featureAdmission(
        baseline, machine: ElfMachine.x64,
        trustedFeatures: featureSet(Array(x64Features.reversed()))),
      .invalid)
    XCTAssertEqual(
      featureAdmission(baseline, machine: ElfMachine.rv64, trustedFeatures: featureSet(x64Features)),
      .invalid)
    XCTAssertEqual(
      featureAdmission(
        Array(baseline.dropLast()), machine: ElfMachine.x64,
        trustedFeatures: featureSet(x64Features)),
      .invalid)
  }

  func testNonbaselineTargetUsesItsExactFeatureClosure() {
    let required = (x64Features + ["avx512f", "avx512bw", "avx512cd", "avx512dq", "avx512vl"])
      .sorted()
    let target = targetNote("x64.v4", required, 4)
    XCTAssertTrue(supported(target, machine: ElfMachine.x64, trustedFeatures: featureSet(required)))
    XCTAssertTrue(supported(
      target, machine: ElfMachine.x64, trustedFeatures: featureSet(required + ["zzz"])))
    XCTAssertFalse(supported(target, machine: ElfMachine.x64, trustedFeatures: featureSet(["avx512f"])))
    XCTAssertFalse(supported(target, machine: ElfMachine.aarch64, trustedFeatures: featureSet(required)))
    var missingClosure = required
    missingClosure.removeAll { $0 == "avx512vl" }
    XCTAssertFalse(supported(
      targetNote("x64.v4", missingClosure, 4), machine: ElfMachine.x64,
      trustedFeatures: featureSet(required)))
    XCTAssertFalse(supported(
      targetNote("x64.v4", required + ["zzz"], 4), machine: ElfMachine.x64,
      trustedFeatures: featureSet(required + ["zzz"])))
  }

  func testTargetModifiersContributeExactlyTheirListedFeatures() {
    let armV9 =
      "aes bf16 bti crc dotprod fcma fhm flagm flagm2 fp16 frintts i8mm jscvt lse lse2 pauth pmull rcpc rcpc2 rdm sb sha1 sha2 sha3 sha512 ssbs sve2"
      .split(separator: " ").map(String.init)
    let armModified = (armV9 + ["fpac", "mte", "mte3"]).sorted()
    let armTarget = targetNote("aarch64.v9+mte+fpac:cortex-x4", armModified, 0)
    XCTAssertTrue(supported(
      armTarget, machine: ElfMachine.aarch64, trustedFeatures: featureSet(armModified)))
    var missingMte = armModified
    missingMte.removeAll { $0 == "mte3" }
    XCTAssertFalse(supported(
      targetNote("aarch64.v9+mte+fpac:cortex-x4", missingMte, 0), machine: ElfMachine.aarch64,
      trustedFeatures: featureSet(armModified)))
    XCTAssertFalse(supported(
      targetNote("aarch64.v9+mte+mte:cortex-x4", armModified, 0), machine: ElfMachine.aarch64,
      trustedFeatures: featureSet(armModified)))
    XCTAssertFalse(supported(
      targetNote("aarch64.v9+unknown:cortex-x4", armV9, 0), machine: ElfMachine.aarch64,
      trustedFeatures: featureSet(armV9)))
    XCTAssertFalse(supported(
      targetNote("rv64.base+mte", armModified, 0), machine: ElfMachine.rv64,
      trustedFeatures: featureSet(armModified)))

    let x64V4 = (x64Features + ["avx512f", "avx512bw", "avx512cd", "avx512dq", "avx512vl"])
      .sorted()
    let x64Modified = (x64V4 + ["amx_bf16", "amx_int8", "amx_tile"]).sorted()
    let x64Target = targetNote("x64.v4+amx:zen5", x64Modified, 4)
    XCTAssertTrue(supported(
      x64Target, machine: ElfMachine.x64, trustedFeatures: featureSet(x64Modified)))
    XCTAssertFalse(supported(
      targetNote("x64.v4+fpac:zen5", x64V4, 4), machine: ElfMachine.x64,
      trustedFeatures: featureSet(x64V4)))
    XCTAssertFalse(supported(
      targetNote("x64.v4+amx:", x64Modified, 4), machine: ElfMachine.x64,
      trustedFeatures: featureSet(x64Modified)))
  }

  func testCPUFeatureIntersectionIsCanonicalAndComplete() {
    func intersect(_ left: [String], _ right: [String], capacity: Int = 256) -> [UInt8]? {
      let l = featureSet(left), r = featureSet(right)
      var out = [UInt8](repeating: 0xaa, count: capacity)
      let written = l.withUnsafeBytes { lp in
        r.withUnsafeBytes { rp in
          out.withUnsafeMutableBytes { op in
            intersectCPUFeatureSets(lp, rp, into: op)
          }
        }
      }
      return written.map { Array(out.prefix($0)) }
    }
    XCTAssertEqual(
      intersect(["aes", "avx", "sse3"], ["avx", "avx2", "sse3"]),
      featureSet(["avx", "sse3"]))
    XCTAssertEqual(intersect([], ["aes"]), featureSet([]))
    XCTAssertEqual(intersect(["aes"], ["avx"]), featureSet([]))
    XCTAssertEqual(
      intersect(["aes", "avx"], ["aaa", "aes", "avx", "zzz"]), featureSet(["aes", "avx"]))
    XCTAssertNil(intersect(["aes", "avx"], ["avx", "aes"]))
    XCTAssertNil(intersect(["aes", "avx"], ["aes", "avx"], capacity: 5))
    XCTAssertNil(intersect(["aes", "avx"], ["aes", "avx"], capacity: 2))

    let long = String(repeating: "x", count: 300)
    XCTAssertEqual(intersect([long], [long], capacity: 512), featureSet([long]))

    var trailing = featureSet(["aes"])
    trailing.append(0)
    let valid = featureSet(["aes"])
    var rejectedOut = [UInt8](repeating: 0, count: 16)
    let rejected = trailing.withUnsafeBytes { extra in
      valid.withUnsafeBytes { good in
        rejectedOut.withUnsafeMutableBytes { out in
          intersectCPUFeatureSets(extra, good, into: out)
        }
      }
    }
    XCTAssertNil(rejected)
  }

  func testWrappingViewsAreRejectedBeforeInspection() {
    let target = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 32)
    let trusted = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 5), count: 32)
    XCTAssertFalse(targetFeatureSetIsSupported(target, machine: ElfMachine.x64, trustedFeatures: trusted))
  }
}

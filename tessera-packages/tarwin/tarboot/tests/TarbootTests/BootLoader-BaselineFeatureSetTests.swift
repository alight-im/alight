import Tarboot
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


  func testAdmittedAArch64FeatureSetCoversPublicationTargetsOnlyWithEvidence() {
    let crypto =
      AArch64BootOptionalFeatureBit.aes | AArch64BootOptionalFeatureBit.bf16
      | AArch64BootOptionalFeatureBit.fhm | AArch64BootOptionalFeatureBit.i8mm
      | AArch64BootOptionalFeatureBit.pmull | AArch64BootOptionalFeatureBit.sha1
      | AArch64BootOptionalFeatureBit.sha2 | AArch64BootOptionalFeatureBit.sha3
      | AArch64BootOptionalFeatureBit.sha512
    let bits = crypto | (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 10) | (1 << 11)
      | AArch64BootOptionalFeatureBit.rng
    let capacity = admittedCPUFeatureSetByteCount(
      machine: ElfMachine.aarch64, commonOptionalFeatures: bits)
    XCTAssertGreaterThan(capacity, baselineCPUFeatureSetByteCount(ElfMachine.aarch64))
    var bytes = [UInt8](repeating: 0xA5, count: capacity)
    let written = bytes.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.aarch64, commonOptionalFeatures: bits, into: $0)
    }
    XCTAssertEqual(written, capacity)

    let baseline =
      "bti crc dotprod fcma flagm flagm2 fp16 frintts jscvt lse lse2 pauth rcpc rcpc2 rdm sb ssbs"
      .split(separator: " ").map(String.init)
    let all = (baseline
      + "aes bf16 fhm fpac gcs i8mm mte mte3 pmull rng sha1 sha2 sha3 sha512 sme sme2 sve2"
        .split(separator: " ").map(String.init)).sorted()
    XCTAssertEqual(bytes, featureSetBytes(all))

    func admits(_ target: String, _ features: [String], _ scale: UInt8) -> Bool {
      targetNote(target, features, scale).withUnsafeBytes { note in
        bytes.withUnsafeBytes { trusted in
          targetFeatureSetIsSupported(note, machine: ElfMachine.aarch64, trustedFeatures: trusted)
        }
      }
    }
    let v86 = (baseline
      + "aes bf16 fhm i8mm pmull sha1 sha2 sha3 sha512".split(separator: " ").map(String.init))
      .sorted()
    XCTAssertTrue(admits("aarch64.v86", v86, 1))
    XCTAssertTrue(admits("aarch64.v9", (v86 + ["sve2"]).sorted(), 0))
    let modified = (baseline + "fpac gcs mte mte3 sme sme2".split(separator: " ").map(String.init))
      .sorted()
    XCTAssertTrue(admits("aarch64.base+mte+fpac+gcs+sme2", modified, 1))

    var withoutSHA512 = bytes
    // Rewriting one trusted name is malformed evidence rather than a claim
    // that another target feature is present.
    withoutSHA512[0] = 1
    targetNote("aarch64.v86", v86, 1).withUnsafeBytes { note in
      withoutSHA512.withUnsafeBytes { trusted in
        XCTAssertFalse(targetFeatureSetIsSupported(note, machine: ElfMachine.aarch64, trustedFeatures: trusted))
      }
    }

    var short = [UInt8](repeating: 0xA5, count: capacity - 1)
    XCTAssertNil(short.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.aarch64, commonOptionalFeatures: bits, into: $0)
    })
    XCTAssertEqual(short, [UInt8](repeating: 0xA5, count: capacity - 1))
  }

  func testAdmittedRV64FeatureSetCoversZVKOnlyWithCompleteClosureEvidence() {
    let bits = RV64BootOptionalFeatureBit.zkr | RV64BootOptionalFeatureBit.zvkClosure
    let capacity = admittedCPUFeatureSetByteCount(
      machine: ElfMachine.rv64, commonOptionalFeatures: bits)
    var bytes = [UInt8](repeating: 0, count: capacity)
    XCTAssertEqual(bytes.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.rv64, commonOptionalFeatures: bits, into: $0)
    }, capacity)
    let base =
      "supm v zawrs zba zbb zbs zcb zcmop zfa zfhmin zicbom zicbop zicboz zicfilp zicfiss zicond zihintntl zihintpause zimop zvbb zvfhmin zvkt"
      .split(separator: " ").map(String.init)
    let zvk = (base
      + "zacas zbc zfh zvbc zvfh zvkg zvkned zvknhb".split(separator: " ").map(String.init))
      .sorted()
    XCTAssertEqual(bytes, featureSetBytes((zvk + ["zkr"]).sorted()))
    targetNote("rv64.zvk", zvk, 0).withUnsafeBytes { note in
      bytes.withUnsafeBytes { trusted in
        XCTAssertTrue(targetFeatureSetIsSupported(note, machine: ElfMachine.rv64, trustedFeatures: trusted))
      }
    }

    let baselineCapacity = admittedCPUFeatureSetByteCount(
      machine: ElfMachine.rv64, commonOptionalFeatures: 0)
    var baselineBytes = [UInt8](repeating: 0, count: baselineCapacity)
    XCTAssertEqual(baselineBytes.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.rv64, commonOptionalFeatures: 0, into: $0)
    }, baselineCapacity)
    targetNote("rv64.zvk", zvk, 0).withUnsafeBytes { note in
      baselineBytes.withUnsafeBytes { trusted in
        XCTAssertFalse(targetFeatureSetIsSupported(note, machine: ElfMachine.rv64, trustedFeatures: trusted))
      }
    }
  }

  func testAdmittedX64FeatureSetCoversV4OnlyWithCompleteClosureEvidence() {
    let baselineCapacity = admittedCPUFeatureSetByteCount(
      machine: ElfMachine.x64, commonOptionalFeatures: 0)
    XCTAssertEqual(baselineCapacity, baselineCPUFeatureSetByteCount(ElfMachine.x64))
    var baselineBytes = [UInt8](repeating: 0, count: baselineCapacity)
    XCTAssertEqual(baselineBytes.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.x64, commonOptionalFeatures: 0, into: $0)
    }, baselineCapacity)
    XCTAssertEqual(baselineBytes, featureSetBytes(x64Features))

    let bits = X64BootOptionalFeatureBit.avx512Closure
    let capacity = admittedCPUFeatureSetByteCount(
      machine: ElfMachine.x64, commonOptionalFeatures: bits)
    XCTAssertGreaterThan(capacity, baselineCapacity)
    var bytes = [UInt8](repeating: 0xA5, count: capacity)
    let written = bytes.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.x64, commonOptionalFeatures: bits, into: $0)
    }
    XCTAssertEqual(written, capacity)
    let v4 = (x64Features
      + "avx512bw avx512cd avx512dq avx512f avx512vl".split(separator: " ").map(String.init))
      .sorted()
    XCTAssertEqual(bytes, featureSetBytes(v4))

    targetNote("x64.v4", v4, 4).withUnsafeBytes { note in
      bytes.withUnsafeBytes { trusted in
        XCTAssertTrue(targetFeatureSetIsSupported(note, machine: ElfMachine.x64, trustedFeatures: trusted))
      }
      baselineBytes.withUnsafeBytes { trusted in
        XCTAssertFalse(targetFeatureSetIsSupported(note, machine: ElfMachine.x64, trustedFeatures: trusted))
      }
    }
    // A baseline target stays admitted under either evidence.
    targetNote("x64.v3", x64Features, 2).withUnsafeBytes { note in
      bytes.withUnsafeBytes { trusted in
        XCTAssertTrue(targetFeatureSetIsSupported(note, machine: ElfMachine.x64, trustedFeatures: trusted))
      }
    }

    var short = [UInt8](repeating: 0xA5, count: capacity - 1)
    XCTAssertNil(short.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.x64, commonOptionalFeatures: bits, into: $0)
    })
    XCTAssertEqual(short, [UInt8](repeating: 0xA5, count: capacity - 1))
  }

  func testAdmittedX64FeatureSetCoversAMXOnlyWithCompleteClosureEvidence() {
    let baselineCapacity = admittedCPUFeatureSetByteCount(
      machine: ElfMachine.x64, commonOptionalFeatures: 0)
    var baselineBytes = [UInt8](repeating: 0, count: baselineCapacity)
    XCTAssertEqual(baselineBytes.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.x64, commonOptionalFeatures: 0, into: $0)
    }, baselineCapacity)

    let bits = X64BootOptionalFeatureBit.amxClosure
    let capacity = admittedCPUFeatureSetByteCount(
      machine: ElfMachine.x64, commonOptionalFeatures: bits)
    XCTAssertGreaterThan(capacity, baselineCapacity)
    var bytes = [UInt8](repeating: 0xA5, count: capacity)
    let written = bytes.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.x64, commonOptionalFeatures: bits, into: $0)
    }
    XCTAssertEqual(written, capacity)
    let amx = (x64Features
      + "amx_bf16 amx_int8 amx_tile".split(separator: " ").map(String.init))
      .sorted()
    XCTAssertEqual(bytes, featureSetBytes(amx))

    targetNote("x64.v3+amx", amx, 2).withUnsafeBytes { note in
      bytes.withUnsafeBytes { trusted in
        XCTAssertTrue(targetFeatureSetIsSupported(note, machine: ElfMachine.x64, trustedFeatures: trusted))
      }
      baselineBytes.withUnsafeBytes { trusted in
        XCTAssertFalse(targetFeatureSetIsSupported(note, machine: ElfMachine.x64, trustedFeatures: trusted))
      }
    }

    // AMX evidence does not manufacture the independent AVX-512 closure.
    let v4 = (x64Features
      + "avx512bw avx512cd avx512dq avx512f avx512vl".split(separator: " ").map(String.init))
      .sorted()
    targetNote("x64.v4", v4, 4).withUnsafeBytes { note in
      bytes.withUnsafeBytes { trusted in
        XCTAssertFalse(targetFeatureSetIsSupported(note, machine: ElfMachine.x64, trustedFeatures: trusted))
      }
    }
  }

  func testAdmittedX64FeatureSetCoversAVX10AndAPXOnlyWithEvidence() {
    let baselineCapacity = admittedCPUFeatureSetByteCount(
      machine: ElfMachine.x64, commonOptionalFeatures: 0)
    var baselineBytes = [UInt8](repeating: 0, count: baselineCapacity)
    XCTAssertEqual(baselineBytes.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.x64, commonOptionalFeatures: 0, into: $0)
    }, baselineCapacity)

    // Bit 2 itself denotes the complete publication closure; the redundant
    // x64.v4 bit is not a second prerequisite for encoding it.
    let avx10Bits = X64BootOptionalFeatureBit.avx10Closure
      | X64BootOptionalFeatureBit.avx10Vector256
    let capacity = admittedCPUFeatureSetByteCount(
      machine: ElfMachine.x64, commonOptionalFeatures: avx10Bits)
    var bytes = [UInt8](repeating: 0xA5, count: capacity)
    XCTAssertEqual(bytes.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.x64, commonOptionalFeatures: avx10Bits, into: $0)
    }, capacity)

    let avx10 = (x64Features
      + "avx10_1 avx10_2 avx512bf16 avx512bitalg avx512bw avx512cd avx512dq avx512f avx512fp16 avx512ifma avx512vbmi avx512vbmi2 avx512vl avx512vnni avx512vpopcntdq"
        .split(separator: " ").map(String.init)).sorted()
    XCTAssertEqual(bytes, featureSetBytes(avx10))
    targetNote("x64.avx10_2", avx10, 4).withUnsafeBytes { note in
      bytes.withUnsafeBytes { trusted in
        XCTAssertTrue(targetFeatureSetIsSupported(note, machine: ElfMachine.x64, trustedFeatures: trusted))
      }
      baselineBytes.withUnsafeBytes { trusted in
        XCTAssertFalse(targetFeatureSetIsSupported(note, machine: ElfMachine.x64, trustedFeatures: trusted))
      }
    }

    // The architecture row alone is not machine-wide evidence: after a CPU
    // intersection in which the vector lengths are disjoint, no common width
    // remains and the trusted feature set must omit the whole publication
    // closure even though the pairwise closure bit survived the bitwise AND.
    let disjointWidths = (X64BootOptionalFeatureBit.avx10Closure
      | X64BootOptionalFeatureBit.avx10Vector128)
      & (X64BootOptionalFeatureBit.avx10Closure
        | X64BootOptionalFeatureBit.avx10Vector512)
    XCTAssertEqual(
      admittedCPUFeatureSetByteCount(
        machine: ElfMachine.x64, commonOptionalFeatures: disjointWidths), baselineCapacity)
    var disjointBytes = [UInt8](repeating: 0, count: baselineCapacity)
    XCTAssertEqual(disjointBytes.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.x64, commonOptionalFeatures: disjointWidths, into: $0)
    }, baselineCapacity)
    XCTAssertEqual(disjointBytes, baselineBytes)

    // APX is independent evidence; without it the same vector machine does
    // not gain the extended-general-purpose-register target feature.
    targetNote("x64.apx", (avx10 + ["apx_f"]).sorted(), 4).withUnsafeBytes { note in
      bytes.withUnsafeBytes { trusted in
        XCTAssertFalse(targetFeatureSetIsSupported(note, machine: ElfMachine.x64, trustedFeatures: trusted))
      }
    }

    let apxBits = avx10Bits | X64BootOptionalFeatureBit.apxClosure
    let apxCapacity = admittedCPUFeatureSetByteCount(
      machine: ElfMachine.x64, commonOptionalFeatures: apxBits)
    var apxBytes = [UInt8](repeating: 0xA5, count: apxCapacity)
    XCTAssertEqual(apxBytes.withUnsafeMutableBytes {
      writeAdmittedCPUFeatureSet(
        machine: ElfMachine.x64, commonOptionalFeatures: apxBits, into: $0)
    }, apxCapacity)
    let apx = (avx10 + ["apx_f"]).sorted()
    XCTAssertEqual(apxBytes, featureSetBytes(apx))
    targetNote("x64.apx", apx, 4).withUnsafeBytes { note in
      apxBytes.withUnsafeBytes { trusted in
        XCTAssertTrue(targetFeatureSetIsSupported(note, machine: ElfMachine.x64, trustedFeatures: trusted))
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

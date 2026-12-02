import XCTest

@testable import TarwinSecurity

// Scale benchmark for boot-time CPU hardening admission (Tarwin.md sections
// 5.1 and 25.1, repository performance rule). The operation must inspect
// every CPU because one weak core is fatal, but it must do no hidden work
// beyond that fixed per-CPU evidence pass.
private func hardeningBestOf(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<repetitions {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let cost = DispatchTime.now().uptimeNanoseconds - start
    if cost < best { best = cost }
  }
  return best
}

final class HardeningScaleBenchmarkTests: XCTestCase {
  func testBootHardeningAdmissionAtManyCpuScale() {
    // 4,096 cores is far beyond current machines. Repeated admissions prove
    // the decision remains one linear evidence pass with no growth in train
    // or process history.
    let features: CpuFeatures = [
      .aarch64Base, .aarch64VHE, .aarch64PAN, .aarch64PAN2, .aarch64TGran16,
      .gicv3, .genericTimer, .psci11, .mte,
    ]
    guard let required = requiredKernelHardening(.aarch64, features: features) else {
      XCTFail("supported many-core feature set rejected")
      return
    }
    let cpus = [CpuHardeningState](
      repeating: CpuHardeningState(features: features, active: required), count: 4_096)
    let best = hardeningBestOf(3) {
      var admissions = 0
      for _ in 0..<20 where bootHardeningComplete(.aarch64, cpus: cpus) {
        admissions += 1
      }
      XCTAssertEqual(admissions, 20)
    }
    XCTAssertLessThan(best, 1_000_000_000, "boot hardening admission at 4096 CPUs")
  }

  func testMitigationTableLookupAtFixedCapacity() {
    // CPU admission probes the table once per CPU before user code. Fill the
    // fixed table completely and probe the last row repeatedly; cost must be
    // bounded by the train's fixed row capacity, not by allocation or table
    // reconstruction per CPU.
    var table = CpuMitigationTable(train: 26)
    for model in 0..<CpuMitigationTable.rowCapacity {
      XCTAssertTrue(
        table.append(
          CpuMitigationRow(
            architecture: .x64,
            x64Vendor: x64VendorIntel, x64Family: 6, x64ModelLow: UInt32(model),
            required: [.processPredictorBarrier], vulnerableToSiblingLeak: false)))
    }
    let last = CpuModelIdentifier.x64(
      vendor: x64VendorIntel, family: 6,
      model: UInt32(CpuMitigationTable.rowCapacity - 1), stepping: 0)
    let best = hardeningBestOf(5) {
      var hits = 0
      for _ in 0..<20_000 where table.model(for: last, runningTrain: 26) != nil {
        hits += 1
      }
      XCTAssertEqual(hits, 20_000)
    }
    XCTAssertLessThan(best, 1_000_000_000, "64-row mitigation table lookups")
  }
}

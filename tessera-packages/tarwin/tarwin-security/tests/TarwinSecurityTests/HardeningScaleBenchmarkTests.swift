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

  func testTransferObligationEvaluationAtSchedulerScale() {
    // Process switches and guest exits are hot operations. Deriving and
    // proving the dynamic speculation obligations must remain fixed bitwise
    // work, independent of machine population and scheduling history.
    let policy = MachineSpeculationPolicy(
      processPredictorBarrier: true, coreScheduling: true,
      branchHistoryClearOnUserEntry: true, returnStackFillOnUserEntry: true,
      guestEntryFlush: true, guestExitFlush: true)
    let transfers: [SpeculationControlTransfer] = [
      .userEntry, .processSwitch(sameJob: false), .processSwitch(sameJob: true),
      .guestEntry, .guestExit,
    ]
    let completed: SpeculationTransferOperations = [
      .branchHistoryClear, .returnStackFill, .processPredictorBarrier, .guestBufferFlush,
    ]
    let best = hardeningBestOf(3) {
      var admitted = 0
      for iteration in 0..<2_000_000 {
        let transfer = transfers[iteration % transfers.count]
        if speculationTransferOperationsSatisfied(
          policy: policy, transfer: transfer, completed: completed) {
          admitted += 1
        }
      }
      XCTAssertEqual(admitted, 2_000_000)
    }
    XCTAssertLessThan(best, 1_000_000_000, "2 million speculation transfer decisions")
  }

  func testMaskedIndexAtTableReadScale() {
    // Every table read with an index from user space pays the mask
    // (section 25.8). Twenty million masked reads of a table, most in
    // range and some refused, must stay a few instructions each.
    let table = [UInt8](unsafeUninitializedCapacity: 4_096) { buffer, count in
      for index in 0..<4_096 { buffer[index] = UInt8(truncatingIfNeeded: index) }
      count = 4_096
    }
    let best = hardeningBestOf(3) {
      var sum: UInt64 = 0
      var state: UInt = 0x9e37_79b9
      table.withUnsafeBufferPointer { entries in
        for _ in 0..<20_000_000 {
          state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
          let index = (state >> 40) & 8_191
          if index < 4_096 {
            sum &+= UInt64(entries[Int(speculationSafeIndex(index, bound: 4_096))])
          }
        }
      }
      XCTAssertNotEqual(sum, 0)
    }
    XCTAssertLessThan(best, 2_000_000_000, "20 million masked table reads")
  }
}

import XCTest

@testable import TarwinSecurity

private let everyClass = SpeculativeMitigations(rawValue: 0xFF)
private let n1 = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0xD0C, variant: 4, revision: 1)
private let e1 = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0xD4A, variant: 1, revision: 1)
private let a510 = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0xD46, variant: 0, revision: 2)
private let x3 = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0xD4E, variant: 1, revision: 0)

private func admit(
  architecture: CpuArchitecture = .aarch64, train: UInt32 = 26, running: UInt32 = 26,
  _ cpus: [CpuSpeculationState]
) -> MachineSpeculationPolicy? {
  let table = seedMitigationTable(train: train)
  return cpus.withUnsafeBufferPointer {
    bootSpeculationAdmission(architecture, table: table, runningTrain: running, cpus: $0)
  }
}

final class SpeculationAdmissionTests: XCTestCase {
  func testMachineOfKnownFullyMitigatedCpusIsAdmitted() {
    let active = everyClass.subtracting(.coreScheduling)
    let policy = admit([
      CpuSpeculationState(identifier: a510, active: active),
      CpuSpeculationState(identifier: a510, active: active),
      CpuSpeculationState(identifier: x3, active: active),
    ])
    XCTAssertEqual(
      policy, MachineSpeculationPolicy(processPredictorBarrier: true, coreScheduling: false))
  }

  func testOneUnknownCpuRefusesTheMachine() {
    let unknown = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0x999, variant: 0, revision: 0)
    XCTAssertNil(
      admit([
        CpuSpeculationState(identifier: n1, active: everyClass),
        CpuSpeculationState(identifier: unknown, active: everyClass),
        CpuSpeculationState(identifier: n1, active: everyClass),
      ]))
  }

  func testOneCpuMissingAnyRequiredClassRefusesTheMachine() {
    for bit in 0..<7 {
      let short = everyClass.subtracting(SpeculativeMitigations(rawValue: 1 << UInt64(bit)))
      // The weak CPU is refused wherever it sits, including after a CPU of
      // the same model that was complete.
      for position in 0..<3 {
        var cpus = [CpuSpeculationState](
          repeating: CpuSpeculationState(identifier: n1, active: everyClass), count: 3)
        cpus[position] = CpuSpeculationState(identifier: n1, active: short)
        XCTAssertNil(admit(cpus), "class \(bit) missing on CPU \(position)")
      }
    }
  }

  func testThreadedCoreAnywhereMakesCoreSchedulingMachineWide() {
    let withoutCoreScheduling = everyClass.subtracting(.coreScheduling)
    // A threaded core that does not report core scheduling is refused.
    XCTAssertNil(
      admit([
        CpuSpeculationState(identifier: n1, active: withoutCoreScheduling),
        CpuSpeculationState(identifier: e1, active: withoutCoreScheduling),
      ]))
    let policy = admit([
      CpuSpeculationState(identifier: n1, active: withoutCoreScheduling),
      CpuSpeculationState(identifier: e1, active: everyClass),
    ])
    XCTAssertEqual(policy?.coreScheduling, true)
  }

  func testEmptyMachineWrongArchitectureAndOtherTrainAreRefused() {
    let cpu = CpuSpeculationState(identifier: n1, active: everyClass)
    XCTAssertNil(admit([]))
    XCTAssertNil(admit(architecture: .x64, [cpu]))
    XCTAssertNil(admit(train: 26, running: 27, [cpu]))
    XCTAssertNotNil(admit([cpu]))
  }

  func testAdmissionAtManyCpuScale() {
    // 4,096 cores alternating between two models, so the previous-identity
    // shortcut never applies and every CPU searches the table.
    let cpus = (0..<4_096).map {
      CpuSpeculationState(identifier: $0 % 2 == 0 ? n1 : x3, active: everyClass)
    }
    var best = UInt64.max
    for _ in 0..<3 {
      let start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<5 { XCTAssertNotNil(admit(cpus)) }
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    XCTAssertLessThan(best, 2_000_000_000, "speculation admission at 4096 CPUs")
  }
}

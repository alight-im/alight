import TarwinTime
import TarwinTimeDeep
import XCTest

/// Reference-type box around the noncopyable machine table so the escaping
/// `measure` closure captures only the box.
private final class AdmissionTableBox {
  var table: DeepMachineClockAdmission

  init?(storage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>, bootCPU: Int) {
    guard let bound = unsafe DeepMachineClockAdmission(
      storage: storage, frequency: 1_000_000_000, bootCPU: bootCPU)
    else { return nil }
    table = consume bound
  }
}

/// Reference-type box around the noncopyable clock-refresh rendezvous for
/// the same reason as `AdmissionTableBox`: XCTest's measuring closure may
/// escape the local buffer scopes that pin the rendezvous inputs.
private final class ClockRefreshBox {
  var rendezvous: DeepClockRefreshRendezvous

  init?(
    cpus: UnsafeBufferPointer<DeepClockRefreshCpuReference>,
    targetScratch: UnsafeMutableBufferPointer<Int>
  ) {
    guard let bound = DeepClockRefreshRendezvous(cpus: cpus, targetScratch: targetScratch)
    else { return nil }
    rendezvous = consume bound
  }
}

final class DeepClockAdmissionPerformanceTests: XCTestCase {
  /// The machine records one epoch of CPU membership at the largest machine
  /// the deep-timekeeping surfaces are benchmarked at. Membership lookup,
  /// proof reconstruction and recording are direct-indexed operations: the
  /// measured loop must not grow with the table's 4,096-CPU capacity, and
  /// target selection is the single documented linear pass.
  func testMachineAdmissionBenchmarkAtPhysicalLimit() throws {
    let cpuCount = 4_096
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: cpuCount)
    try slots.withUnsafeMutableBufferPointer { storage in
      let box = try XCTUnwrap(AdmissionTableBox(storage: storage, bootCPU: 0))
      XCTAssertEqual(box.table.capacity, cpuCount)

      // Fill the machine: every CPU admitted by rendezvous evidence.
      // Recording is bounded per CPU and the whole-machine fill is exactly
      // one pass — a boot that costs more per CPU as the machine grows is
      // visible in this pass alone.
      for cpu in 1..<cpuCount {
        guard let proof = admitBenchmarkProof(cpu: cpu) else {
          return XCTFail("scripted admission must succeed")
        }
        XCTAssertNil(box.table.record(cpu: cpu, outcome: .admitted(proof)))
      }

      measure {
        var observed = 0
        for _ in 0..<65_536 {
          // Direct-indexed membership evidence reads across the whole
          // machine identity range: a scan hidden inside either operation
          // would multiply this loop by the table capacity.
          for cpu in [1, 1_024, 2_048, 4_095] {
            if box.table.proof(forCPU: cpu) != nil { observed &+= 1 }
            if box.table.state(forCPU: cpu) == DeepClockAdmissionSlot.admittedState {
              observed &+= 1
            }
          }
        }
        XCTAssertGreaterThan(observed, 0)
      }

      // Target selection is the one sanctioned linear pass: exactly one
      // walk of the machine, producing every admitted CPU in order.
      var output = Array(repeating: -1, count: cpuCount)
      let selection = output.withUnsafeMutableBufferPointer {
        box.table.admittedCPUs(into: $0)
      }
      XCTAssertEqual(selection.written, cpuCount)
      XCTAssertEqual(selection.admitted, cpuCount)
      XCTAssertFalse(selection.truncated)
      XCTAssertEqual(output.first, 0)
      XCTAssertEqual(output.last, cpuCount - 1)

    }
  }

  /// Refresh participation lookup is direct-indexed and participant target
  /// selection remains the single documented machine-wide pass at 4,096 CPUs.
  /// Withholding half the machine must not turn selection into a membership
  /// scan followed by another participation scan: the output is produced in
  /// one pass over the fixed table and contains exactly the participating
  /// half.
  func testRefreshParticipationBenchmarkAtPhysicalLimit() throws {
    let cpuCount = 4_096
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: cpuCount)
    try slots.withUnsafeMutableBufferPointer { storage in
      let box = try XCTUnwrap(AdmissionTableBox(storage: storage, bootCPU: 0))
      for cpu in 1..<cpuCount {
        guard let proof = admitBenchmarkProof(cpu: cpu) else {
          return XCTFail("scripted admission must succeed")
        }
        XCTAssertNil(box.table.record(cpu: cpu, outcome: .admitted(proof)))
      }
      for cpu in stride(from: 1, to: cpuCount, by: 2) {
        XCTAssertEqual(box.table.withholdRefreshParticipant(cpu: cpu), .withheld)
      }

      var output = Array(repeating: -1, count: cpuCount)
      measure {
        var observed = 0
        // Repeated direct lookups across the machine would expose any hidden
        // scan in participation evidence immediately at this scale.
        for _ in 0..<16_384 {
          for cpu in [0, 1, 2_048, 4_095] {
            if box.table.refreshParticipation(forCPU: cpu) == .participating {
              observed &+= 1
            }
          }
        }
        XCTAssertGreaterThan(observed, 0)

        let selection = output.withUnsafeMutableBufferPointer {
          box.table.refreshParticipantCPUs(into: $0)
        }
        XCTAssertEqual(selection.written, cpuCount / 2)
        XCTAssertEqual(selection.participants, cpuCount / 2)
        XCTAssertEqual(output[selection.written - 1], cpuCount - 2)
      }
    }
  }

  /// A complete machine clock-refresh generation at 4,096 CPUs is exactly
  /// one linear capture/delivery pass over the admitted membership. The
  /// synchronous kick acknowledges each target immediately, so each measured
  /// iteration includes target capture, publication ordering, mailbox
  /// request and completion checking for the full machine.
  func testMachineEpochRefreshBenchmarkAtPhysicalLimit() throws {
    let cpuCount = 4_096
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: cpuCount)
    try slots.withUnsafeMutableBufferPointer { storage in
      let box = try XCTUnwrap(AdmissionTableBox(storage: storage, bootCPU: 0))
      for cpu in 1..<cpuCount {
        guard let proof = admitBenchmarkProof(cpu: cpu) else {
          return XCTFail("scripted admission must succeed")
        }
        XCTAssertNil(box.table.record(cpu: cpu, outcome: .admitted(proof)))
      }

      let states = UnsafeMutableBufferPointer<DeepClockRefreshCpuState>.allocate(
        capacity: cpuCount)
      for index in states.indices {
        states.initializeElement(at: index, to: DeepClockRefreshCpuState())
      }
      defer {
        states.deinitialize()
        states.deallocate()
      }
      var references: [DeepClockRefreshCpuReference] = []
      references.reserveCapacity(cpuCount)
      for index in states.indices {
        references.append(DeepClockRefreshCpuReference(UnsafePointer(states.baseAddress! + index)))
      }
      var refreshScratch = Array(repeating: 0, count: cpuCount)
      try references.withUnsafeBufferPointer { cpuBuffer in
        try refreshScratch.withUnsafeMutableBufferPointer { scratchBuffer in
          let refreshBox = try XCTUnwrap(ClockRefreshBox(
            cpus: cpuBuffer, targetScratch: scratchBuffer))
          measure {
            let result = refreshBox.rendezvous.beginClockEpochRefreshAfterPublication(
              admission: box.table, initiatingCpu: 0,
              publish: { true },
              refreshLocal: { _ in true },
              kick: { cpu, ticket in
                refreshBox.rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket)
              })
            guard case .started(let start) = result, case .complete = start else {
              XCTFail("a synchronously served full-machine refresh must complete")
              return
            }
          }
        }
      }
    }
  }
}

/// One scripted rendezvous admission on a private exchange. Each CPU pair
/// owns its exchange in machine composition, so the benchmark's proofs are
/// produced exactly as boot produces them, one pair at a time.
@available(macOS 15, *)
private func admitBenchmarkProof(cpu: Int) -> DeepCounterEpochProof? {
  guard var sequencer = DeepCounterRoundSequencer() else { return nil }
  let exchange = CounterExchange()
  var now = UInt64(4_000_000)
  var served = UInt64(0)
  var looks = 0
  return deepAdmitSecondaryClockCPU(
    cpu: cpu, frequency: 1_000_000_000, exchange: exchange, sequencer: &sequencer,
    counter: { now },
    waiting: {
      looks += 1
      now &+= 1_000_000
      if let round = exchange.answer(after: served, counter: { now }, waiting: { false }) {
        served = round
      }
      return looks < 100_000
    }
  ).proof
}

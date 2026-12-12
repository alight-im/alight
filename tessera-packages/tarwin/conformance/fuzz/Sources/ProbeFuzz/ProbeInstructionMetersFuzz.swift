import FuzzCore
import TarwinProbeKernel

extension ProbeFuzz {
  // MARK: Instruction-meter evidence

  /// Drive the boot-persistent meter bitset with sparse, duplicate and
  /// out-of-population CPU records, then judge every per-CPU and population
  /// answer against an independent bit vector. The population answer is exact
  /// composition evidence only: a partial nonzero count is not proof of any
  /// smaller prefix, and even a completed count answers no mismatched,
  /// larger or zero population.
  static func instructionMeters(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "meters")
    let cpus = 1 + word(&bytes) % 130
    guard let layout = ProbeInstructionMeterStorageLayout(cpus: cpus) else {
      evaluation.fail("meter-install-refused")
      evaluation.outcome = "meters:no-layout"
      return evaluation
    }
    let backing = UnsafeMutableRawBufferPointer.allocate(
      byteCount: layout.totalBytes, alignment: 4096)
    defer { backing.deallocate() }
    let object = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)
    defer { object.deallocate() }
    guard layout.install(storage: backing, metersAt: object) == object else {
      evaluation.fail("meter-install-refused")
      evaluation.outcome = "meters:not-installed"
      return evaluation
    }
    defer { object.deinitialize(count: 1) }

    var model = [Bool](repeating: false, count: Int(cpus))
    var modelArmed: UInt64 = 0
    let readerCallCount = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    readerCallCount.initialize(to: 0)
    defer {
      readerCallCount.deinitialize(count: 1)
      readerCallCount.deallocate()
    }
    let source = ProbeInstructionMeterSource(
      evidence: UnsafePointer(object), owner: UnsafeRawPointer(readerCallCount)
    ) { owner, cpu in
      let count = UnsafeMutableRawPointer(mutating: owner!).assumingMemoryBound(to: UInt64.self)
      count.pointee += 1
      return 5_000 + cpu
    }

    func checkEvidence(_ evaluation: inout FuzzEvaluation, step: Int) {
      for cpu in 0..<cpus {
        let expected = model[Int(cpu)]
        evaluation.require(
          object.pointee.armed(cpu: cpu) == expected,
          "meter-cpu-evidence-differs")
      }
      evaluation.require(
        !object.pointee.armed(cpu: cpus) && !object.pointee.armed(cpu: cpus &+ 1),
        "meter-cpu-evidence-differs")
      for form in 0..<6 {
        let query: UInt64
        switch form {
        case 0: query = 0
        case 1: query = 1
        case 2: query = cpus - 1
        case 3: query = cpus
        case 4: query = cpus + 1
        default: query = cpus + 2
        }
        let expected = query == cpus && modelArmed == cpus
        evaluation.require(
          object.pointee.armed(cpus: query) == expected,
          "meter-population-admission-differs")
      }
      evaluation.require(
        source.admissionArmed == (modelArmed == cpus),
        "meter-source-admission-differs")
      evaluation.edge("meter:step:\(step):armed:\(modelArmed == cpus)")
    }

    var steps = 0
    while !bytes.exhausted && steps < 64 && evaluation.failures.isEmpty {
      steps += 1
      switch bytes.u8() % 4 {
      case 0:
        let cpu = word(&bytes) % (cpus + 2)
        let valid = cpu < cpus
        let wasArmed = valid && model[Int(cpu)]
        let expected = valid && !wasArmed
        let recorded = object.pointee.recordArmed(cpu: cpu)
        if expected {
          model[Int(cpu)] = true
          modelArmed += 1
        }
        evaluation.require(recorded == expected, "meter-record-differs")
        evaluation.edge("meter:record:\(valid ? wasArmed ? "duplicate" : "new" : "outside")")
      case 1:
        let cpu = word(&bytes) % (cpus + 2)
        let expected = cpu < cpus && model[Int(cpu)]
        evaluation.require(
          object.pointee.armed(cpu: cpu) == expected,
          "meter-cpu-evidence-differs")
        evaluation.edge("meter:cpu-query:\(expected)")
      case 2:
        let form = bytes.u8() % 6
        let query: UInt64
        switch form {
        case 0: query = 0
        case 1: query = 1
        case 2: query = cpus - 1
        case 3: query = cpus
        case 4: query = cpus + 1
        default: query = word(&bytes)
        }
        let expected = query == cpus && modelArmed == cpus
        evaluation.require(
          object.pointee.armed(cpus: query) == expected,
          "meter-population-admission-differs")
        evaluation.edge("meter:population-query:\(form):\(expected)")
      default:
        let cpu = word(&bytes) % (cpus + 2)
        let before = readerCallCount.pointee
        let expected = cpu < cpus && model[Int(cpu)]
        let expectedValue: UInt64? = expected ? 5_000 + cpu : nil
        let observed = source.read(cpu: cpu)
        evaluation.require(observed == expectedValue, "meter-read-gate-differs")
        evaluation.require(readerCallCount.pointee == before + (expected ? 1 : 0), "meter-read-gate-differs")
        evaluation.edge("meter:read:\(expected)")
      }
      checkEvidence(&evaluation, step: steps)
    }

    evaluation.outcome = "meters:\(evaluation.failures.isEmpty ? "held" : "broken")"
    evaluation.edge("outcome:meters")
    return evaluation
  }

  static func meterSeeds() -> [[UInt8]] {
    // Four CPUs. The first seed arms only CPU 3, repeats that publication and
    // then queries population zero, one, smaller, exact and larger forms; the
    // monotone-total prefix mistake is a counterexample in that seed. The
    // second completes the population and proves exact admission plus source
    // reads. The third covers the cross-word 130-CPU boundary and
    // out-of-population evidence.
    return [
      [8, 3, 0, 3, 0, 3, 2, 0, 2, 1, 2, 2, 2, 3, 2, 4],
      [8, 3, 0, 0, 0, 1, 0, 2, 0, 3, 2, 3, 3, 0, 3, 3, 2, 1, 2, 4],
      [8, 64, 129, 0, 64, 129, 0, 64, 130, 0, 64, 131, 2, 3, 3, 64, 129, 3, 64, 130],
    ]
  }
}

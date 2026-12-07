import TarwinTime
import TarwinTimeDeep
import XCTest

private struct MachineClockHardware: CalibrationHardware {
  var counter: UInt64?

  mutating func readCounter() -> UInt64? { counter }
  mutating func readReference() -> UInt64? { nil }
  mutating func wait(nanoseconds: UInt64) {}
}

private func machinePage() -> UnsafeMutableRawBufferPointer {
  UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
}

private func platformStart(
  frequency: UInt64 = 1_000_000_000, origin: UInt64 = 42
) -> DeepPlatformClockStart? {
  DeepPlatformClockStart(
    calibration: CalibratedCounter(frequency: frequency, evidence: .reported),
    reference: nil, originCounter: origin)
}

private func x64Start(
  frequency: UInt64 = 1_000_000_000, origin: UInt64 = 42, cpu: UInt64 = 0
) -> DeepX64ClockStart? {
  guard let clock = DeepClockStart(
    calibration: CalibratedCounter(frequency: frequency, evidence: .corroborated),
    reference: .eventTimer, originCounter: origin)
  else { return nil }
  return DeepX64ClockStart(clock: clock, cpu: cpu)
}

private func rv64Start(
  frequency: UInt64 = 10_000_000, origin: UInt64 = 42, cpu: UInt64 = 0
) -> DeepRv64ClockStart? {
  guard let clock = DeepPlatformClockStart(
    calibration: CalibratedCounter(frequency: frequency, evidence: .reported),
    reference: nil, originCounter: origin)
  else { return nil }
  return DeepRv64ClockStart(clock: clock, cpu: cpu)
}

final class DeepMachineClockTests: XCTestCase {
  func testPlatformClockStartPublishesPageAndBootEpochTogether() throws {
    let page = machinePage()
    defer { page.deallocate() }
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 4)
    try slots.withUnsafeMutableBufferPointer { storage in
      let start = try XCTUnwrap(platformStart())
      var publicationVisibleAtVerification = false
      guard let machine = unsafe DeepMachineClock(
        freshPage: page, platformStart: start, admissionStorage: storage,
        bootCPU: 2, clockResource: 7, powerResource: 9,
        verificationCounter: {
          if let reader = TimePageReader(page: UnsafeRawBufferPointer(page)),
            reader.read(counter: { 142 }) != nil
          {
            publicationVisibleAtVerification = true
          }
          return 142
        })
      else {
        XCTFail("machine clock binding refused valid evidence")
        return
      }

      let time = try XCTUnwrap(machine.time.read(counter: { 142 }))
      XCTAssertEqual(time.monotonic, 100)
      XCTAssertEqual(time.boot, 100)
      XCTAssertNil(time.utc)
      XCTAssertEqual(machine.frequency, 1_000_000_000)
      XCTAssertEqual(machine.resolution, 1)
      XCTAssertEqual(machine.bootCPU, 2)
      XCTAssertEqual(machine.originCounter, 42)
      XCTAssertTrue(publicationVisibleAtVerification)

      let proof = try XCTUnwrap(machine.admission.proof(forCPU: 2))
      XCTAssertEqual(proof.frequency, machine.frequency)
      XCTAssertEqual(proof.evidence, .clockDefinition)
      XCTAssertEqual(machine.admission.refreshParticipation(forCPU: 2), .participating)
      XCTAssertEqual(machine.admission.refreshParticipation(forCPU: 1), .unproven)
    }
  }

  func testCalibratedClockStartUsesTheSameEpochForPublicationAndAdmission() throws {
    let page = machinePage()
    defer { page.deallocate() }
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      let start = try XCTUnwrap(x64Start(frequency: 24_000_000, origin: 96))
      guard var machine = unsafe DeepMachineClock(
        freshPage: page, x64Start: start, admissionStorage: storage,
        bootCPU: 0, clockResource: 7, powerResource: 9,
        verificationCounter: { 120 })
      else {
        XCTFail("x64 machine clock binding refused valid evidence")
        return
      }

      let initial = try XCTUnwrap(machine.time.read(counter: { 120 }))
      XCTAssertEqual(initial.monotonic, 1_000)
      XCTAssertEqual(machine.resolution, 42)
      XCTAssertTrue(machine.time.stepUTC(to: 10_000, counter: 120, authorizedBy: 7))
      let stepped = try XCTUnwrap(machine.time.read(counter: { 144 }))
      XCTAssertEqual(stepped.utc, 11_000)
      XCTAssertEqual(machine.admission.proof(forCPU: 0)?.evidence, .clockDefinition)
    }
  }

  func testX64MachineClockRequiresTheClockStartCPU() throws {
    let start = try XCTUnwrap(x64Start(cpu: 0))
    let page = machinePage()
    defer { page.deallocate() }
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    slots.withUnsafeMutableBufferPointer { storage in
      guard let wrong = unsafe DeepMachineClock(
        freshPage: page, x64Start: start, admissionStorage: storage,
        bootCPU: 1, clockResource: 7, powerResource: 9,
        verificationCounter: { 42 })
      else { return }
      XCTFail("x64 start for CPU 0 constructed boot CPU \(wrong.bootCPU)")
    }
    slots.withUnsafeMutableBufferPointer { storage in
      guard let machine = unsafe DeepMachineClock(
        freshPage: page, x64Start: start, admissionStorage: storage,
        bootCPU: 0, clockResource: 7, powerResource: 9,
        verificationCounter: { 42 })
      else {
        XCTFail("CPU-bound x64 start was refused")
        return
      }
      XCTAssertEqual(machine.admission.proof(forCPU: 0)?.evidence, .clockDefinition)
    }
  }

  func testRv64MachineClockRequiresTheClockStartCPU() throws {
    let start = try XCTUnwrap(rv64Start(cpu: 0))
    let wrongPage = machinePage()
    defer { wrongPage.deallocate() }
    var wrongSlots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    wrongSlots.withUnsafeMutableBufferPointer { storage in
      guard let wrong = unsafe DeepMachineClock(
        freshPage: wrongPage, rv64Start: start, admissionStorage: storage,
        bootCPU: 1, clockResource: 7, powerResource: 9,
        verificationCounter: { 42 })
      else { return }
      XCTFail("rv64 start for CPU 0 constructed boot CPU \(wrong.bootCPU)")
    }

    let page = machinePage()
    defer { page.deallocate() }
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard let machine = unsafe DeepMachineClock(
        freshPage: page, rv64Start: start, admissionStorage: storage,
        bootCPU: 0, clockResource: 7, powerResource: 9,
        verificationCounter: { 42 })
      else {
        XCTFail("CPU-bound rv64 start was refused")
        return
      }
      let time = try XCTUnwrap(machine.time.read(counter: { 42 }))
      XCTAssertEqual(time.monotonic, 0)
      XCTAssertEqual(machine.frequency, 10_000_000)
      XCTAssertEqual(machine.admission.proof(forCPU: 0)?.evidence, .clockDefinition)
    }
  }

  func testAarch64MachineClockRequiresTheVirtualProofsCPU() throws {
    var hardware = MachineClockHardware(counter: 42)
    let result = deepAarch64ClockStart(
      cpu: 0, currentCPU: { 0 },
      readFrequency: { 1_000_000_000 }, readOffset: { 0 }, writeZeroOffset: { true },
      reference: nil, hardware: &hardware)
    guard case .success(let start) = result else {
      XCTFail("aarch64 clock start refused: \(result)")
      return
    }

    let wrongPage = machinePage()
    defer { wrongPage.deallocate() }
    var wrongSlots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    wrongSlots.withUnsafeMutableBufferPointer { storage in
      guard let wrongMachine = unsafe DeepMachineClock(
        freshPage: wrongPage, aarch64Start: start, admissionStorage: storage,
        bootCPU: 1, clockResource: 7, powerResource: 9,
        verificationCounter: { 42 })
      else { return }
      XCTFail("aarch64 proof for CPU 0 constructed boot CPU \(wrongMachine.bootCPU)")
    }

    let page = machinePage()
    defer { page.deallocate() }
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard let machine = unsafe DeepMachineClock(
        freshPage: page, aarch64Start: start, admissionStorage: storage,
        bootCPU: 0, clockResource: 7, powerResource: 9,
        verificationCounter: { 42 })
      else {
        XCTFail("proven aarch64 clock was refused")
        return
      }
      let time = try XCTUnwrap(machine.time.read(counter: { 42 }))
      XCTAssertEqual(time.monotonic, 0)
      XCTAssertEqual(machine.admission.proof(forCPU: 0)?.evidence, .clockDefinition)
    }
  }

  func testParavirtualMachineClockBindsTheLaneCPUAndSyntheticEpoch() throws {
    let record = UnsafeMutableRawPointer.allocate(byteCount: 32, alignment: 4)
    defer { record.deallocate() }
    let lane = try XCTUnwrap(unsafe X64ParavirtualClockLane(
      cpu: 1, cpuCount: 2, record: UnsafeRawPointer(record)))
    let sample = ParavirtualClockSample(
      tscTimestamp: 1_000, systemTime: 5_000, multiplier: 1 << 31, shift: 1, stable: true)
    let snapshot = ParavirtualCounterSnapshot(
      scale: sample, counter: 1_000, systemTime: 5_000, machineStable: true)
    let start = try XCTUnwrap(DeepParavirtualClockStart(
      snapshot: snapshot, lane: lane, utc: 70_000))

    let wrongPage = machinePage()
    defer { wrongPage.deallocate() }
    var wrongSlots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    wrongSlots.withUnsafeMutableBufferPointer { storage in
      guard let wrongMachine = unsafe DeepMachineClock(
        freshPage: wrongPage, paravirtualStart: start, admissionStorage: storage,
        bootCPU: 0, clockResource: 7, powerResource: 9,
        verificationCounter: { start.originCounter })
      else { return }
      XCTFail("paravirtual lane for vCPU 1 constructed boot CPU \(wrongMachine.bootCPU)")
    }

    let page = machinePage()
    defer { page.deallocate() }
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard let machine = unsafe DeepMachineClock(
        freshPage: page, paravirtualStart: start, admissionStorage: storage,
        bootCPU: 1, clockResource: 7, powerResource: 9,
        verificationCounter: { start.originCounter + 25 })
      else {
        XCTFail("paravirtual machine clock binding refused valid evidence")
        return
      }
      XCTAssertEqual(machine.frequency, 1_000_000_000)
      XCTAssertEqual(machine.resolution, 1)
      let time = try XCTUnwrap(machine.time.read(counter: { start.originCounter + 25 }))
      XCTAssertEqual(time.monotonic, 25)
      XCTAssertEqual(time.boot, 25)
      XCTAssertEqual(time.utc, 70_025)
      XCTAssertEqual(machine.admission.proof(forCPU: 1)?.evidence, .clockDefinition)
    }
  }

  func testVerificationBeforeTheOriginDoesNotRecordBootMembership() throws {
    let start = try XCTUnwrap(platformStart(origin: 42))
    let page = machinePage()
    defer { page.deallocate() }
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    slots.withUnsafeMutableBufferPointer { storage in
      if let invalid = unsafe DeepMachineClock(
        freshPage: page, platformStart: start, admissionStorage: storage,
        bootCPU: 0, clockResource: 7, powerResource: 9,
        verificationCounter: { 41 })
      {
        XCTFail("a pre-origin verification sample constructed boot CPU \(invalid.bootCPU)")
        return
      }
      guard let machine = unsafe DeepMachineClock(
        freshPage: page, platformStart: start, admissionStorage: storage,
        bootCPU: 0, clockResource: 7, powerResource: 9,
        verificationCounter: { 42 })
      else {
        XCTFail("a refused verification sample poisoned later construction")
        return
      }
      XCTAssertEqual(machine.admission.proof(forCPU: 0)?.evidence, .clockDefinition)
    }
  }

  func testInvalidBootCPUOrResourcePairNeverConstructsAMachineClock() throws {
    let start = try XCTUnwrap(platformStart())
    for bootCPU in [-1, 4] {
      let page = machinePage()
      defer { page.deallocate() }
      var slots = Array(repeating: DeepClockAdmissionSlot(), count: 4)
      slots.withUnsafeMutableBufferPointer { storage in
        guard let invalidMachine = unsafe DeepMachineClock(
          freshPage: page, platformStart: start, admissionStorage: storage,
          bootCPU: bootCPU, clockResource: 7, powerResource: 9,
          verificationCounter: { 42 })
        else { return }
        XCTFail("out-of-range CPU constructed machine boot \(invalidMachine.bootCPU)")
      }
    }

    let page = machinePage()
    defer { page.deallocate() }
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 4)
    slots.withUnsafeMutableBufferPointer { storage in
      var invalidVerificationReads = 0
      guard let invalidMachine = unsafe DeepMachineClock(
        freshPage: page, platformStart: start, admissionStorage: storage,
        bootCPU: 0, clockResource: 7, powerResource: 7,
        verificationCounter: {
          invalidVerificationReads += 1
          return 42
        })
      else {
        XCTAssertEqual(invalidVerificationReads, 0)
        guard let recovered = unsafe DeepMachineClock(
          freshPage: page, platformStart: start, admissionStorage: storage,
          bootCPU: 0, clockResource: 7, powerResource: 9,
          verificationCounter: { 42 })
        else {
          XCTFail("a refused resource pair poisoned later machine-clock construction")
          return
        }
        XCTAssertEqual(recovered.admission.proof(forCPU: 0)?.evidence, .clockDefinition)
        return
      }
      XCTFail("duplicate resource words constructed machine boot \(invalidMachine.bootCPU)")
    }
  }

  /// Nil is the verification port's explicit unreadable/unplaced-counter
  /// answer. It is construction refusal, not a zero counter and not license
  /// to record boot-CPU epoch membership.
  func testUnavailableVerificationDoesNotRecordBootMembership() throws {
    let start = try XCTUnwrap(platformStart(origin: 42))
    let page = machinePage()
    defer { page.deallocate() }
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    slots.withUnsafeMutableBufferPointer { storage in
      guard let invalid = unsafe DeepMachineClock(
        freshPage: page, platformStart: start, admissionStorage: storage,
        bootCPU: 0, clockResource: 7, powerResource: 9,
        verificationCounter: { nil })
      else {
        XCTAssertEqual(storage[0].state, 0)
        return
      }
      XCTFail("unavailable verification evidence constructed boot CPU \(invalid.bootCPU)")
    }
  }

  /// Machine-clock binding is boot-once fixed-cost work: it publishes one
  /// page and writes one boot-CPU admission slot, never scanning the dense
  /// machine table even when the machine has the architectural CPU maximum.
  /// The loop covers both the generic platform form and the rv64 CPU-bound
  /// form so architecture evidence checking stays in the measured operation.
  func testMachineClockBindingBenchmarkAtMachineScale() throws {
    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 4_096)
    slots.withUnsafeMutableBufferPointer { storage in
      measure {
        var constructed = 0
        for _ in 0..<32 {
          let page = machinePage()
          storage[4_095] = DeepClockAdmissionSlot()
          if let start = platformStart(),
            let machine = unsafe DeepMachineClock(
              freshPage: page, platformStart: start, admissionStorage: storage,
              bootCPU: 4_095, clockResource: 7, powerResource: 9,
              verificationCounter: { 42 })
          {
            constructed += machine.bootCPU == 4_095 ? 1 : 0
          }
          page.deallocate()

          let rv64Page = machinePage()
          storage[4_095] = DeepClockAdmissionSlot()
          if let start = rv64Start(cpu: 4_095),
            let machine = unsafe DeepMachineClock(
              freshPage: rv64Page, rv64Start: start, admissionStorage: storage,
              bootCPU: 4_095, clockResource: 7, powerResource: 9,
              verificationCounter: { 42 })
          {
            constructed += machine.bootCPU == 4_095 ? 1 : 0
          }
          rv64Page.deallocate()
        }
        XCTAssertEqual(constructed, 64)
      }
    }
  }
}

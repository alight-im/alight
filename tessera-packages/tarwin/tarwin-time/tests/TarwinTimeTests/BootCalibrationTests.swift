import TarwinTime
import Testing
import XCTest

/// A machine's time hardware on one clock of femtoseconds: a counter and a
/// wrapping reference that both count real time, reads that take time, and
/// delays a test puts inside a chosen read of the reference.
private struct Bench: CalibrationHardware {
  var femtoseconds: UInt64 = 7_000_000_000_000
  let counterHz: UInt64
  let reference: ReferenceTimerDescription?
  /// Parts per million the reference runs fast (negative: slow).
  var referenceErrorPPM: Int64 = 0
  var readCostFS: UInt64 = 200_000_000
  /// False for a wait that returns at once.
  var waits = true
  var referenceStands = false
  /// Read of the reference (counted from 1) → femtoseconds that pass
  /// between that read and the counter read after it.
  var delays: [Int: UInt64] = [:]
  var referenceReads = 0

  init(counterHz: UInt64, reference: ReferenceTimerDescription?) {
    self.counterHz = counterHz
    self.reference = reference
  }

  private func count(_ hz: UInt64) -> UInt64 {
    let (q, r) = femtoseconds.quotientAndRemainder(dividingBy: 1_000_000_000_000_000)
    let whole = hz.multipliedFullWidth(by: r)
    return q * hz + (1_000_000_000_000_000 as UInt64).dividingFullWidth(whole).quotient
  }

  mutating func readCounter() -> UInt64? {
    femtoseconds += readCostFS
    return count(counterHz)
  }

  mutating func readReference() -> UInt64? {
    guard let reference else { return nil }
    referenceReads += 1
    femtoseconds += readCostFS
    let hz = UInt64(Int64(reference.frequency) + Int64(reference.frequency) * referenceErrorPPM / 1_000_000)
    let value = referenceStands ? 41 : count(hz)
    femtoseconds += delays[referenceReads] ?? 0
    return reference.bits == 64 ? value : value & ((1 << reference.bits) - 1)
  }

  mutating func wait(nanoseconds: UInt64) {
    if waits { femtoseconds += nanoseconds * 1_000_000 }
  }
}

private let powerTimer = ReferenceTimerDescription.acpiPowerTimer(fixedFlags: 0)
private let eventTimer = ReferenceTimerDescription.eventTimer(capabilities: 10_000_000 << 32 | 1 << 13)!

private func calibrate(
  _ bench: inout Bench, _ report: CounterFrequencyReport, _ policy: CalibrationPolicy = CalibrationPolicy()
) -> Result<CalibratedCounter, CalibrationFailure> {
  calibrateCounter(report: report, reference: bench.reference, policy: policy, hardware: &bench)
}

private func off(_ frequency: UInt64, from truth: UInt64) -> UInt64 {
  (frequency > truth ? frequency - truth : truth - frequency) * 1_000_000 / truth
}

@Test func anExactReportIsTheFrequencyWhenTheReferenceAgreesAndIsRefusedWhenItDoesNot() throws {
  for truth in [24_000_000 as UInt64, 1_000_000_000, 2_994_374_000] {
    var honest = Bench(counterHz: truth, reference: powerTimer)
    #expect(try calibrate(&honest, .exact(truth)).get() == CalibratedCounter(frequency: truth, evidence: .corroborated))
    for wrong in [truth - truth / 100, truth + truth / 100, truth / 2, truth * 3] {
      var bench = Bench(counterHz: truth, reference: powerTimer)
      #expect(calibrate(&bench, .exact(wrong)) == .failure(.notCorroborated), "reported \(wrong) of \(truth)")
    }
  }
}

@Test func withoutASecondReferenceAnExactReportStandsAndAnythingLessIsNoClock() throws {
  var bench = Bench(counterHz: 1_000_000_000, reference: nil)
  #expect(try calibrate(&bench, .exact(990_000_000)).get() == CalibratedCounter(frequency: 990_000_000, evidence: .reported))
  #expect(calibrate(&bench, .none) == .failure(.noFrequency))
  #expect(calibrate(&bench, .nominal(1_000_000_000)) == .failure(.noFrequency))
  #expect(calibrate(&bench, .exact(0)) == .failure(.noFrequency))
  #expect(bench.referenceReads == 0)
}

@Test func aCounterNothingReportsIsMeasuredAgainstTheSecondReference() throws {
  let policy = CalibrationPolicy()
  for reference in [powerTimer, ReferenceTimerDescription.acpiPowerTimer(fixedFlags: 1 << 8), eventTimer] {
    for truth in [24_000_000 as UInt64, 1_193_182_000, 2_994_374_117, 5_700_000_003] {
      for report in [CounterFrequencyReport.none, .nominal(truth + truth / 50), .exact(0)] {
        var bench = Bench(counterHz: truth, reference: reference)
        let found = try calibrate(&bench, report, policy).get()
        #expect(off(found.frequency, from: truth) <= policy.tolerancePPM, "\(found.frequency) for \(truth)")
        guard case .measured(let uncertainty) = found.evidence else {
          Issue.record("not measured: \(found.evidence)")
          continue
        }
        // The truth is inside what the measurement claims.
        #expect(found.frequency - uncertainty <= truth && truth <= found.frequency + uncertainty)
      }
    }
  }
}

@Test func aMeasurementCarriesTheReferencesErrorAndNoMore() throws {
  var bench = Bench(counterHz: 3_000_000_000, reference: eventTimer)
  bench.referenceErrorPPM = 200
  let found = try calibrate(&bench, .none).get()
  // A reference 200 ppm fast sees the counter 200 ppm slow.
  let seen = off(found.frequency, from: 3_000_000_000)
  #expect(seen >= 150 && seen <= 250 && found.frequency < 3_000_000_000)
}

@Test func aMeasurementFarFromTheNominalReportIsRefused() throws {
  var bench = Bench(counterHz: 3_000_000_000, reference: eventTimer)
  #expect(calibrate(&bench, .nominal(3_400_000_000)) == .failure(.notCorroborated))
  #expect(calibrate(&bench, .nominal(2_600_000_000)) == .failure(.notCorroborated))
}

@Test func aReadTheMachineInterruptedIsNoEvidence() throws {
  // 3 ms pass inside the first read of the reference: against 50 ms that
  // is sixty times the tolerance. The comparison it widens is not used.
  let truth: UInt64 = 2_400_000_000
  for disturbed in [1, 2, 3] {
    var measured = Bench(counterHz: truth, reference: eventTimer)
    measured.delays[disturbed] = 3_000_000_000_000
    let found = try calibrate(&measured, .none).get()
    #expect(off(found.frequency, from: truth) <= 500, "read \(disturbed)")

    var reported = Bench(counterHz: truth, reference: eventTimer)
    reported.delays[disturbed] = 3_000_000_000_000
    #expect(try calibrate(&reported, .exact(truth)).get().frequency == truth)
    // And it does not make a wrong report right.
    var wrong = Bench(counterHz: truth, reference: eventTimer)
    wrong.delays[disturbed] = 3_000_000_000_000
    #expect(calibrate(&wrong, .exact(truth + truth / 20)) == .failure(.notCorroborated))
  }
  // Every comparison disturbed: nothing is measured.
  var hopeless = Bench(counterHz: truth, reference: eventTimer)
  for read in 1...64 { hopeless.delays[read] = 3_000_000_000_000 }
  #expect(calibrate(&hopeless, .none) == .failure(.notCorroborated))
}

@Test func aReferenceTooCoarseForTheToleranceMeasuresNothing() throws {
  // One count is a millisecond: 50 ms cannot show 500 ppm.
  let coarse = try #require(ReferenceTimerDescription(frequency: 1_000, bits: 32))
  var bench = Bench(counterHz: 1_000_000_000, reference: coarse)
  #expect(calibrate(&bench, .none) == .failure(.notCorroborated))
  // Compared for long enough, it can.
  var long = Bench(counterHz: 1_000_000_000, reference: coarse)
  let found = try calibrate(&long, .none, CalibrationPolicy(minimumNS: 20_000_000_000)).get()
  #expect(off(found.frequency, from: 1_000_000_000) <= 500)
}

@Test func theCalibrationEndsWhateverTheHardwareDoes() throws {
  // A reference that stands still.
  var stuck = Bench(counterHz: 1_000_000_000, reference: powerTimer)
  stuck.referenceStands = true
  #expect(calibrate(&stuck, .none) == .failure(.notCorroborated))
  let policy = CalibrationPolicy()
  #expect(stuck.referenceReads <= Int(policy.windows) * 8)

  // A wait that returns at once, with the reads left at what a real wait
  // needs: no comparison covers its time.
  var spinning = Bench(counterHz: 1_000_000_000, reference: powerTimer)
  spinning.waits = false
  #expect(calibrate(&spinning, .exact(1_000_000_000)) == .failure(.notCorroborated))
  // With the count of reads stated, the reads themselves pass the time, for
  // a counter of any frequency in the same number of reads.
  var reads: [Int] = []
  for truth in [10_000_000 as UInt64, 1_000_000_000, 6_000_000_000] {
    var port = Bench(counterHz: truth, reference: powerTimer)
    port.waits = false
    let stated = CalibrationPolicy(maximumReads: 1_000_000)
    #expect(try calibrate(&port, .exact(truth), stated).get().evidence == .corroborated)
    var measuring = Bench(counterHz: truth, reference: powerTimer)
    measuring.waits = false
    #expect(off(try calibrate(&measuring, .none, stated).get().frequency, from: truth) <= 500)
    reads.append(measuring.referenceReads)
  }
  #expect(Set(reads).count == 1)

  // A reference that stops answering.
  var silent = Bench(counterHz: 1_000_000_000, reference: nil)
  #expect(
    calibrateCounter(report: .none, reference: powerTimer, hardware: &silent)
      == .failure(.referenceUnreadable))
}

@Test func aPolicyThatProvesNothingIsRefused() throws {
  var bench = Bench(counterHz: 1_000_000_000, reference: powerTimer)
  for policy in [
    CalibrationPolicy(minimumNS: 0), CalibrationPolicy(tolerancePPM: 1_000_000),
    CalibrationPolicy(windows: 0), CalibrationPolicy(nominalTolerancePPM: 1_000_000),
  ] {
    #expect(calibrate(&bench, .none, policy) == .failure(.policy))
  }
  // One comparison corroborates a report and cannot measure.
  #expect(try calibrate(&bench, .exact(1_000_000_000), CalibrationPolicy(windows: 1)).get().evidence == .corroborated)
  #expect(calibrate(&bench, .none, CalibrationPolicy(windows: 1)) == .failure(.notCorroborated))
}

@Test func aNarrowReferenceIsFollowedAcrossItsWraps() throws {
  // 24 bits of the power-management timer wrap every 4.7 s; a comparison of
  // 12 s crosses two wraps.
  var bench = Bench(counterHz: 2_000_000_000, reference: powerTimer)
  let found = try calibrate(&bench, .none, CalibrationPolicy(minimumNS: 12_000_000_000)).get()
  #expect(off(found.frequency, from: 2_000_000_000) <= 5)
}

@Test func referenceTimersAreDescribedFromWhatFirmwareAndTheTimerState() throws {
  // The power-management timer's width follows the fixed table's flag, and
  // either width follows the same real timer.
  let narrow = ReferenceTimerDescription.acpiPowerTimer(fixedFlags: 0xffff_feff)
  let wide = ReferenceTimerDescription.acpiPowerTimer(fixedFlags: 1 << 8)
  #expect(narrow.frequency == wide.frequency && narrow.bits < wide.bits)

  // An event timer's frequency is the inverse of the period it states.
  for period in [10_000_000 as UInt64, 69_841_279, 100_000_000, 1] {
    let timer = try #require(ReferenceTimerDescription.eventTimer(capabilities: period << 32))
    let product = timer.frequency.multipliedFullWidth(by: period)
    #expect(product.high == 0)
    let error = Int64(bitPattern: product.low) - 1_000_000_000_000_000
    #expect(error.magnitude <= period)
    #expect(timer.bits == 32)
    #expect(ReferenceTimerDescription.eventTimer(capabilities: period << 32 | 1 << 13)?.bits == 64)
  }
  #expect(ReferenceTimerDescription.eventTimer(capabilities: 1 << 13) == nil)
  #expect(ReferenceTimerDescription.eventTimer(capabilities: 100_000_001 << 32) == nil)
  #expect(ReferenceTimerDescription(frequency: 0, bits: 32) == nil)
  #expect(ReferenceTimerDescription(frequency: 1, bits: 0) == nil)
  #expect(ReferenceTimerDescription(frequency: 1, bits: 65) == nil)
}

@Test func anX64ProcessorsReportIsExactOnlyWhereItStatesTheCountersOwnFrequency() {
  // Intel SDM's example shape: a 24 MHz crystal and a ratio of 216/2.
  #expect(
    x64CounterFrequencyReport(ratio: (2, 216, 24_000_000), hypervisorKHz: 0, baseMHz: 2600)
      == .exact(2_592_000_000))
  // A ratio without the crystal's frequency states nothing exact.
  #expect(
    x64CounterFrequencyReport(ratio: (2, 216, 0), hypervisorKHz: 0, baseMHz: 2600)
      == .nominal(2_600_000_000))
  #expect(
    x64CounterFrequencyReport(ratio: (2, 216, 0), hypervisorKHz: 2_591_998, baseMHz: 2600)
      == .exact(2_591_998_000))
  #expect(x64CounterFrequencyReport(ratio: (0, 0, 0), hypervisorKHz: 0, baseMHz: 0) == .none)
  #expect(x64CounterFrequencyReport(ratio: (0, 5, 24_000_000), hypervisorKHz: 0, baseMHz: 0) == .none)
  // The largest values the registers hold do not overflow.
  if case .exact(let hz) = x64CounterFrequencyReport(
    ratio: (1, .max, .max), hypervisorKHz: 0, baseMHz: 0)
  {
    #expect(hz == UInt64(UInt32.max) * UInt64(UInt32.max))
  } else {
    Issue.record("not exact")
  }
}

private final class X64FrequencyCPUID {
  let maximumBasic: UInt32
  let leaf1ECX: UInt32
  let maximumHypervisor: UInt32
  var leaves: [UInt32] = []

  init(maximumBasic: UInt32, leaf1ECX: UInt32, maximumHypervisor: UInt32) {
    self.maximumBasic = maximumBasic
    self.leaf1ECX = leaf1ECX
    self.maximumHypervisor = maximumHypervisor
  }

  func leaf(_ leaf: UInt32) -> X64CpuidLeaf {
    leaves.append(leaf)
    switch leaf {
    case 0: return (maximumBasic, 0, 0, 0)
    case 1: return (0, 0, leaf1ECX, 0)
    case 0x15: return (2, 216, 24_000_000, 0)
    case 0x16: return (2_600, 0, 0, 0)
    case 0x4000_0000: return (maximumHypervisor, 0, 0, 0)
    case 0x4000_0010: return (2_591_998, 0, 0, 0)
    default: return (0, 0, 0, 0)
    }
  }
}

@Test func x64CPUIDFrequencyEvidenceReadsOnlyLeavesTheProcessorStates() {
  let bare = X64FrequencyCPUID(maximumBasic: 0x16, leaf1ECX: 0, maximumHypervisor: 0)
  #expect(x64CounterFrequencyReport(cpuid: bare.leaf) == .exact(2_592_000_000))
  #expect(!bare.leaves.contains(0x4000_0000))
  #expect(!bare.leaves.contains(0x4000_0010))

  let shortHypervisor = X64FrequencyCPUID(
    maximumBasic: 0x14, leaf1ECX: 1 << 31, maximumHypervisor: 0x4000_000f)
  #expect(x64CounterFrequencyReport(cpuid: shortHypervisor.leaf) == .none)
  #expect(!shortHypervisor.leaves.contains(0x15))
  #expect(!shortHypervisor.leaves.contains(0x16))
  #expect(!shortHypervisor.leaves.contains(0x4000_0010))

  let hypervisor = X64FrequencyCPUID(
    maximumBasic: 0x14, leaf1ECX: 1 << 31, maximumHypervisor: 0x4000_0010)
  #expect(x64CounterFrequencyReport(cpuid: hypervisor.leaf) == .exact(2_591_998_000))
  #expect(hypervisor.leaves.contains(0x4000_0010))
}

final class BootCalibrationPerformanceTests: XCTestCase {
  /// What a boot pays for its clock beyond the time it waits: the reads and
  /// the arithmetic of a measured calibration against the narrowest and
  /// slowest reference, the 24-bit power timer, over simulated time. The cost
  /// follows the policy's interval and windows, never the counter's frequency.
  func testMeasuredCalibrationBenchmark() {
    var reads = 0
    measure {
      for round in 0..<256 {
        var bench = Bench(counterHz: 2_000_000_000 + UInt64(round) * 7_919_003, reference: powerTimer)
        guard case .success = calibrate(&bench, .none) else {
          XCTFail("no clock")
          return
        }
        reads = max(reads, bench.referenceReads)
      }
    }
    // The fastest counter of the run read the reference no more than a
    // counter a hundred times slower does.
    var slow = Bench(counterHz: 20_000_000, reference: powerTimer)
    guard case .success = calibrate(&slow, .none) else { return XCTFail("no clock") }
    XCTAssertLessThanOrEqual(reads, slow.referenceReads)
  }

  /// CPUID frequency decoding is fixed boot evidence: the same small number
  /// of leaf reads whether one CPU or a large physical machine is admitted.
  /// Hidden scanning or allocation in the closure appears in this baseline.
  func testX64CPUIDFrequencyReportBenchmarkAtMachineScale() {
    func leaf(_ leaf: UInt32) -> X64CpuidLeaf {
      switch leaf {
      case 0: return (0x16, 0, 0, 0)
      case 0x15: return (2, 216, 24_000_000, 0)
      case 0x16: return (2_600, 0, 0, 0)
      default: return (0, 0, 0, 0)
      }
    }
    var exact = 0
    measure {
      exact = 0
      for _ in 0..<4_096 {
        if case .exact = x64CounterFrequencyReport(cpuid: leaf) { exact += 1 }
      }
    }
    XCTAssertEqual(exact, 4_096)
  }
}

/// Reads that each trap to a hypervisor take tens of microseconds, which
/// the shortest comparison cannot tell from a counter out of tolerance.
@Test func slowReadsStretchTheComparisonAndAContradictionDoesNot() throws {
  let truth: UInt64 = 2_900_000_000
  let slow: UInt64 = 60_000_000_000  // 60 µs a read
  for reference in [powerTimer, eventTimer] {
    var measuring = Bench(counterHz: truth, reference: reference)
    measuring.readCostFS = slow
    let found = try calibrate(&measuring, .none).get()
    #expect(off(found.frequency, from: truth) <= CalibrationPolicy().tolerancePPM)

    var stated = Bench(counterHz: truth, reference: reference)
    stated.readCostFS = slow
    #expect(try calibrate(&stated, .exact(truth)).get().evidence == .corroborated)

    // Without the stretch the same machine shows nothing.
    let short = CalibrationPolicy(maximumNS: 0)
    var unstretched = Bench(counterHz: truth, reference: reference)
    unstretched.readCostFS = slow
    #expect(calibrate(&unstretched, .none, short) == .failure(.notCorroborated))
    #expect(calibrate(&unstretched, .exact(truth), short) == .failure(.notCorroborated))

    // A report the reference contradicts is refused in the time the
    // shortest comparisons take, on slow reads and fast.
    for cost in [slow, 200_000_000] {
      var wrong = Bench(counterHz: truth, reference: reference)
      wrong.readCostFS = cost
      var plain = wrong
      #expect(calibrate(&wrong, .exact(truth + truth / 50)) == .failure(.notCorroborated))
      #expect(calibrate(&plain, .exact(truth + truth / 50), short) == .failure(.notCorroborated))
      #expect(wrong.femtoseconds == plain.femtoseconds)
    }
  }
}

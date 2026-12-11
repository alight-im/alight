import TarwinDevice
import TarwinDeviceKit
import XCTest

/// A root-port configuration machine with RW1C root status. Tests control
/// transaction completion, recurrence and reserved-bit corruption while all
/// other state is exact dword configuration memory.
private final class AerRootConfigMachine {
  var words = [UInt32](repeating: 0, count: 1_024)
  var reads: [UInt32] = []
  var writes: [(offset: UInt32, value: UInt32)] = []
  var droppedReads: Set<UInt32> = []
  var refusedWrites: Set<UInt32> = []
  var keepRootStatusBits = false
  var poisonRootStatusReadback = false

  func set32(_ offset: UInt32, _ value: UInt32) {
    words[Int(offset / 4)] = value
  }

  func read32(_ offset: UInt32) -> UInt32? {
    reads.append(offset)
    guard !droppedReads.contains(offset) else { return nil }
    return words[Int(offset / 4)]
  }

  func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    writes.append((offset, value))
    guard !refusedWrites.contains(offset) else { return false }
    if offset == 0x130 {
      if !keepRootStatusBits {
        words[Int(offset / 4)] &= ~value
      } else {
        // RW1C hardware still clears the exact captured bits. Recurrence is
        // modelled by setting them again immediately after the clear.
        words[Int(offset / 4)] &= ~value
        words[Int(offset / 4)] |= value & 0x7f
      }
      if poisonRootStatusReadback {
        words[Int(offset / 4)] |= 1 << 8
      }
    } else {
      words[Int(offset / 4)] = value
    }
    return true
  }
}

private struct AerRootAccess: PciAdvancedErrorConfigAccess {
  let machine: AerRootConfigMachine
  mutating func read32(_ offset: UInt32) -> UInt32? { machine.read32(offset) }
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    machine.write32(offset, value)
  }
}

private func rootReporter(
  _ machine: AerRootConfigMachine
) -> PciAdvancedErrorRootReporter<AerRootAccess> {
  PciAdvancedErrorRootReporter(
    access: AerRootAccess(machine: machine),
    capability: PciAdvancedErrorCapabilityFacts(
      offset: 0x100, rootErrorRegisters: true)!)!
}

private func rootService(
  _ machine: AerRootConfigMachine
) -> PciAdvancedErrorRootService<AerRootAccess> {
  PciAdvancedErrorRootService(
    reporter: rootReporter(machine))
}

final class PciAdvancedErrorRootReporterTests: XCTestCase {
  func testCommandValidationAndExactRegisterAccess() {
    XCTAssertEqual(PciAdvancedErrorRootCommand.validBits, 7)
    XCTAssertNil(PciAdvancedErrorRootCommand.validated(1 << 3))
    XCTAssertEqual(
      PciAdvancedErrorRootCommand.validated(7),
      PciAdvancedErrorRootCommand.all)

    let machine = AerRootConfigMachine()
    machine.set32(0x12c, 3)
    var reporter = rootReporter(machine)
    machine.reads.removeAll()
    switch reporter.readCommand() {
    case .success(let command):
      XCTAssertEqual(command, [.correctableReporting, .nonfatalReporting])
      XCTAssertEqual(machine.reads, [0x12c])
    case .failure(let failure):
      XCTFail("valid root command rejected: \(failure)")
    }

    machine.writes.removeAll()
    XCTAssertEqual(reporter.writeCommand(.all), .complete)
    XCTAssertEqual(machine.writes.map(\.offset), [0x12c])
    XCTAssertEqual(machine.writes.map(\.value), [7])
    XCTAssertEqual(machine.read32(0x12c)!, 7)
  }

  func testInvalidOrNoncompletingCommandWriteWritesNothingOrExactTransactionFailure() {
    let invalid = AerRootConfigMachine()
    var invalidReporter = rootReporter(invalid)
    invalid.writes.removeAll()
    XCTAssertEqual(
      invalidReporter.writeCommand(PciAdvancedErrorRootCommand(rawValue: 1 << 5)),
      .invalidCommand(rawValue: 1 << 5))
    XCTAssertTrue(invalid.writes.isEmpty)

    let refused = AerRootConfigMachine()
    refused.refusedWrites.insert(0x12c)
    var refusedReporter = rootReporter(refused)
    XCTAssertEqual(
      refusedReporter.writeCommand(.all), .transactionFault(offset: 0x12c))
  }

  func testMalformedCommandAndDroppedCommandReadFailExactly() {
    let malformed = AerRootConfigMachine()
    malformed.set32(0x12c, 1 << 4)
    var malformedReporter = rootReporter(malformed)
    if case .failure(let failure) = malformedReporter.readCommand() {
      XCTAssertEqual(failure, .malformedRegister(offset: 0x12c, rawValue: 1 << 4))
    } else { XCTFail("reserved root-command bit accepted") }

    let dropped = AerRootConfigMachine()
    dropped.droppedReads.insert(0x12c)
    var droppedReporter = rootReporter(dropped)
    if case .failure(let failure) = droppedReporter.readCommand() {
      XCTAssertEqual(failure, .readFailed(offset: 0x12c))
    } else { XCTFail("dropped root-command read produced a command") }
  }

  func testRootReporterRequiresTrustedRootEvidenceInsideConfigurationSpace() {
    XCTAssertNil(PciAdvancedErrorCapabilityFacts(offset: 0xfbc, rootErrorRegisters: true))
    XCTAssertNotNil(PciAdvancedErrorCapabilityFacts(offset: 0xfb8, rootErrorRegisters: true))
    let machine = AerRootConfigMachine()
    if case .some = PciAdvancedErrorRootReporter(
      access: AerRootAccess(machine: machine),
      capability: PciAdvancedErrorCapabilityFacts(offset: 0x100)!)
    {
      XCTFail("endpoint AER facts constructed a root reporter")
    }
  }

  func testDiscoveryCarriesTrustedRootErrorEvidenceIntoCapabilityFacts() {
    let machine = AerRootConfigMachine()
    machine.set32(0x100, 0x0001 | (1 << 16))
    guard case .success(let capabilities) = PciConfigWriteFilter.scanSecurityCapabilities(
      read: { offset, _ in machine.read32(offset) }, rootErrorRegisters: true)
    else { return XCTFail("root AER scan rejected") }
    switch PciAdvancedErrorConfigurationFacts.decode(
      capabilities: capabilities, read: machine.read32)
    {
    case .success(let facts):
      XCTAssertEqual(facts.capability?.rootErrorRegisters, true)
      if case .none = PciAdvancedErrorRootReporter(
        access: AerRootAccess(machine: machine), facts: facts)
      {
        XCTFail("root AER facts did not construct a root reporter")
      }
    case .failure(let rejection):
      XCTFail("root AER facts rejected: \(rejection)")
    }
  }

  func testSampleReadsStatusThenSourceAndSplitsExactEvidence() {
    let machine = AerRootConfigMachine()
    let status: UInt32 = 0x1f << 27 | 1 | 1 << 1 | 1 << 2 | 1 << 4 | 1 << 5 | 1 << 6
    machine.set32(0x130, status)
    machine.set32(0x134, 0x8201_0342)
    var reporter = rootReporter(machine)
    machine.reads.removeAll()

    guard case .success(let sampled) = reporter.sample(), let sample = sampled else {
      return XCTFail("routable root sample rejected")
    }
    XCTAssertEqual(machine.reads, [0x130, 0x134])
    XCTAssertEqual(sample.interruptMessageNumber, 0x1f)
    XCTAssertEqual(sample.correctable?.requesterID, 0x0342)
    XCTAssertEqual(sample.correctable?.multiple, true)
    XCTAssertEqual(sample.uncorrectable?.requesterID, 0x8201)
    XCTAssertEqual(sample.uncorrectable?.multiple, false)
    XCTAssertEqual(sample.uncorrectable?.firstFatal, true)
    XCTAssertEqual(sample.uncorrectable?.nonfatalMessagesReceived, true)
    XCTAssertEqual(sample.uncorrectable?.fatalMessagesReceived, true)
  }

  func testOnlyCorrectableAndOnlyUncorrectableHalvesDoNotInventTheOtherEvent() {
    let correctableOnly = AerRootConfigMachine()
    correctableOnly.set32(0x130, 1)
    correctableOnly.set32(0x134, 0xffff_1234)
    var correctableReporter = rootReporter(correctableOnly)
    guard case .success(let correctableSample) = correctableReporter.sample(),
      let correctable = correctableSample
    else { return XCTFail("correctable-only sample rejected") }
    XCTAssertEqual(correctable.correctable?.requesterID, 0x1234)
    XCTAssertNil(correctable.uncorrectable)

    let uncorrectableOnly = AerRootConfigMachine()
    uncorrectableOnly.set32(0x130, 1 << 2 | 1 << 3)
    uncorrectableOnly.set32(0x134, 0x2400_ffff)
    var uncorrectableReporter = rootReporter(uncorrectableOnly)
    guard case .success(let uncorrectableSample) = uncorrectableReporter.sample(),
      let uncorrectable = uncorrectableSample
    else { return XCTFail("uncorrectable-only sample rejected") }
    XCTAssertNil(uncorrectable.correctable)
    XCTAssertEqual(uncorrectable.uncorrectable?.requesterID, 0x2400)
    XCTAssertEqual(uncorrectable.uncorrectable?.multiple, true)
  }

  func testSpuriousInterruptIsEmptyAndMalformedStatusRejectsBeforeSourceRead() {
    let empty = AerRootConfigMachine()
    var emptyReporter = rootReporter(empty)
    guard case .success(let emptySample) = emptyReporter.sample() else {
      return XCTFail("empty root status failed")
    }
    XCTAssertNil(emptySample)
    XCTAssertEqual(empty.reads, [0x130, 0x134])

    let malformed = AerRootConfigMachine()
    malformed.set32(0x130, 1 << 9)
    malformed.reads.removeAll()
    var malformedReporter = rootReporter(malformed)
    if case .failure(let failure) = malformedReporter.sample() {
      XCTAssertEqual(failure, .malformedRegister(offset: 0x130, rawValue: 1 << 9))
    } else { XCTFail("reserved root-status bit sampled") }
    XCTAssertEqual(malformed.reads, [0x130])
  }

  func testDroppedStatusOrSourceReadCarriesExactOffset() {
    let droppedStatus = AerRootConfigMachine()
    droppedStatus.droppedReads.insert(0x130)
    var droppedStatusReporter = rootReporter(droppedStatus)
    if case .failure(let failure) = droppedStatusReporter.sample() {
      XCTAssertEqual(failure, .readFailed(offset: 0x130))
    } else { XCTFail("dropped root-status read sampled") }

    let droppedSource = AerRootConfigMachine()
    droppedSource.droppedReads.insert(0x134)
    var droppedSourceReporter = rootReporter(droppedSource)
    if case .failure(let failure) = droppedSourceReporter.sample() {
      XCTAssertEqual(failure, .readFailed(offset: 0x134))
    } else { XCTFail("dropped source read sampled") }
  }

  func testAcknowledgeWritesCapturedRW1CBitsOnlyAndLeavesNewerBits() {
    let machine = AerRootConfigMachine()
    let captured: UInt32 = 0x12 << 27 | 1 | 1 << 2 | 1 << 4
    machine.set32(0x130, captured)
    machine.set32(0x134, 0x2000_1000)
    var reporter = rootReporter(machine)
    guard case .success(let sampled) = reporter.sample(), let sample = sampled else {
      return XCTFail("sample rejected")
    }

    // Hardware latches another correctable error after the capture. That bit
    // is uncaptured by the sample being acknowledged and must survive for
    // the later interrupt sample even though it is the same bit position as
    // one of the new message bits.
    machine.set32(0x130, machine.read32(0x130)! | 1 << 3)
    machine.writes.removeAll()
    XCTAssertEqual(reporter.acknowledge(sample: sample), .complete)
    XCTAssertEqual(machine.writes.map(\.offset), [0x130])
    XCTAssertEqual(machine.writes.map(\.value), [captured & 0x7f])
    XCTAssertNotEqual(machine.writes[0].value, captured)
    XCTAssertEqual(machine.read32(0x130)! & 0x7f, 1 << 3)
    XCTAssertEqual(machine.read32(0x130)! & (0x1f << 27), 0x12 << 27)
  }

  func testUncertainAcknowledgementRetriesSameBitsAndMalformedReadbackIsExact() {
    let uncertain = AerRootConfigMachine()
    uncertain.set32(0x130, 1 << 2 | 1 << 5)
    uncertain.set32(0x134, 0x2000_1000)
    var uncertainReporter = rootReporter(uncertain)
    guard case .success(let sampled) = uncertainReporter.sample(), let sample = sampled else {
      return XCTFail("sample rejected")
    }
    uncertain.keepRootStatusBits = true
    XCTAssertEqual(uncertainReporter.acknowledge(sample: sample), .uncertain(offset: 0x130))
    uncertain.keepRootStatusBits = false
    XCTAssertEqual(uncertainReporter.acknowledge(sample: sample), .complete)
    XCTAssertEqual(
      uncertain.writes.filter { $0.offset == 0x130 }.map(\.value), [0x24, 0x24])

    let refused = AerRootConfigMachine()
    refused.refusedWrites.insert(0x130)
    var refusedReporter = rootReporter(refused)
    XCTAssertEqual(
      refusedReporter.acknowledge(sample: sample), .transactionFault(offset: 0x130))

    let poisoned = AerRootConfigMachine()
    poisoned.poisonRootStatusReadback = true
    var poisonedReporter = rootReporter(poisoned)
    XCTAssertEqual(
      poisonedReporter.acknowledge(sample: sample),
      .malformedStatus(offset: 0x130, rawValue: 1 << 8))
  }
}

final class PciAdvancedErrorRootServiceTests: XCTestCase {
  func testInterruptRoutesCorrectableBeforeUncorrectableAndAcknowledgesCapture() {
    let machine = AerRootConfigMachine()
    machine.set32(0x130, 1 | 1 << 1 | 1 << 2 | 1 << 6)
    machine.set32(0x134, 0x8123_0456)
    var service = rootService(machine)

    let batch = service.interrupt()
    XCTAssertEqual(batch.effects.count, 2)
    guard case .routeCorrectable(let correctable) = batch.effects[0] else {
      return XCTFail("correctable root evidence was not routed first")
    }
    XCTAssertEqual(correctable.requesterID, 0x0456)
    XCTAssertTrue(correctable.multiple)
    guard case .routeUncorrectable(let uncorrectable) = batch.effects[1] else {
      return XCTFail("uncorrectable root evidence was not routed second")
    }
    XCTAssertEqual(uncorrectable.requesterID, 0x8123)
    XCTAssertFalse(uncorrectable.multiple)
    XCTAssertFalse(uncorrectable.firstFatal)
    XCTAssertTrue(uncorrectable.fatalMessagesReceived)
    XCTAssertFalse(batch.acknowledgementPending)
    XCTAssertEqual(machine.writes.map(\.offset), [0x130])
    XCTAssertEqual(machine.writes.map(\.value), [0x47])
    XCTAssertEqual(machine.read32(0x130)! & 0x7f, 0)
  }

  func testCorrectableOnlyAndSpuriousInterruptsHaveExactEffects() {
    let correctable = AerRootConfigMachine()
    correctable.set32(0x130, 1)
    correctable.set32(0x134, 0xffff_0240)
    var correctableService = rootService(correctable)
    let correctableBatch = correctableService.interrupt()
    XCTAssertEqual(correctableBatch.effects.count, 1)
    guard case .routeCorrectable(let event) = correctableBatch.effects[0] else {
      return XCTFail("correctable-only interrupt produced no correctable route")
    }
    XCTAssertEqual(event.requesterID, 0x0240)

    let empty = AerRootConfigMachine()
    var emptyService = rootService(empty)
    empty.writes.removeAll()
    XCTAssertEqual(emptyService.interrupt(), .quiescent)
    XCTAssertTrue(empty.writes.isEmpty)
  }

  func testSeverityResidueWithoutAReceptionBitIsAcknowledgedWithoutInventingARoute() {
    let machine = AerRootConfigMachine()
    machine.set32(0x130, 1 << 5)
    machine.set32(0x134, 0xdead_beef)
    var service = rootService(machine)

    let batch = service.interrupt()
    XCTAssertTrue(batch.effects.isEmpty)
    XCTAssertFalse(batch.acknowledgementPending)
    XCTAssertEqual(machine.writes.map(\.offset), [0x130])
    XCTAssertEqual(machine.writes.map(\.value), [1 << 5])
    XCTAssertEqual(machine.read32(0x130)! & 0x7f, 0)
  }

  func testUncertainAcknowledgementDoesNotDuplicateRoutingWhenPolled() {
    let machine = AerRootConfigMachine()
    machine.set32(0x130, 1 << 2 | 1 << 5)
    machine.set32(0x134, 0x3000_0000)
    machine.keepRootStatusBits = true
    var service = rootService(machine)

    let first = service.interrupt()
    XCTAssertEqual(first.effects.count, 1)
    XCTAssertTrue(first.acknowledgementPending)
    machine.keepRootStatusBits = false
    XCTAssertEqual(service.poll(), .quiescent)
    XCTAssertEqual(machine.writes.filter { $0.offset == 0x130 }.map(\.value), [0x24, 0x24])
    XCTAssertFalse(service.acknowledgementPending)
  }

  func testMalformedSampleFailsOnceWithoutAcknowledgementOrRoute() {
    let machine = AerRootConfigMachine()
    machine.set32(0x130, 1 << 20)
    var service = rootService(machine)

    let batch = service.interrupt()
    XCTAssertEqual(
      batch.effects,
      [.serviceFailed(.malformedSampleRegister(offset: 0x130, rawValue: 1 << 20))])
    XCTAssertTrue(machine.writes.isEmpty)
    XCTAssertEqual(service.interrupt(), .quiescent)
  }

  func testAcknowledgementFaultFollowsRouteEffectsAndIsTerminal() {
    let machine = AerRootConfigMachine()
    machine.set32(0x130, 1)
    machine.set32(0x134, 0x0000_1234)
    machine.refusedWrites.insert(0x130)
    var service = rootService(machine)

    let batch = service.interrupt()
    XCTAssertEqual(batch.effects.count, 2)
    guard case .routeCorrectable = batch.effects[0] else {
      return XCTFail("valid root capture was lost behind acknowledgement failure")
    }
    XCTAssertEqual(
      batch.effects[1],
      .serviceFailed(.acknowledgementTransactionFault(offset: 0x130)))
    XCTAssertEqual(service.interrupt(), .quiescent)
  }

  func testServiceExposesExactCommandAccess() {
    let machine = AerRootConfigMachine()
    var service = rootService(machine)
    XCTAssertEqual(service.writeCommand(.all), .complete)
    XCTAssertEqual(machine.read32(0x12c)!, 7)
    switch service.readCommand() {
    case .success(let command): XCTAssertEqual(command, .all)
    case .failure(let failure): XCTFail("written root command rejected: \(failure)")
    }
    XCTAssertEqual(service.writeCommand([]), .complete)
    XCTAssertEqual(machine.read32(0x12c)!, 0)
  }

  func testRootServiceUsesFixedRegistersBesideUnrelatedConfigurationPopulation() {
    let machine = AerRootConfigMachine()
    for offset in stride(from: UInt32(0x200), through: 0xffc, by: 4) {
      machine.set32(offset, offset)
    }
    machine.set32(0x130, 1)
    machine.set32(0x134, 0x0000_0100)
    var service = rootService(machine)
    machine.reads.removeAll()
    machine.writes.removeAll()

    let batch = service.interrupt()
    XCTAssertEqual(batch.effects.count, 1)
    XCTAssertEqual(machine.reads, [0x130, 0x134, 0x130])
    XCTAssertEqual(machine.writes.map(\.offset), [0x130])
  }
}

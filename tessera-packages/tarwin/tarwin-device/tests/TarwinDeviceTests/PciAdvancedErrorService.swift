import TarwinDevice
import TarwinDeviceKit
import XCTest

/// A dword-indexed PCIe configuration function whose AER status registers
/// implement RW1C. The tests control transaction completion and recurrence;
/// all ordinary register state is exact little-endian configuration memory.
private final class AerConfigMachine {
  var words = [UInt32](repeating: 0, count: 1_024)
  var reads: [UInt32] = []
  var writes: [(offset: UInt32, value: UInt32)] = []
  var droppedReads: Set<UInt32> = []
  var refusedWrites: Set<UInt32> = []
  var keepUncorrectableBits = false
  var poisonUncorrectableReadback = false
  var keepEcrcEnableBits = false
  var poisonCapabilitiesReadback = false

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
    if offset == 0x104 || offset == 0x110 {
      if !(offset == 0x104 && keepUncorrectableBits) {
        words[Int(offset / 4)] &= ~value
      }
      if offset == 0x104 && poisonUncorrectableReadback {
        words[Int(offset / 4)] |= 1
      }
    } else if offset == 0x118 {
      let enables = PciAdvancedErrorCapabilities.ecrcEnableBits
      let old = words[Int(offset / 4)]
      words[Int(offset / 4)] = keepEcrcEnableBits ? (value & ~enables) | (old & enables) : value
      if poisonCapabilitiesReadback {
        words[Int(offset / 4)] |= 1 << 13
      }
    } else {
      words[Int(offset / 4)] = value
    }
    return true
  }

  func aer(next: UInt32 = 0, version: UInt32 = 1) {
    set32(0x100, 0x0001 | (version << 16) | (next << 20))
  }
}

private struct AerAccess: PciAdvancedErrorConfigAccess {
  let machine: AerConfigMachine
  mutating func read32(_ offset: UInt32) -> UInt32? { machine.read32(offset) }
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    machine.write32(offset, value)
  }
}

private func aerFacts() -> PciAdvancedErrorConfigurationFacts {
  PciAdvancedErrorConfigurationFacts(
    capability: PciAdvancedErrorCapabilityFacts(offset: 0x100)!)
}

private func makeReporter(
  _ machine: AerConfigMachine
) -> PciAdvancedErrorReporter<AerAccess> {
  PciAdvancedErrorReporter(access: AerAccess(machine: machine), facts: aerFacts())!
}

private func aerSample(
  correctableStatus: UInt32 = 0,
  correctableMask: UInt32 = 0,
  uncorrectableStatus: UInt32 = 0,
  uncorrectableMask: UInt32 = 0,
  uncorrectableSeverity: UInt32 = 0
) -> PciAdvancedErrorSample {
  PciAdvancedErrorSample(
    correctableStatus: correctableStatus,
    correctableMask: correctableMask,
    uncorrectableStatus: uncorrectableStatus,
    uncorrectableMask: uncorrectableMask,
    uncorrectableSeverity: uncorrectableSeverity)!
}

final class PciAdvancedErrorServiceTests: XCTestCase {
  func testDiscoveryFindsExactCapabilityAndEmptyEvidence() {
    let machine = AerConfigMachine()
    machine.aer()
    switch PciAdvancedErrorConfigurationFacts.discover(read: machine.read32) {
    case .success(let facts):
      XCTAssertEqual(facts.capability?.offset, 0x100)
      XCTAssertEqual(facts.capability?.uncorrectableStatusOffset, 0x104)
      XCTAssertEqual(facts.capability?.correctableMaskOffset, 0x114)
    case .failure(let rejection):
      XCTFail("valid AER capability rejected: \(rejection)")
    }

    let empty = AerConfigMachine()
    switch PciAdvancedErrorConfigurationFacts.discover(read: empty.read32) {
    case .success(let facts): XCTAssertNil(facts.capability)
    case .failure(let rejection): XCTFail("empty extended space rejected: \(rejection)")
    }
  }

  func testDiscoveryRejectsDuplicatesMalformedVersionAndReservedBits() {
    let wrongVersion = AerConfigMachine()
    wrongVersion.aer(version: 2)
    if case .failure(let rejection) = PciAdvancedErrorConfigurationFacts.discover(
      read: wrongVersion.read32)
    {
      XCTAssertEqual(rejection, .malformedAdvancedErrorCapability)
    } else { XCTFail("version-two AER evidence accepted") }

    let reserved = AerConfigMachine()
    reserved.aer()
    reserved.set32(0x114, 1 << 2)
    if case .failure(let rejection) = PciAdvancedErrorConfigurationFacts.discover(
      read: reserved.read32)
    {
      XCTAssertEqual(rejection, .malformedAdvancedErrorCapability)
    } else { XCTFail("reserved correctable-mask bit accepted") }

    let duplicate = AerConfigMachine()
    duplicate.aer(next: 0x200)
    duplicate.set32(0x200, 0x0001 | (1 << 16))
    if case .failure(let rejection) = PciAdvancedErrorConfigurationFacts.discover(
      read: duplicate.read32)
    {
      XCTAssertEqual(rejection, .duplicateCapabilities)
    } else { XCTFail("duplicate AER capabilities accepted") }

    let overlapping = AerConfigMachine()
    overlapping.aer(next: 0x200)
    overlapping.set32(0x200, 0x000b | (1 << 16) | (0x110 << 20))
    overlapping.set32(0x110, 0x000f | (1 << 16))
    if case .failure(let rejection) = PciAdvancedErrorConfigurationFacts.discover(
      read: overlapping.read32)
    {
      XCTAssertEqual(rejection, .malformedExtendedCapabilityList)
    } else { XCTFail("capability inside the AER register block accepted") }

    let backwardOverlap = AerConfigMachine()
    backwardOverlap.set32(0x100, 0x000b | (1 << 16) | (0x110 << 20))
    backwardOverlap.set32(0x110, 0x000b | (1 << 16) | (0x104 << 20))
    backwardOverlap.set32(0x104, 0x0001 | (1 << 16))
    if case .failure(let rejection) = PciAdvancedErrorConfigurationFacts.discover(
      read: backwardOverlap.read32)
    {
      XCTAssertEqual(rejection, .malformedExtendedCapabilityList)
    } else { XCTFail("AER overlapping an earlier capability header accepted") }
  }

  func testSampleReadsArchitecturalRegistersAndFeedsPolicy() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x104, PciUncorrectableErrors.completionTimeout.rawValue)
    machine.set32(0x110, PciCorrectableErrors.badTlp.rawValue)
    var reporter = makeReporter(machine)
    machine.reads.removeAll()

    guard case .success(let sample) = reporter.sample() else {
      return XCTFail("valid sample rejected")
    }
    XCTAssertEqual(machine.reads, [0x104, 0x108, 0x10c, 0x110, 0x114, 0x118])
    XCTAssertEqual(sample.uncorrectableStatus, .completionTimeout)
    XCTAssertEqual(sample.correctableStatus, .badTlp)
    let actions = pciAdvancedErrorActions(sample: sample)
    XCTAssertEqual(actions.count, 2)
    XCTAssertEqual(actions[1], .requestDriverRecovery)
  }

  func testAcknowledgeWritesExactlyCapturedRW1CBitsIncludingMaskedStatus() {
    let machine = AerConfigMachine()
    machine.aer()
    var reporter = makeReporter(machine)
    let bit = PciUncorrectableErrors.unsupportedRequest.rawValue
    let correctable = PciCorrectableErrors.replayTimerTimeout.rawValue
    let sample = aerSample(
      correctableStatus: correctable,
      correctableMask: correctable,
      uncorrectableStatus: bit,
      uncorrectableMask: bit)
    XCTAssertTrue(pciAdvancedErrorActions(sample: sample).isEmpty)

    machine.set32(0x104, bit)
    machine.set32(0x110, correctable)
    machine.writes.removeAll()
    XCTAssertEqual(reporter.acknowledge(sample: sample), .complete)
    XCTAssertEqual(machine.writes.map(\.offset), [0x104, 0x110])
    XCTAssertEqual(machine.writes.map(\.value), [bit, correctable])
    XCTAssertNotEqual(machine.writes[0].value, 0xffff_ffff)
    XCTAssertEqual(machine.read32(0x104)!, 0)
    XCTAssertEqual(machine.read32(0x110)!, 0)
  }

  func testZeroStatusHalfWritesNothingAndUncapturedBitsAreNotWritten() {
    let machine = AerConfigMachine()
    machine.aer()
    var reporter = makeReporter(machine)
    let bit = PciUncorrectableErrors.ecrc.rawValue
    machine.set32(0x104, bit | PciUncorrectableErrors.internalError.rawValue)
    let sample = aerSample(uncorrectableStatus: bit)

    XCTAssertEqual(reporter.acknowledge(sample: sample), .complete)
    XCTAssertEqual(machine.writes.map(\.offset), [0x104])
    XCTAssertEqual(machine.writes.map(\.value), [bit])
    XCTAssertEqual(machine.read32(0x104)!, PciUncorrectableErrors.internalError.rawValue)
    XCTAssertFalse(machine.writes.contains { $0.offset == 0x110 })
  }

  func testUncertainAcknowledgementRetriesTheSameIdempotentWrite() {
    let machine = AerConfigMachine()
    machine.aer()
    var reporter = makeReporter(machine)
    let bit = PciUncorrectableErrors.dataLinkProtocol.rawValue
    machine.set32(0x104, bit)
    machine.keepUncorrectableBits = true
    let sample = aerSample(uncorrectableStatus: bit)

    XCTAssertEqual(reporter.acknowledge(sample: sample), .uncertain(offset: 0x104))
    machine.keepUncorrectableBits = false
    XCTAssertEqual(reporter.acknowledge(sample: sample), .complete)
    XCTAssertEqual(machine.writes.filter { $0.offset == 0x104 }.map(\.value), [bit, bit])
  }

  func testReadAndRegisterFailuresCarryExactOwnership() {
    let dropped = AerConfigMachine()
    dropped.aer()
    dropped.droppedReads.insert(0x10c)
    var droppedReporter = makeReporter(dropped)
    if case .failure(let failure) = droppedReporter.sample() {
      XCTAssertEqual(failure, .readFailed(offset: 0x10c))
    } else { XCTFail("dropped severity read sampled") }

    let malformed = AerConfigMachine()
    malformed.aer()
    malformed.set32(0x110, 1 << 1)
    var malformedReporter = makeReporter(malformed)
    if case .failure(let failure) = malformedReporter.sample() {
      XCTAssertEqual(failure, .malformedRegister(offset: 0x110, rawValue: 1 << 1))
    } else { XCTFail("reserved correctable status sampled") }
  }

  func testAcknowledgementTransactionAndMalformedReadbackAreExact() {
    let refusing = AerConfigMachine()
    refusing.aer()
    var refusingReporter = makeReporter(refusing)
    let bit = PciUncorrectableErrors.completionTimeout.rawValue
    let correctable = PciCorrectableErrors.badDllp.rawValue
    let sample = aerSample(
      correctableStatus: correctable, uncorrectableStatus: bit)
    refusing.refusedWrites.insert(0x104)
    XCTAssertEqual(
      refusingReporter.acknowledge(sample: sample), .transactionFault(offset: 0x104))
    // A fault in one half does not abandon the independent correctable half;
    // both writes are idempotent and bounded to the original sample.
    XCTAssertEqual(refusing.writes.map(\.offset), [0x104, 0x110])

    let poisoned = AerConfigMachine()
    poisoned.aer()
    var poisonedReporter = makeReporter(poisoned)
    poisoned.poisonUncorrectableReadback = true
    XCTAssertEqual(
      poisonedReporter.acknowledge(sample: aerSample(uncorrectableStatus: bit)),
      .malformedStatus(offset: 0x104, rawValue: 1))
  }

  func testCapabilitiesValidationAndExactEcrcPolicyArithmetic() {
    let capable = PciAdvancedErrorCapabilities(
      rawValue: 14 | PciAdvancedErrorCapabilities.ecrcGenerationCapableBit
        | PciAdvancedErrorCapabilities.ecrcCheckCapableBit
        | PciAdvancedErrorCapabilities.completionTimeoutLogCapableBit)
    XCTAssertNotNil(capable)
    XCTAssertEqual(capable?.firstErrorPointer, 14)
    XCTAssertEqual(
      capable?.ecrcEnableBits(for: .enableSupported),
      PciAdvancedErrorCapabilities.ecrcEnableBits)
    XCTAssertEqual(capable?.ecrcEnableBits(for: .disable), 0)
    XCTAssertNotNil(
      PciAdvancedErrorCapabilities(
        rawValue: PciAdvancedErrorCapabilities.tlpLoggedInFlitModeBit
          | PciAdvancedErrorCapabilities.loggedTlpSizeMask))
    XCTAssertNil(PciAdvancedErrorCapabilities(rawValue: 1 << 13))
    XCTAssertNil(
      PciAdvancedErrorCapabilities(
        rawValue: PciAdvancedErrorCapabilities.ecrcGenerationEnableBit))
    XCTAssertNotNil(
      PciAdvancedErrorCapabilities(
        rawValue: PciAdvancedErrorCapabilities.multipleHeaderRecordingCapableBit
          | PciAdvancedErrorCapabilities.multipleHeaderRecordingEnableBit))
    XCTAssertNil(
      PciAdvancedErrorCapabilities(
        rawValue: PciAdvancedErrorCapabilities.multipleHeaderRecordingEnableBit))

    let validControl = PciAdvancedErrorCapabilities(rawValue: 0)!
    let log = PciAdvancedErrorTlpLog(word0: 1, word1: 2, word2: 3, word3: 4)
    XCTAssertNil(
      PciAdvancedErrorSample(
        correctableStatus: 0, correctableMask: 0,
        uncorrectableStatus: PciUncorrectableErrors.internalError.rawValue,
        uncorrectableMask: 0, uncorrectableSeverity: 0,
        capabilities: validControl, tlpLog: log))
  }

  func testDiscoveryRejectsMalformedCapabilitiesAndControl() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x118, 1 << 13)
    if case .failure(let rejection) = PciAdvancedErrorConfigurationFacts.discover(
      read: machine.read32)
    {
      XCTAssertEqual(rejection, .malformedAdvancedErrorCapability)
    } else { XCTFail("reserved capabilities/control bit accepted at discovery") }
  }

  func testSampleCapturesFirstErrorHeaderLogBeforeAcknowledgement() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x104, PciUncorrectableErrors.unsupportedRequest.rawValue)
    machine.set32(0x118, 20)
    machine.set32(0x11c, 0x4000_0001)
    machine.set32(0x120, 0x8000_0002)
    machine.set32(0x124, 0x0000_4003)
    machine.set32(0x128, 0xcafe_babe)
    var reporter = makeReporter(machine)
    machine.reads.removeAll()

    guard case .success(let sample) = reporter.sample() else {
      return XCTFail("logged unsupported-request sample rejected")
    }
    XCTAssertEqual(
      machine.reads,
      [0x104, 0x108, 0x10c, 0x110, 0x114, 0x118, 0x11c, 0x120, 0x124, 0x128])
    XCTAssertEqual(sample.firstError, .unsupportedRequest)
    XCTAssertEqual(
      sample.tlpLog,
      PciAdvancedErrorTlpLog(
        word0: 0x4000_0001, word1: 0x8000_0002,
        word2: 0x0000_4003, word3: 0xcafe_babe))
  }

  func testNonloggingAndConditionalCompletionTimeoutLogReadsStopAtCapabilities() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x104, PciUncorrectableErrors.internalError.rawValue)
    var reporter = makeReporter(machine)
    machine.reads.removeAll()
    guard case .success(let sample) = reporter.sample() else {
      return XCTFail("non-logging internal-error sample rejected")
    }
    XCTAssertEqual(machine.reads, [0x104, 0x108, 0x10c, 0x110, 0x114, 0x118])
    XCTAssertNil(sample.tlpLog)

    let timeout = AerConfigMachine()
    timeout.aer()
    timeout.set32(0x104, PciUncorrectableErrors.completionTimeout.rawValue)
    var timeoutReporter = makeReporter(timeout)
    guard case .success(let timeoutSample) = timeoutReporter.sample() else {
      return XCTFail("completion-timeout sample without log capability rejected")
    }
    XCTAssertNil(timeoutSample.tlpLog)
  }

  func testCompletionTimeoutLogCapabilityCausesExactLogCapture() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x104, PciUncorrectableErrors.completionTimeout.rawValue)
    machine.set32(
      0x118, 14 | PciAdvancedErrorCapabilities.completionTimeoutLogCapableBit)
    machine.set32(0x11c, 0x1111_2222)
    var reporter = makeReporter(machine)

    guard case .success(let sample) = reporter.sample() else {
      return XCTFail("capable completion-timeout log sample rejected")
    }
    XCTAssertEqual(sample.firstError, .completionTimeout)
    XCTAssertEqual(sample.tlpLog?.word0, 0x1111_2222)
    XCTAssertEqual(
      machine.reads,
      [0x104, 0x108, 0x10c, 0x110, 0x114, 0x118, 0x11c, 0x120, 0x124, 0x128])
  }

  func testDroppedCapabilitiesOrHeaderLogReadCarriesExactOffset() {
    let droppedCapabilities = AerConfigMachine()
    droppedCapabilities.aer()
    droppedCapabilities.droppedReads.insert(0x118)
    var capabilitiesReporter = makeReporter(droppedCapabilities)
    if case .failure(let failure) = capabilitiesReporter.sample() {
      XCTAssertEqual(failure, .readFailed(offset: 0x118))
    } else { XCTFail("dropped capabilities read sampled") }

    let droppedLog = AerConfigMachine()
    droppedLog.aer()
    droppedLog.set32(0x104, PciUncorrectableErrors.ecrc.rawValue)
    droppedLog.droppedReads.insert(0x124)
    var logReporter = makeReporter(droppedLog)
    if case .failure(let failure) = logReporter.sample() {
      XCTAssertEqual(failure, .readFailed(offset: 0x124))
    } else { XCTFail("dropped header-log read sampled") }
  }

  func testSampleCapturesTlpPrefixLogOnlyWhenPresenceBitValidatesIt() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x104, PciUncorrectableErrors.unsupportedRequest.rawValue)
    machine.set32(0x118, 20 | PciAdvancedErrorCapabilities.tlpPrefixLogPresentBit)
    machine.set32(0x11c, 0x4000_0001)
    machine.set32(0x138, 0x0a0b_0c0d)
    machine.set32(0x13c, 0x1a1b_1c1d)
    machine.set32(0x140, 0x2a2b_2c2d)
    machine.set32(0x144, 0x3a3b_3c3d)
    var reporter = makeReporter(machine)
    machine.reads.removeAll()

    guard case .success(let sample) = reporter.sample() else {
      return XCTFail("logged prefixed unsupported-request sample rejected")
    }
    XCTAssertEqual(
      machine.reads,
      [0x104, 0x108, 0x10c, 0x110, 0x114, 0x118, 0x11c, 0x120, 0x124, 0x128,
        0x138, 0x13c, 0x140, 0x144])
    XCTAssertEqual(
      sample.tlpPrefixLog,
      PciAdvancedErrorTlpPrefixLog(
        word0: 0x0a0b_0c0d, word1: 0x1a1b_1c1d,
        word2: 0x2a2b_2c2d, word3: 0x3a3b_3c3d))

    let unprefixed = AerConfigMachine()
    unprefixed.aer()
    unprefixed.set32(0x104, PciUncorrectableErrors.unsupportedRequest.rawValue)
    unprefixed.set32(0x118, 20)
    unprefixed.set32(0x138, 0xdead_beef)
    var unprefixedReporter = makeReporter(unprefixed)
    unprefixed.reads.removeAll()
    guard case .success(let unprefixedSample) = unprefixedReporter.sample() else {
      return XCTFail("unprefixed logged sample rejected")
    }
    XCTAssertEqual(
      unprefixed.reads,
      [0x104, 0x108, 0x10c, 0x110, 0x114, 0x118, 0x11c, 0x120, 0x124, 0x128])
    XCTAssertNil(unprefixedSample.tlpPrefixLog)
  }

  func testDroppedTlpPrefixLogReadCarriesExactOffset() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x104, PciUncorrectableErrors.ecrc.rawValue)
    machine.set32(0x118, PciAdvancedErrorCapabilities.tlpPrefixLogPresentBit)
    machine.droppedReads.insert(0x140)
    var reporter = makeReporter(machine)
    if case .failure(let failure) = reporter.sample() {
      XCTAssertEqual(failure, .readFailed(offset: 0x140))
    } else { XCTFail("dropped prefix-log read sampled") }
  }

  func testSampleValidationRequiresExactPrefixEvidence() {
    let prefixedControl = PciAdvancedErrorCapabilities(
      rawValue: PciAdvancedErrorCapabilities.tlpPrefixLogPresentBit)!
    let plainControl = PciAdvancedErrorCapabilities(rawValue: 0)!
    let log = PciAdvancedErrorTlpLog(word0: 1, word1: 2, word2: 3, word3: 4)
    let prefix = PciAdvancedErrorTlpPrefixLog(word0: 5, word1: 6, word2: 7, word3: 8)
    let status = PciUncorrectableErrors.unsupportedRequest.rawValue

    XCTAssertNotNil(
      PciAdvancedErrorSample(
        correctableStatus: 0, correctableMask: 0,
        uncorrectableStatus: status,
        uncorrectableMask: 0, uncorrectableSeverity: 0,
        capabilities: prefixedControl, tlpLog: log, tlpPrefixLog: prefix))
    // A prefix without its first-error TLP record, or beside a capabilities
    // dword whose dynamic presence bit is clear, is evidence corruption
    // rather than a logged TLP prefix.
    XCTAssertNil(
      PciAdvancedErrorSample(
        correctableStatus: 0, correctableMask: 0,
        uncorrectableStatus: status,
        uncorrectableMask: 0, uncorrectableSeverity: 0,
        capabilities: prefixedControl, tlpPrefixLog: prefix))
    XCTAssertNil(
      PciAdvancedErrorSample(
        correctableStatus: 0, correctableMask: 0,
        uncorrectableStatus: status,
        uncorrectableMask: 0, uncorrectableSeverity: 0,
        capabilities: plainControl, tlpLog: log, tlpPrefixLog: prefix))
    XCTAssertNil(
      PciAdvancedErrorSample(
        correctableStatus: 0, correctableMask: 0,
        uncorrectableStatus: status,
        uncorrectableMask: 0, uncorrectableSeverity: 0,
        tlpLog: log, tlpPrefixLog: prefix))
  }

  func testEcrcEnableSupportedWritesOnlyChangedEnableBits() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(
      0x118,
      PciAdvancedErrorCapabilities.ecrcGenerationCapableBit
        | PciAdvancedErrorCapabilities.ecrcCheckCapableBit)
    var reporter = makeReporter(machine)
    machine.writes.removeAll()

    XCTAssertEqual(reporter.applyEcrcPolicy(.enableSupported), .complete)
    XCTAssertEqual(machine.writes.map(\.offset), [0x118])
    XCTAssertEqual(
      machine.writes.map(\.value),
      [PciAdvancedErrorCapabilities.ecrcGenerationCapableBit
        | PciAdvancedErrorCapabilities.ecrcCheckCapableBit
        | PciAdvancedErrorCapabilities.ecrcEnableBits])

    machine.writes.removeAll()
    XCTAssertEqual(reporter.applyEcrcPolicy(.disable), .complete)
    XCTAssertEqual(
      machine.writes.map(\.value),
      [PciAdvancedErrorCapabilities.ecrcGenerationCapableBit
        | PciAdvancedErrorCapabilities.ecrcCheckCapableBit])
  }

  func testEcrcPolicyIsSupportedOnlyAndIdempotentWhenAlreadyExact() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x118, PciAdvancedErrorCapabilities.ecrcCheckCapableBit)
    var reporter = makeReporter(machine)

    XCTAssertEqual(reporter.applyEcrcPolicy(.enableSupported), .complete)
    XCTAssertEqual(
      machine.read32(0x118)!,
      PciAdvancedErrorCapabilities.ecrcCheckCapableBit
        | PciAdvancedErrorCapabilities.ecrcCheckEnableBit)

    machine.writes.removeAll()
    XCTAssertEqual(reporter.applyEcrcPolicy(.enableSupported), .complete)
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testEcrcWriteFailureMalformedReadbackAndUncertainEnableAreExact() {
    let refused = AerConfigMachine()
    refused.aer()
    refused.set32(0x118, PciAdvancedErrorCapabilities.ecrcGenerationCapableBit)
    refused.refusedWrites.insert(0x118)
    var refusedReporter = makeReporter(refused)
    XCTAssertEqual(
      refusedReporter.applyEcrcPolicy(.enableSupported), .transactionFault(offset: 0x118))

    let uncertain = AerConfigMachine()
    uncertain.aer()
    uncertain.set32(0x118, PciAdvancedErrorCapabilities.ecrcGenerationCapableBit)
    uncertain.keepEcrcEnableBits = true
    var uncertainReporter = makeReporter(uncertain)
    XCTAssertEqual(
      uncertainReporter.applyEcrcPolicy(.enableSupported), .uncertain(offset: 0x118))

    let poisoned = AerConfigMachine()
    poisoned.aer()
    poisoned.set32(0x118, PciAdvancedErrorCapabilities.ecrcGenerationCapableBit)
    poisoned.poisonCapabilitiesReadback = true
    var poisonedReporter = makeReporter(poisoned)
    XCTAssertEqual(
      poisonedReporter.applyEcrcPolicy(.enableSupported),
      .malformedControl(offset: 0x118, rawValue: 0x2060))
  }
}

private func makeService(
  _ machine: AerConfigMachine
) -> PciAdvancedErrorService<AerAccess> {
  PciAdvancedErrorService(access: AerAccess(machine: machine), facts: aerFacts())!
}

final class PciAdvancedErrorServiceCompositionTests: XCTestCase {
  func testInterruptDeliversExactNonfatalEventBeforeRecoveryAndAcknowledgesSample() {
    let machine = AerConfigMachine()
    machine.aer()
    let timeout = PciUncorrectableErrors.completionTimeout.rawValue
    let correctable = PciCorrectableErrors.badTlp.rawValue
    machine.set32(0x104, timeout)
    machine.set32(0x110, correctable)
    var service = makeService(machine)

    let batch = service.interrupt()
    XCTAssertEqual(batch.effects.count, 2)
    guard case .deliverEvent(let event) = batch.effects[0] else {
      return XCTFail("the exact error event was not delivered first")
    }
    XCTAssertEqual(event.correctable, .badTlp)
    XCTAssertEqual(event.nonfatalUncorrectable, .completionTimeout)
    XCTAssertTrue(event.fatalUncorrectable.isEmpty)
    XCTAssertEqual(batch.effects[1], .requestDriverRecovery)
    XCTAssertFalse(batch.acknowledgementPending)
    XCTAssertEqual(machine.writes.map(\.offset), [0x104, 0x110])
    XCTAssertEqual(machine.writes.map(\.value), [timeout, correctable])
    XCTAssertEqual(machine.read32(0x104)!, 0)
    XCTAssertEqual(machine.read32(0x110)!, 0)
  }

  func testCorrectableOnlyEventIsDeliveredWithoutRecoveryOrRestart() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x110, PciCorrectableErrors.replayTimerTimeout.rawValue)
    var service = makeService(machine)

    let batch = service.interrupt()
    XCTAssertEqual(batch.effects.count, 1)
    guard case .deliverEvent(let event) = batch.effects[0] else {
      return XCTFail("correctable status did not produce its informational event")
    }
    XCTAssertEqual(event.correctable, .replayTimerTimeout)
    XCTAssertTrue(event.nonfatalUncorrectable.isEmpty)
    XCTAssertTrue(event.fatalUncorrectable.isEmpty)
  }

  func testEmptyStatusIsQuiescentAndWritesNoAcknowledgement() {
    let machine = AerConfigMachine()
    machine.aer()
    var service = makeService(machine)
    machine.writes.removeAll()

    XCTAssertEqual(service.interrupt(), .quiescent)
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testFatalSeverityDeliversEventThenRestartWithoutRecovery() {
    let machine = AerConfigMachine()
    machine.aer()
    let fatalBit = PciUncorrectableErrors.dataLinkProtocol.rawValue
    let nonfatalBit = PciUncorrectableErrors.unexpectedCompletion.rawValue
    machine.set32(0x104, fatalBit | nonfatalBit)
    machine.set32(0x10c, fatalBit)
    var service = makeService(machine)

    let batch = service.interrupt()
    XCTAssertEqual(batch.effects.count, 2)
    guard case .deliverEvent(let event) = batch.effects[0] else {
      return XCTFail("fatal sample did not deliver its exact event first")
    }
    XCTAssertEqual(event.fatalUncorrectable, .dataLinkProtocol)
    XCTAssertEqual(event.nonfatalUncorrectable, .unexpectedCompletion)
    XCTAssertEqual(batch.effects[1], .restartDriver)
    XCTAssertFalse(batch.effects.contains(.requestDriverRecovery))
  }

  func testFirstErrorAndTlpLogTravelWithTheExactDriverEvent() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x104, PciUncorrectableErrors.unsupportedRequest.rawValue)
    machine.set32(0x118, 20)
    machine.set32(0x11c, 0x4000_0001)
    machine.set32(0x120, 0x8000_0002)
    machine.set32(0x124, 0x0000_4003)
    machine.set32(0x128, 0xcafe_babe)
    var service = makeService(machine)

    let batch = service.interrupt()
    XCTAssertEqual(batch.effects.count, 2)
    guard case .deliverEvent(let event) = batch.effects[0] else {
      return XCTFail("logged unsupported request did not deliver its exact event")
    }
    XCTAssertEqual(event.nonfatalUncorrectable, .unsupportedRequest)
    XCTAssertEqual(event.firstError, .unsupportedRequest)
    XCTAssertEqual(
      event.tlpLog,
      PciAdvancedErrorTlpLog(
        word0: 0x4000_0001, word1: 0x8000_0002,
        word2: 0x0000_4003, word3: 0xcafe_babe))
    XCTAssertEqual(batch.effects[1], .requestDriverRecovery)
  }

  func testTlpPrefixLogTravelsWithTheExactDriverEvent() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x104, PciUncorrectableErrors.unsupportedRequest.rawValue)
    machine.set32(0x118, 20 | PciAdvancedErrorCapabilities.tlpPrefixLogPresentBit)
    machine.set32(0x11c, 0x4000_0001)
    machine.set32(0x138, 0x0a0b_0c0d)
    machine.set32(0x13c, 0x1a1b_1c1d)
    machine.set32(0x140, 0x2a2b_2c2d)
    machine.set32(0x144, 0x3a3b_3c3d)
    var service = makeService(machine)

    let batch = service.interrupt()
    XCTAssertEqual(batch.effects.count, 2)
    guard case .deliverEvent(let event) = batch.effects[0] else {
      return XCTFail("prefixed unsupported request did not deliver its exact event")
    }
    XCTAssertEqual(event.firstError, .unsupportedRequest)
    XCTAssertEqual(event.tlpLog?.word0, 0x4000_0001)
    XCTAssertEqual(
      event.tlpPrefixLog,
      PciAdvancedErrorTlpPrefixLog(
        word0: 0x0a0b_0c0d, word1: 0x1a1b_1c1d,
        word2: 0x2a2b_2c2d, word3: 0x3a3b_3c3d))
    // Acknowledgement still writes only the captured status bits: prefix
    // evidence is copied, never cleared by the error owner.
    XCTAssertEqual(
      machine.writes.map(\.offset),
      [0x104])
  }

  func testServiceExposesExactEcrcPolicyControl() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x118, PciAdvancedErrorCapabilities.ecrcGenerationCapableBit)
    var service = makeService(machine)

    XCTAssertEqual(service.applyEcrcPolicy(.enableSupported), .complete)
    XCTAssertEqual(
      machine.writes.map(\.value),
      [PciAdvancedErrorCapabilities.ecrcGenerationCapableBit
        | PciAdvancedErrorCapabilities.ecrcGenerationEnableBit])
  }

  func testMaskedStatusIsAcknowledgedWithoutDriverEvidence() {
    let machine = AerConfigMachine()
    machine.aer()
    let bit = PciUncorrectableErrors.ecrc.rawValue
    let correctable = PciCorrectableErrors.replayTimerTimeout.rawValue
    machine.set32(0x104, bit)
    machine.set32(0x108, bit)
    machine.set32(0x110, correctable)
    machine.set32(0x114, correctable)
    var service = makeService(machine)

    let batch = service.interrupt()
    XCTAssertEqual(batch, .quiescent)
    XCTAssertEqual(machine.writes.map(\.offset), [0x104, 0x110])
    XCTAssertEqual(machine.read32(0x104)!, 0)
    XCTAssertEqual(machine.read32(0x110)!, 0)
  }

  func testUncertainAcknowledgementDoesNotDuplicateEventWhenRetried() {
    let machine = AerConfigMachine()
    machine.aer()
    let bit = PciUncorrectableErrors.completionTimeout.rawValue
    machine.set32(0x104, bit)
    machine.keepUncorrectableBits = true
    var service = makeService(machine)

    let first = service.interrupt()
    XCTAssertEqual(first.effects.count, 2)
    XCTAssertTrue(first.acknowledgementPending)
    machine.keepUncorrectableBits = false
    let second = service.poll()
    XCTAssertEqual(second, .quiescent)
    XCTAssertEqual(machine.writes.filter { $0.offset == 0x104 }.map(\.value), [bit, bit])
    XCTAssertFalse(service.acknowledgementPending)
  }

  func testMalformedSampleFailsServiceExactlyOnceWithoutAcknowledgement() {
    let machine = AerConfigMachine()
    machine.aer()
    machine.set32(0x110, 1 << 1)
    var service = makeService(machine)

    let first = service.interrupt()
    XCTAssertEqual(
      first.effects,
      [.serviceFailed(.malformedSampleRegister(offset: 0x110, rawValue: 1 << 1))])
    XCTAssertTrue(machine.writes.isEmpty)
    XCTAssertEqual(service.interrupt(), .quiescent)
  }

  func testAcknowledgementFaultFollowsValidErrorEffectsAndIsTerminal() {
    let machine = AerConfigMachine()
    machine.aer()
    let bit = PciUncorrectableErrors.completionTimeout.rawValue
    machine.set32(0x104, bit)
    machine.refusedWrites.insert(0x104)
    var service = makeService(machine)

    let batch = service.interrupt()
    XCTAssertEqual(batch.effects.count, 3)
    guard case .deliverEvent = batch.effects[0] else {
      return XCTFail("valid sampled error was lost behind the service failure")
    }
    XCTAssertEqual(batch.effects[1], .requestDriverRecovery)
    XCTAssertEqual(
      batch.effects[2], .serviceFailed(.acknowledgementTransactionFault(offset: 0x104)))
    XCTAssertEqual(service.interrupt(), .quiescent)
  }

  func testServiceUsesFixedRegisterWorkPerInterruptBesideUnrelatedConfigurationPopulation() {
    let machine = AerConfigMachine()
    machine.aer()
    // Populate unrelated configuration dwords. AER service must still read
    // only the function's fixed sample registers (plus the four header-log
    // registers when their architectural predicate holds) and write the exact
    // captured status registers, never scan configuration space.
    for offset in stride(from: UInt32(0x200), through: 0xffc, by: 4) {
      machine.set32(offset, UInt32(offset))
    }
    machine.set32(0x104, PciUncorrectableErrors.completionTimeout.rawValue)
    var service = makeService(machine)
    machine.reads.removeAll()
    machine.writes.removeAll()

    _ = service.interrupt()
    XCTAssertEqual(machine.reads.filter { $0 >= 0x200 }, [])
    XCTAssertTrue(machine.writes.allSatisfy { $0.offset < 0x200 })
  }
}

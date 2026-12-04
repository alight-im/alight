import TarwinDevice
import TarwinDeviceKit
import XCTest

final class DeviceKitPeerDmaTests: XCTestCase {
  private func node(id: UInt64, process: UInt64, state: NodeState = .running) -> NodeInfo {
    NodeInfo(
      id: id, stableID: StableNodeID(high: id, low: id ^ 0x5a5a), name: "node\(id)",
      provider: 0, families: ["Block"], properties: [:], state: state, powerState: .on,
      driver: DriverBinding(
        process: process, packageDigest: id ^ 0x1111, version: "1.0",
        driverAPI: DriverAPIVersion(text: "26.11")!))
  }

  private func facts(
    nodeID: UInt64, process: UInt64, group: UInt64, epoch: UInt64,
    state: NodeState = .running
  ) -> PeerDmaNodeFacts {
    PeerDmaNodeFacts(
      nodeInfo: node(id: nodeID, process: process, state: state),
      lease: GroupLease(node: nodeID, group: group, process: process, epoch: epoch))
  }

  private func sourceFacts(
    nodeID: UInt64 = 11, process: UInt64 = 101, group: UInt64 = 21, epoch: UInt64 = 31,
    state: NodeState = .running, apertures: [DeviceRange]? = nil
  ) -> PeerDmaSourceFacts {
    PeerDmaSourceFacts(
      node: facts(nodeID: nodeID, process: process, group: group, epoch: epoch, state: state),
      memoryApertures: apertures ?? [DeviceRange(base: 0x1_0000_0000, length: 0x1_0000)])!
  }

  private func makeTransfer(
    sourceNode: UInt64 = 11, targetNode: UInt64 = 12,
    aperture: DeviceRange = DeviceRange(base: 0x1_0000_4000, length: 0x4000),
    access: DmaAccess = .both
  ) -> PeerDmaTransfer {
    PeerDmaTransfer(
      sourceNode: sourceNode, targetNode: targetNode, aperture: aperture, access: access)!
  }

  private func establishedBroker() -> (
    broker: PeerDmaConsentBroker, transfer: PeerDmaTransfer,
    source: PeerDmaSourceFacts, target: PeerDmaNodeFacts, consent: PeerDmaConsent
  ) {
    var broker = PeerDmaConsentBroker()
    let transfer = makeTransfer()
    let source = sourceFacts()
    let target = facts(nodeID: 12, process: 102, group: 22, epoch: 32)
    _ = broker.submitAgreement(
      process: 101, transfer: transfer, source: source, target: target,
      platformIsolationConfirmed: true)
    let result = broker.submitAgreement(
      process: 102, transfer: transfer, source: source, target: target,
      platformIsolationConfirmed: true)
    guard case .consent(let consent) = result.answer else {
      fatalError("test setup did not mint the peer consent")
    }
    return (broker, transfer, source, target, consent)
  }

  func testMutualExactAgreementMintsLiveLeaseConsent() {
    var broker = PeerDmaConsentBroker()
    let transfer = makeTransfer()
    let source = sourceFacts()
    let target = facts(nodeID: 12, process: 102, group: 22, epoch: 32)

    let first = broker.submitAgreement(
      process: 101, transfer: transfer, source: source, target: target,
      platformIsolationConfirmed: true)
    XCTAssertEqual(first.answer, .waitingForPeer)
    XCTAssertEqual(
      first.effects,
      [.agreementRecorded(process: 101, side: .source, transfer: transfer)])
    XCTAssertNil(broker.consent(for: transfer))

    let second = broker.submitAgreement(
      process: 102, transfer: transfer, source: source, target: target,
      platformIsolationConfirmed: true)
    guard case .consent(let consent) = second.answer else {
      XCTFail("the second exact agreement did not mint a consent")
      return
    }
    XCTAssertNotEqual(consent.id, 0)
    XCTAssertEqual(consent.source, source.node.lease)
    XCTAssertEqual(consent.target, target.lease)
    XCTAssertEqual(consent.aperture, transfer.aperture)
    XCTAssertEqual(consent.access, transfer.access)
    XCTAssertEqual(
      second.effects,
      [
        .agreementRecorded(process: 102, side: .target, transfer: transfer),
        .consentMinted(consent),
      ])
    XCTAssertTrue(broker.validateConsent(consent))
    XCTAssertEqual(broker.consent(for: transfer), consent)
    XCTAssertEqual(broker.activeConsentCount, 1)

    let wrongAccess = PeerDmaConsent(
      id: consent.id, source: consent.source, target: consent.target,
      aperture: consent.aperture, access: .deviceRead)!
    XCTAssertFalse(broker.validateConsent(wrongAccess))
  }

  func testRefusalsAreExactAndMintNothing() {
    var broker = PeerDmaConsentBroker()
    let transfer = makeTransfer()
    let source = sourceFacts()
    let target = facts(nodeID: 12, process: 102, group: 22, epoch: 32)

    let outsider = broker.submitAgreement(
      process: 999, transfer: transfer, source: source, target: target,
      platformIsolationConfirmed: true)
    XCTAssertEqual(outsider.answer, .refused(.notBoundToTransfer))

    let suspendedSource = sourceFacts(state: .suspended)
    let suspended = broker.submitAgreement(
      process: 101, transfer: transfer, source: suspendedSource, target: target,
      platformIsolationConfirmed: true)
    XCTAssertEqual(suspended.answer, .refused(.sourceUnavailable))

    let outside = makeTransfer(aperture: DeviceRange(base: 0x1_0001_0000, length: 0x1000))
    let outsideResult = broker.submitAgreement(
      process: 101, transfer: outside, source: source, target: target,
      platformIsolationConfirmed: true)
    XCTAssertEqual(outsideResult.answer, .refused(.apertureOutsideSourceDevice))

    let unsafePath = broker.submitAgreement(
      process: 101, transfer: transfer, source: source, target: target,
      platformIsolationConfirmed: false)
    XCTAssertEqual(unsafePath.answer, .refused(.pathNotIsolated))
    XCTAssertEqual(broker.activeConsentCount, 0)
    XCTAssertEqual(broker.agreementCount, 0)
  }

  func testResubmissionIsIdempotentAndReturnsTheLiveConsent() {
    var (broker, transfer, source, target, consent) = establishedBroker()
    let repeated = broker.submitAgreement(
      process: 102, transfer: transfer, source: source, target: target,
      platformIsolationConfirmed: true)
    XCTAssertEqual(repeated.answer, .consent(consent))
    XCTAssertEqual(repeated.effects, [])
    XCTAssertEqual(broker.activeConsentCount, 1)
    XCTAssertEqual(broker.agreementCount, 2)
  }

  func testWithdrawalRevokesConsentWithoutErasingPeerAgreement() {
    var (broker, transfer, source, target, consent) = establishedBroker()
    let effects = broker.withdrawAgreement(process: 101, transfer: transfer)
    XCTAssertEqual(
      effects,
      [
        .agreementWithdrawn(process: 101, side: .source, transfer: transfer),
        .consentRevoked(consent.id),
      ])
    XCTAssertFalse(broker.validateConsent(consent))
    XCTAssertEqual(broker.activeConsentCount, 0)
    XCTAssertEqual(broker.agreementCount, 1)

    let retry = broker.submitAgreement(
      process: 101, transfer: transfer, source: source, target: target,
      platformIsolationConfirmed: true)
    guard case .consent(let replacement) = retry.answer else {
      XCTFail("the surviving peer agreement did not pair with the retry")
      return
    }
    XCTAssertNotEqual(replacement.id, 0)
    XCTAssertNotEqual(replacement.id, consent.id)
    XCTAssertNotEqual(replacement, consent)
    XCTAssertTrue(broker.validateConsent(replacement))
  }

  func testLeaseRevalidationRevokesOnlyAffectedConsentAndAgreement() {
    var (broker, transfer, source, _, consent) = establishedBroker()
    let restartedTarget = facts(nodeID: 12, process: 102, group: 22, epoch: 33)
    let effects = broker.revalidateNode(node: 12, facts: restartedTarget)
    XCTAssertEqual(
      effects,
      [
        .agreementWithdrawn(process: 102, side: .target, transfer: transfer),
        .consentRevoked(consent.id),
      ])
    XCTAssertFalse(broker.validateConsent(consent))
    XCTAssertEqual(broker.agreementCount, 1)

    let removed = broker.revalidateNode(node: 11, facts: nil)
    XCTAssertEqual(
      removed,
      [.agreementWithdrawn(process: 101, side: .source, transfer: transfer)])
    XCTAssertEqual(broker.agreementCount, 0)

    let fresh = broker.submitAgreement(
      process: 102, transfer: transfer, source: source, target: restartedTarget,
      platformIsolationConfirmed: true)
    XCTAssertEqual(fresh.answer, .waitingForPeer)
    XCTAssertNil(broker.consent(for: transfer))
  }

  func testOneProcessDrivingBothEndsSatisfiesBothSidesOnce() {
    var broker = PeerDmaConsentBroker()
    let source = sourceFacts(process: 55)
    let target = facts(nodeID: 12, process: 55, group: 22, epoch: 32)
    let transfer = makeTransfer()
    let result = broker.submitAgreement(
      process: 55, transfer: transfer, source: source, target: target,
      platformIsolationConfirmed: true)
    guard case .consent(let consent) = result.answer else {
      XCTFail("one owner of both slots did not complete the mutual agreement")
      return
    }
    XCTAssertEqual(
      result.effects,
      [
        .agreementRecorded(process: 55, side: .both, transfer: transfer),
        .consentMinted(consent),
      ])
    XCTAssertEqual(consent.source.process, 55)
    XCTAssertEqual(consent.target.process, 55)
  }

  func testMalformedTransfersAndApertureEvidenceAreNotRepresentable() {
    XCTAssertNil(
      PeerDmaTransfer(
        sourceNode: 4, targetNode: 4,
        aperture: DeviceRange(base: 0x1000, length: 0x1000), access: .both))
    XCTAssertNil(
      PeerDmaTransfer(
        sourceNode: 4, targetNode: 5,
        aperture: DeviceRange(base: 0x1000, length: 0), access: .both))

    let nodeFacts = facts(nodeID: 11, process: 101, group: 21, epoch: 31)
    XCTAssertNil(
      PeerDmaSourceFacts(
        node: nodeFacts,
        memoryApertures: [
          DeviceRange(base: 0x1000, length: 0x2000),
          DeviceRange(base: 0x1800, length: 0x2000),
        ]))
    XCTAssertNil(
      PeerDmaSourceFacts(
        node: nodeFacts,
        memoryApertures: [DeviceRange(base: .max, length: 2)]))
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  /// Agreement admission, authentication and lease revalidation are driver
  /// session-establishment hot paths. They must stay indexed as unrelated
  /// devices accumulate one-sided peer agreements.
  func testPeerConsentBenchmarkAtAgreementInventoryScale() {
    func makeFacts(nodeID: UInt64, process: UInt64) -> PeerDmaNodeFacts {
      PeerDmaNodeFacts(
        nodeInfo: node(id: nodeID, process: process),
        lease: GroupLease(node: nodeID, group: nodeID + 10_000, process: process, epoch: 1))
    }

    func measure(population: UInt64, iterations: Int) -> UInt64 {
      var broker = PeerDmaConsentBroker()
      var firstTransfer: PeerDmaTransfer?
      var firstSource: PeerDmaSourceFacts?
      var firstTarget: PeerDmaNodeFacts?
      var liveConsent: PeerDmaConsent?
      for index in 1...population {
        let sourceNode = index * 2
        let targetNode = sourceNode + 1
        let aperture = DeviceRange(base: 0x2_0000_0000 + index * 0x1_0000, length: 0x4000)
        let transfer = PeerDmaTransfer(
          sourceNode: sourceNode, targetNode: targetNode, aperture: aperture, access: .both)!
        let source = PeerDmaSourceFacts(
          node: makeFacts(nodeID: sourceNode, process: 100_000 + index),
          memoryApertures: [DeviceRange(base: aperture.base, length: 0x8000)])!
        let target = makeFacts(nodeID: targetNode, process: 200_000 + index)
        if index == 1 {
          _ = broker.submitAgreement(
            process: 100_000 + index, transfer: transfer, source: source, target: target,
            platformIsolationConfirmed: true)
          let minted = broker.submitAgreement(
            process: 200_000 + index, transfer: transfer, source: source, target: target,
            platformIsolationConfirmed: true)
          guard case .consent(let consent) = minted.answer else {
            fatalError("benchmark setup did not mint its first consent")
          }
          liveConsent = consent
          firstTransfer = transfer
          firstSource = source
          firstTarget = target
        } else {
          _ = broker.submitAgreement(
            process: 100_000 + index, transfer: transfer, source: source, target: target,
            platformIsolationConfirmed: true)
        }
      }
      guard let transfer = firstTransfer, let source = firstSource,
        let target = firstTarget, let consent = liveConsent
      else { fatalError("benchmark setup is incomplete") }

      var answer = PeerDmaSubmissionResult(answer: .waitingForPeer, effects: [])
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        answer = broker.submitAgreement(
          process: 200_001, transfer: transfer, source: source, target: target,
          platformIsolationConfirmed: true)
        if !broker.validateConsent(consent) { fatalError("active consent did not authenticate") }
        if !broker.revalidateNode(node: transfer.targetNode, facts: target).isEmpty {
          fatalError("an unchanged lease was invalidated")
        }
      }
      let elapsed = Self.nanoseconds() - start
      XCTAssertEqual(answer.answer, .consent(consent))
      return elapsed
    }

    let iterations = 256
    let small = measure(population: 512, iterations: iterations)
    let large = measure(population: 4096, iterations: iterations)
    print("peer DMA consent benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 2_000_000,
      "peer DMA consent operations grew with unrelated agreement population")
  }
}

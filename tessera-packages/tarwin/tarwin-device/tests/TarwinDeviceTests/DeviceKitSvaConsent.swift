import TarwinDevice
import TarwinDeviceKit
import XCTest

final class DeviceKitSvaConsentTests: XCTestCase {
  private func node(id: UInt64, process: UInt64, state: NodeState = .running) -> NodeInfo {
    NodeInfo(
      id: id, stableID: StableNodeID(high: id, low: id ^ 0x5a5a), name: "node\(id)",
      provider: 0, families: ["Gpu"], properties: [:], state: state, powerState: .on,
      driver: DriverBinding(
        process: process, packageDigest: id ^ 0x1111, version: "1.0",
        driverAPI: DriverAPIVersion(text: "26.11")!))
  }

  private func facts(
    nodeID: UInt64 = 11, process: UInt64 = 101, group: UInt64 = 21, epoch: UInt64 = 31,
    state: NodeState = .running
  ) -> (nodeInfo: NodeInfo, lease: GroupLease) {
    (
      node(id: nodeID, process: process, state: state),
      GroupLease(node: nodeID, group: group, process: process, epoch: epoch)
    )
  }

  private func grantedBroker(
    client: UInt64 = 501
  ) -> (broker: SvaConsentBroker, consent: SvaConsent) {
    var broker = SvaConsentBroker()
    let (info, lease) = facts()
    let result = broker.grant(
      process: client, node: 11, nodeInfo: info, lease: lease, familyNeedsSva: true)
    guard case .consent(let consent) = result.answer else {
      fatalError("test setup did not mint the consent")
    }
    return (broker, consent)
  }

  func testClientGrantMintsExactLeaseConsent() {
    var broker = SvaConsentBroker()
    let (info, lease) = facts()
    let result = broker.grant(
      process: 501, node: 11, nodeInfo: info, lease: lease, familyNeedsSva: true)
    guard case .consent(let consent) = result.answer else {
      XCTFail("the client grant did not mint a consent")
      return
    }
    XCTAssertNotEqual(consent.id, 0)
    XCTAssertEqual(consent.process, 501)
    XCTAssertEqual(consent.lease, lease)
    XCTAssertEqual(result.effects, [.consentGranted(consent)])
    XCTAssertTrue(broker.validateConsent(consent))
  }

  func testRepeatedGrantIsIdempotent() {
    var broker = SvaConsentBroker()
    let (info, lease) = facts()
    let first = broker.grant(
      process: 501, node: 11, nodeInfo: info, lease: lease, familyNeedsSva: true)
    let second = broker.grant(
      process: 501, node: 11, nodeInfo: info, lease: lease, familyNeedsSva: true)
    XCTAssertEqual(first.answer, second.answer)
    XCTAssertEqual(second.effects, [])
    XCTAssertEqual(broker.activeConsentCount, 1)
  }

  func testNonSvaFamilyAndUnavailableNodeRefuse() {
    var broker = SvaConsentBroker()
    let (info, lease) = facts()
    let noSva = broker.grant(
      process: 501, node: 11, nodeInfo: info, lease: lease, familyNeedsSva: false)
    XCTAssertEqual(noSva.answer, .refused(.familyDoesNotUseSva))
    let (stoppedInfo, _) = facts(state: .discovered)
    let stopped = broker.grant(
      process: 501, node: 11, nodeInfo: stoppedInfo, lease: lease, familyNeedsSva: true)
    XCTAssertEqual(stopped.answer, .refused(.nodeUnavailable))
    let alien = broker.grant(
      process: 0, node: 11, nodeInfo: info, lease: lease, familyNeedsSva: true)
    XCTAssertEqual(alien.answer, .refused(.notAParty))
    XCTAssertEqual(broker.activeConsentCount, 0)
  }

  func testWithdrawalRevokesExactConsent() {
    var (broker, consent) = grantedBroker()
    let effects = broker.withdraw(process: 501, node: 11)
    XCTAssertEqual(effects, [.consentRevoked(consent.id)])
    XCTAssertFalse(broker.validateConsent(consent))
    XCTAssertEqual(broker.activeConsentCount, 0)
    // Withdrawal is exact: an unrelated process cannot withdraw it.
    var (second, secondConsent) = grantedBroker(client: 502)
    XCTAssertEqual(second.withdraw(process: 501, node: 11), [])
    XCTAssertTrue(second.validateConsent(secondConsent))
  }

  func testEpochChangeInvalidatesConsent() {
    var (broker, consent) = grantedBroker()
    // A transparent restart replaces the driver with a new epoch. The old
    // consent must never authenticate a bind for the replacement instance.
    let replacement = facts(epoch: 32)
    let effects = broker.revalidateNode(
      node: 11, facts: replacement)
    XCTAssertEqual(effects, [.consentRevoked(consent.id)])
    XCTAssertFalse(broker.validateConsent(consent))
  }

  func testUnchangedRevalidationKeepsConsent() {
    var (broker, consent) = grantedBroker()
    let effects = broker.revalidateNode(node: 11, facts: facts())
    XCTAssertEqual(effects, [])
    XCTAssertTrue(broker.validateConsent(consent))
  }

  func testNodeRemovalRevokesConsent() {
    var (broker, consent) = grantedBroker()
    let effects = broker.revalidateNode(node: 11, facts: nil)
    XCTAssertEqual(effects, [.consentRevoked(consent.id)])
    XCTAssertEqual(broker.activeConsentCount, 0)
  }

  func testProcessExitRevokesOnlyItsOwnConsents() {
    var broker = SvaConsentBroker()
    let (info, lease) = facts()
    _ = broker.grant(
      process: 501, node: 11, nodeInfo: info, lease: lease, familyNeedsSva: true)
    let other = broker.grant(
      process: 502, node: 11, nodeInfo: info, lease: lease, familyNeedsSva: true)
    guard case .consent(let survivor) = other.answer else {
      XCTFail("second grant")
      return
    }
    let effects = broker.processExited(501)
    XCTAssertEqual(effects.count, 1)
    XCTAssertEqual(broker.activeConsentCount, 1)
    XCTAssertTrue(broker.validateConsent(survivor))
  }

  func testStaleConsentNeverAuthenticatesTwice() {
    var (broker, consent) = grantedBroker()
    // Lease advanced underneath the live consent; the next grant for the
    // same pair must revoke the stale record before answering.
    let advanced = facts(epoch: 32)
    let result = broker.grant(
      process: 501, node: 11, nodeInfo: advanced.nodeInfo,
      lease: advanced.lease, familyNeedsSva: true)
    XCTAssertEqual(result.effects.first, .consentRevoked(consent.id))
    guard case .consent(let fresh) = result.answer else {
      XCTFail("regrant")
      return
    }
    XCTAssertNotEqual(fresh.id, consent.id)
    XCTAssertEqual(fresh.lease.epoch, 32)
    XCTAssertFalse(broker.validateConsent(consent))
    XCTAssertTrue(broker.validateConsent(fresh))
  }

  func testValidationIsExact() {
    let (broker, consent) = grantedBroker()
    // Identifier forgery, a different client process and lease forgery all
    // fail exact authentication.
    if let forgedID = SvaConsent(id: consent.id + 1, process: 501, lease: consent.lease) {
      XCTAssertFalse(broker.validateConsent(forgedID))
    } else {
      XCTFail("construction")
    }
    if let forgedProcess = SvaConsent(id: consent.id, process: 999, lease: consent.lease) {
      XCTAssertFalse(broker.validateConsent(forgedProcess))
    } else {
      XCTFail("construction")
    }
    let otherLease = GroupLease(node: 11, group: 21, process: 101, epoch: 32)
    if let forgedLease = SvaConsent(id: consent.id, process: 501, lease: otherLease) {
      XCTAssertFalse(broker.validateConsent(forgedLease))
    } else {
      XCTFail("construction")
    }
    XCTAssertTrue(broker.validateConsent(consent))
  }

  func testLookupFlatBesideUnrelatedConsents() {
    var broker = SvaConsentBroker()
    let (info, lease) = facts()
    for client: UInt64 in 1...4_096 {
      _ = broker.grant(
        process: client, node: 11, nodeInfo: info, lease: lease, familyNeedsSva: true)
    }
    XCTAssertEqual(broker.activeConsentCount, 4_096)
    measure {
      for client: UInt64 in 1...4_096 {
        _ = broker.consent(process: client, node: 11)
      }
    }
  }

  func testKernelBindAuthenticatesTheManagerRecordExactly() {
    var (broker, consent) = grantedBroker()
    guard let proof = SvaConsentProof(
      id: consent.id, process: consent.process, lease: consent.lease),
      var domain = SvaDomain(group: consent.lease.group, capacity: 1)
    else {
      XCTFail("construction")
      return
    }
    func validator(_ proof: SvaConsentProof) -> Bool {
      guard let presented = SvaConsent(
        id: proof.id, process: proof.process, lease: proof.lease)
      else { return false }
      return broker.validateConsent(presented)
    }
    let result = domain.bind(
      consent: proof,
      validateLease: { $0 == consent.lease },
      validateConsent: validator,
      attach: { _ in true })
    guard case .success(let binding) = result else {
      XCTFail("the live manager consent did not authorize the kernel bind")
      return
    }
    XCTAssertEqual(domain.binding(forConsent: consent.id), binding)

    guard let forgedProcess = SvaConsentProof(
      id: consent.id, process: 999, lease: consent.lease)
    else {
      XCTFail("construction")
      return
    }
    XCTAssertEqual(
      domain.bind(
        consent: forgedProcess,
        validateLease: { $0 == consent.lease },
        validateConsent: validator,
        attach: { _ in XCTFail("forged consent reached the IOMMU"); return true }),
      .failure(.consentInvalid))

    _ = broker.withdraw(process: consent.process, node: consent.lease.node)
    var replacementDomain = SvaDomain(group: consent.lease.group, capacity: 1)!
    XCTAssertEqual(
      replacementDomain.bind(
        consent: proof,
        validateLease: { $0 == consent.lease },
        validateConsent: validator,
        attach: { _ in XCTFail("withdrawn consent reached the IOMMU"); return true }),
      .failure(.consentInvalid))
  }
}

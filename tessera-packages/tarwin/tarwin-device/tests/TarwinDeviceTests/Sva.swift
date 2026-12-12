import TarwinDevice
import XCTest

/// Tests that exercise retirement, lookup or page-request service rather
/// than authentication still present an exact proof. The lease and consent
/// validators accept it because the authentication order itself is tested
/// below; using the real entry point keeps every other test on the same
/// authority-bearing representation the kernel exposes.
@discardableResult
func bindTestProcess(
  _ domain: inout SvaDomain, process: UInt64, attach: (UInt32) -> Bool
) -> Result<SvaBinding, SvaBindRejection> {
  let lease = GroupLease(node: 1, group: domain.group, process: 1, epoch: 1)
  guard let proof = SvaConsentProof(id: process, process: process, lease: lease) else {
    fatalError("test process identity cannot construct a consent proof")
  }
  return domain.bind(
    consent: proof, validateLease: { _ in true }, validateConsent: { _ in true }, attach: attach)
}

final class SvaTests: XCTestCase {
  private func complete(_ group: UInt64, _ pasid: UInt32) -> SvaCompletion { .complete }

  private func makeDomain(capacity: Int = 4) -> SvaDomain {
    guard let domain = SvaDomain(group: 9, capacity: capacity) else {
      fatalError("domain construction")
    }
    return domain
  }

  func testBindAllocatesLowestFreeNonzeroPasid() {
    var domain = makeDomain()
    let first = bindTestProcess(&domain, process: 100) { pasid in
      XCTAssertEqual(pasid, 1)
      return true
    }
    guard case .success(let a) = first else { return XCTFail("bind") }
    XCTAssertEqual(a.pasid, 1)
    XCTAssertEqual(a.process, 100)
    guard case .success(let b) = bindTestProcess(&domain, process: 200, attach: { _ in true })
    else { return XCTFail("bind") }
    XCTAssertEqual(b.pasid, 2)
    // One process never holds two bindings in a domain.
    guard case .failure(let why) = bindTestProcess(&domain, process: 100, attach: { _ in true })
    else { return XCTFail("duplicate accepted") }
    XCTAssertEqual(why, .duplicateProcess)
  }

  func testAttachFailureAndCapacity() {
    var domain = makeDomain(capacity: 1)
    guard case .failure(let why) = bindTestProcess(&domain, process: 1, attach: { _ in false })
    else { return XCTFail("failed attach bound") }
    XCTAssertEqual(why, .attachFailed)
    XCTAssertTrue(domain.isEmpty)
    guard case .success = bindTestProcess(&domain, process: 1, attach: { _ in true })
    else { return XCTFail("bind") }
    guard case .failure(let full) = bindTestProcess(&domain, process: 2, attach: { _ in true })
    else { return XCTFail("over-capacity bind accepted") }
    XCTAssertEqual(full, .capacity)
  }

  func testCompletedRetirementReleasesEverything() {
    var domain = makeDomain()
    guard case .success(let binding) = bindTestProcess(&domain, process: 100, attach: { _ in true })
    else { return XCTFail("bind") }
    var order: [String] = []
    func step(_ name: String) -> (UInt64, UInt32) -> SvaCompletion {
      { _, _ in
        order.append(name)
        return .complete
      }
    }
    XCTAssertTrue(
      domain.retire(
        pasid: binding.pasid,
        stopRequests: step("stop"), detach: step("detach"),
        invalidateIotlb: step("iotlb"), invalidateAtc: step("atc"),
        drainWrites: step("drain"), releasePageTables: step("release")))
    XCTAssertEqual(order, ["stop", "detach", "iotlb", "atc", "drain", "release"])
    XCTAssertTrue(domain.isEmpty)
    // The PASID is reusable only after the complete sequence finished.
    guard case .success(let again) = bindTestProcess(&domain, process: 100, attach: { _ in true })
    else { return XCTFail("rebind") }
    XCTAssertEqual(again.pasid, 1)
  }

  func testUncertainStepQuarantinesAndResumesAtSameStep() {
    var domain = makeDomain()
    guard case .success(let binding) = bindTestProcess(&domain, process: 100, attach: { _ in true })
    else { return XCTFail("bind") }
    var atcCalls = 0
    var releaseCalls = 0
    let uncertainAtc: (UInt64, UInt32) -> SvaCompletion = { _, _ in
      atcCalls += 1
      return atcCalls == 1 ? .uncertain : .complete
    }
    XCTAssertFalse(
      domain.retire(
        pasid: binding.pasid, stopRequests: complete, detach: complete,
        invalidateIotlb: complete, invalidateAtc: uncertainAtc,
        drainWrites: complete,
        releasePageTables: { _, _ in
          releaseCalls += 1
          return .complete
        }))
    // The pin was not released and the PASID stayed occupied.
    XCTAssertEqual(releaseCalls, 0)
    XCTAssertNotNil(domain.binding(forPasid: binding.pasid))
    guard case .quarantined(let step) = domain.binding(forPasid: binding.pasid)?.phase
    else { return XCTFail("not quarantined") }
    XCTAssertEqual(step, .invalidatingAtc)
    // Resuming repeats only the uncertain step and later ones.
    var detachCalls = 0
    XCTAssertTrue(
      domain.retire(
        pasid: binding.pasid,
        stopRequests: { _, _ in XCTFail("completed step repeated"); return .complete },
        detach: { _, _ in
          detachCalls += 1
          return .complete
        },
        invalidateIotlb: { _, _ in XCTFail("completed step repeated"); return .complete },
        invalidateAtc: uncertainAtc, drainWrites: complete, releasePageTables: complete))
    XCTAssertEqual(detachCalls, 0)
    XCTAssertEqual(atcCalls, 2)
    XCTAssertTrue(domain.isEmpty)
  }

  func testRetireAllLeavesQuarantineOccupied() {
    var domain = makeDomain()
    guard case .success = bindTestProcess(&domain, process: 100, attach: { _ in true }),
      case .success = bindTestProcess(&domain, process: 200, attach: { _ in true })
    else { return XCTFail("bind") }
    var fail = true
    let maybeFault: (UInt64, UInt32) -> SvaCompletion = { _, _ in
      if fail { return .fault }
      return .complete
    }
    XCTAssertFalse(
      domain.retireAll(
        stopRequests: maybeFault, detach: complete, invalidateIotlb: complete,
        invalidateAtc: complete, drainWrites: complete, releasePageTables: complete))
    XCTAssertFalse(domain.isEmpty)
    // Both the quarantined and the not-yet-retired binding still occupy
    // their PASIDs: retirement stops at the first uncertain group.
    XCTAssertEqual(domain.freePasid(), 3)
    fail = false
    XCTAssertTrue(
      domain.retireAll(
        stopRequests: complete, detach: complete, invalidateIotlb: complete,
        invalidateAtc: complete, drainWrites: complete, releasePageTables: complete))
    XCTAssertTrue(domain.isEmpty)
  }

  func testPageRequestValidationAndVerdicts() {
    var domain = makeDomain()
    // Misaligned address and zero PASID are malformed.
    XCTAssertNil(SvaPageRequest(pasid: 1, address: 0x1234, access: .both, last: true, page: 4096))
    XCTAssertNil(SvaPageRequest(pasid: 0, address: 0x1000, access: .both, last: true, page: 4096))
    XCTAssertNil(SvaPageRequest(pasid: 1, address: 0x1000, access: .both, last: true, page: 4097))
    XCTAssertNil(SvaPageRequest(pasid: 1, address: 0x1000, access: [], last: true, page: 4096))
    XCTAssertNil(
      SvaPageRequest(
        pasid: 1, address: 0x1000, access: SvaPagePermissions(rawValue: 8), last: true, page: 4096))
    guard let request = SvaPageRequest(
      pasid: 1, address: 0x4000, access: .deviceRead, last: true, page: 4096)
    else { return XCTFail("valid request refused") }
    // No binding yet.
    XCTAssertEqual(domain.verdict(for: request), .noBinding)
    guard case .success = bindTestProcess(&domain, process: 100, attach: { _ in true })
    else { return XCTFail("bind") }
    XCTAssertEqual(
      domain.verdict(for: request),
      .service(device: 1, process: 100, address: 0x4000, access: .deviceRead))
    guard let executable = SvaPageRequest(
      pasid: 1, address: 0x5000, access: [.read, .execute], last: true, page: 4096)
    else { return XCTFail("execute-capable request refused") }
    XCTAssertEqual(
      domain.verdict(for: executable),
      .service(device: 1, process: 100, address: 0x5000, access: [.read, .execute]),
      "execute permission is exact rather than widened into device-write access")
    // A request of a PASID under retirement is never serviced.
    let uncertain: (UInt64, UInt32) -> SvaCompletion = { _, _ in .uncertain }
    XCTAssertFalse(
      domain.retire(
        pasid: 1, stopRequests: uncertain, detach: complete, invalidateIotlb: complete,
        invalidateAtc: complete, drainWrites: complete, releasePageTables: complete))
    XCTAssertEqual(domain.verdict(for: request), .noBinding)
  }

  private func makeProof(
    id: UInt64 = 41, process: UInt64 = 501, group: UInt64 = 9,
    driver: UInt64 = 101, epoch: UInt64 = 31
  ) -> SvaConsentProof {
    guard let proof = SvaConsentProof(
      id: id, process: process,
      lease: GroupLease(node: 11, group: group, process: driver, epoch: epoch))
    else { fatalError("proof construction") }
    return proof
  }

  private func bind(
    _ domain: inout SvaDomain, _ proof: SvaConsentProof,
    liveLease: GroupLease? = nil,
    validConsent: SvaConsentProof? = nil
  ) -> Result<SvaBinding, SvaBindRejection> {
    let live = liveLease ?? proof.lease
    let valid = validConsent ?? proof
    return domain.bind(
      consent: proof,
      validateLease: { $0 == live },
      validateConsent: { $0 == valid },
      attach: { _ in true })
  }

  func testBindAuthenticatesExactLiveLeaseAndConsentBeforeAttach() {
    var domain = makeDomain()
    let proof = makeProof()
    var attachCalls = 0
    let result = domain.bind(
      consent: proof,
      validateLease: { lease in
        XCTAssertEqual(lease, proof.lease)
        return true
      },
      validateConsent: { consent in
        XCTAssertEqual(consent, proof)
        return true
      },
      attach: { pasid in
        attachCalls += 1
        XCTAssertEqual(pasid, 1)
        return true
      })
    guard case .success(let binding) = result else { return XCTFail("authenticated bind refused") }
    XCTAssertEqual(attachCalls, 1)
    XCTAssertEqual(binding.process, 501)
    XCTAssertEqual(binding.consent, proof)
    XCTAssertEqual(domain.binding(forConsent: 41), binding)
  }

  func testBindRefusesForeignGroupStaleLeaseAndForgedConsentWithoutAttach() {
    var domain = makeDomain()
    let foreign = makeProof(group: 10)
    XCTAssertEqual(bind(&domain, foreign), .failure(.consentOutsideDomain))

    let stale = makeProof(epoch: 30)
    XCTAssertEqual(
      bind(&domain, stale, liveLease: makeProof(epoch: 31).lease), .failure(.leaseNotLive))

    let forgedID = makeProof(id: 42)
    XCTAssertEqual(
      bind(&domain, forgedID, validConsent: makeProof(id: 43)), .failure(.consentInvalid))
    XCTAssertTrue(domain.isEmpty)
  }

  func testRetirementDropsExactConsentLookup() {
    var domain = makeDomain()
    let proof = makeProof()
    guard case .success(let binding) = bind(&domain, proof) else { return XCTFail("bind") }
    XCTAssertEqual(domain.binding(forConsent: proof.id), binding)
    let done: (UInt64, UInt32) -> SvaCompletion = { _, _ in .complete }
    XCTAssertTrue(
      domain.retire(
        pasid: binding.pasid, stopRequests: done, detach: done, invalidateIotlb: done,
        invalidateAtc: done, drainWrites: done, releasePageTables: done))
    XCTAssertNil(domain.binding(forConsent: proof.id))
    XCTAssertNil(domain.binding(forProcess: proof.process))
  }
}

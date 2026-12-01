import TarwinDevice
import XCTest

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
    let first = domain.bind(process: 100) { pasid in
      XCTAssertEqual(pasid, 1)
      return true
    }
    guard case .success(let a) = first else { return XCTFail("bind") }
    XCTAssertEqual(a.pasid, 1)
    XCTAssertEqual(a.process, 100)
    guard case .success(let b) = domain.bind(process: 200, attach: { _ in true })
    else { return XCTFail("bind") }
    XCTAssertEqual(b.pasid, 2)
    // One process never holds two bindings in a domain.
    guard case .failure(let why) = domain.bind(process: 100, attach: { _ in true })
    else { return XCTFail("duplicate accepted") }
    XCTAssertEqual(why, .duplicateProcess)
  }

  func testAttachFailureAndCapacity() {
    var domain = makeDomain(capacity: 1)
    guard case .failure(let why) = domain.bind(process: 1, attach: { _ in false })
    else { return XCTFail("failed attach bound") }
    XCTAssertEqual(why, .attachFailed)
    XCTAssertTrue(domain.isEmpty)
    guard case .success = domain.bind(process: 1, attach: { _ in true })
    else { return XCTFail("bind") }
    guard case .failure(let full) = domain.bind(process: 2, attach: { _ in true })
    else { return XCTFail("over-capacity bind accepted") }
    XCTAssertEqual(full, .capacity)
  }

  func testCompletedRetirementReleasesEverything() {
    var domain = makeDomain()
    guard case .success(let binding) = domain.bind(process: 100, attach: { _ in true })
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
    guard case .success(let again) = domain.bind(process: 100, attach: { _ in true })
    else { return XCTFail("rebind") }
    XCTAssertEqual(again.pasid, 1)
  }

  func testUncertainStepQuarantinesAndResumesAtSameStep() {
    var domain = makeDomain()
    guard case .success(let binding) = domain.bind(process: 100, attach: { _ in true })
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
    guard case .success = domain.bind(process: 100, attach: { _ in true }),
      case .success = domain.bind(process: 200, attach: { _ in true })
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
    guard let request = SvaPageRequest(
      pasid: 1, address: 0x4000, access: .deviceRead, last: true, page: 4096)
    else { return XCTFail("valid request refused") }
    // No binding yet.
    XCTAssertEqual(domain.verdict(for: request), .noBinding)
    guard case .success = domain.bind(process: 100, attach: { _ in true })
    else { return XCTFail("bind") }
    XCTAssertEqual(
      domain.verdict(for: request),
      .service(process: 100, address: 0x4000, access: .deviceRead))
    // A request of a PASID under retirement is never serviced.
    let uncertain: (UInt64, UInt32) -> SvaCompletion = { _, _ in .uncertain }
    XCTAssertFalse(
      domain.retire(
        pasid: 1, stopRequests: uncertain, detach: complete, invalidateIotlb: complete,
        invalidateAtc: complete, drainWrites: complete, releasePageTables: complete))
    XCTAssertEqual(domain.verdict(for: request), .noBinding)
  }
}

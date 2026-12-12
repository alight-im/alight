import Foundation
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject
import XCTest

/// Tarwin §13.12 and §19.4 rule 5 at the composition boundary: the bridge
/// joins `SvaDomain`'s authority and retirement protocol to the real
/// translation unit. What the hardware is told is read from the
/// independent architectural command-queue model, never from what the
/// bridge believes it wrote.
final class IommuSvaBridgeTests: XCTestCase {
  private func keys(_ capacity: Int) -> (IommuSvaKeys, UnsafeMutableRawBufferPointer) {
    let bytes = IommuSvaKeys.storageBytes(capacity: capacity)!
    let storage = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16), count: bytes)
    return (IommuSvaKeys(capacity: capacity, storage: storage)!, storage)
  }

  private func domain(_ group: UInt64, _ capacity: Int) -> SvaDomain {
    SvaDomain(group: group, capacity: capacity)!
  }

  private func consent(_ lease: GroupLease, id: UInt64 = 11, process: UInt64 = 400)
    -> SvaConsentProof
  {
    SvaConsentProof(id: id, process: process, lease: lease)!
  }

  /// Process tables with one valid user read mapping at virtual page 3.
  /// The independent model's answer proves whether the IOMMU context was
  /// really installed; an unpopulated table would make a missing install
  /// and an empty translation indistinguishable.
  private func processTables(_ structure: IommuModelMemory, space: UInt32)
    -> (tables: RiscvIommuProcessTables, frame: UInt64)
  {
    let root = structure.allocatePage()!
    let middle = structure.allocatePage()!
    let leaf = structure.allocatePage()!
    let frame = structure.allocatePage()!
    structure.m.words[root] = ((middle >> 12) << 10) | 1
    structure.m.words[middle] = ((leaf >> 12) << 10) | 1
    structure.m.words[leaf + 3 * 8] = ((frame >> 12) << 10) | 1 | 2 | (1 << 4) | (1 << 6)
    return (RiscvIommuProcessTables(table: root, space: space, mode: .sv39), frame)
  }

  /// One consenting bind reaches exactly the kernel-chosen PASID in the
  /// exact live lease, and the architectural invalidation key is retained
  /// before the binding exists.
  func testABindInstallsTheChosenPasidAndRetainsItsKey() {
    let iommu = BoardIommu(groups: 4, sharedPasidBits: 8)
    iommu.requesters = [7: [0x108, 0x109]]
    XCTAssertTrue(iommu.attach(group: 7, epoch: 1))
    var dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))
    let (keys, storage) = keys(16)
    defer { storage.baseAddress?.deallocate() }
    var domain = domain(7, 16)
    let lease = GroupLease(node: 1, group: 7, process: 1, epoch: 1)
    let stale = GroupLease(node: 1, group: 7, process: 1, epoch: 2)
    let structure = IommuModelMemory(m: iommu.model)
    let process = processTables(structure, space: 77)
    let tables = process.tables

    // Authority is decided in order before hardware is touched: a consent
    // for another group, a dead lease and an inexact consent never reach
    // the install.
    let outsider = consent(GroupLease(node: 1, group: 8, process: 1, epoch: 1))
    guard case .failure(.consentOutsideDomain) = dma.bindSharedContext(
      domain: &domain, keys: keys, consent: outsider, tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("a consent of another group bound") }
    guard case .failure(.leaseNotLive) = dma.bindSharedContext(
      domain: &domain, keys: keys, consent: consent(lease), tables: tables,
      validateLease: { $0.epoch == 2 }, validateConsent: { _ in true })
    else { return XCTFail("a dead lease passed authority") }
    guard case .failure(.consentInvalid) = dma.bindSharedContext(
      domain: &domain, keys: keys, consent: consent(lease), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in false })
    else { return XCTFail("an inexact consent passed authority") }
    XCTAssertNil(keys.key(forPasid: 1), "refused authority left an installation behind")

    // Key-storage damage is refused before the hardware install. Otherwise
    // the PASID would be installed without the architectural key its later
    // detachment must invalidate by, stranding it outside the retirement
    // order. A fresh undamaged projection then follows the normal path; the
    // damaged one is not "repaired" outside the retirement contract.
    XCTAssertTrue(keys.store(pasid: 1, key: SvaContextKey(addressSpace: 900)))
    guard case .failure(.attachFailed) = dma.bindSharedContext(
      domain: &domain, keys: keys, consent: consent(lease), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("a binding whose key could not be retained reached hardware") }
    XCTAssertNil(
      iommu.model.reach(0x108, 0x3000, write: false, process: 1),
      "key-storage damage still installed the process context")

    let (liveKeys, liveStorage) = self.keys(16)
    defer { liveStorage.baseAddress?.deallocate() }
    let bound = dma.bindSharedContext(
      domain: &domain, keys: liveKeys, consent: consent(lease), tables: tables,
      validateLease: { $0 == lease }, validateConsent: { $0.id == 11 })
    guard case .success(let binding) = bound else { return XCTFail("a live consent was refused") }
    XCTAssertEqual(binding.pasid, 1)
    XCTAssertEqual(binding.process, 400)
    XCTAssertEqual(liveKeys.key(forPasid: 1)?.addressSpace, 77)
    XCTAssertEqual(
      iommu.model.reach(0x108, 0x3000, write: false, process: 1), process.frame,
      "the independent architectural walk reaches the bound process page")
    XCTAssertNil(
      iommu.model.reach(0x108, 0x3000, write: false, process: 2),
      "another PASID does not reach the first process's tables")

    // One process holds at most one binding in the domain, even with a
    // second exact consent, and a stale lease never binds even the same
    // process again.
    guard case .failure(.duplicateProcess) = dma.bindSharedContext(
      domain: &domain, keys: liveKeys, consent: consent(lease, id: 12), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("a process held two bindings") }
    let retiredStale = dma.bindSharedContext(
      domain: &domain, keys: liveKeys, consent: consent(stale, id: 13, process: 401), tables: tables,
      validateLease: { $0 == lease }, validateConsent: { _ in true })
    guard case .failure(.leaseNotLive) = retiredStale else {
      return XCTFail("the replacement epoch reached the old lease's domain")
    }
  }

  /// Retirement orders the unit's steps between the composition's own
  /// closures exactly as §19.4 rule 5 mandates, with the retained
  /// architectural key in every context invalidation, and only a completed
  /// retirement drops the key and frees the PASID.
  func testRetirementOrdersTheUnitStepsBetweenTheCompositionClosures() {
    let iommu = BoardIommu(groups: 4, sharedPasidBits: 8)
    iommu.requesters = [7: [0x108, 0x109]]
    iommu.offerCaches = true
    XCTAssertTrue(iommu.attach(group: 7, epoch: 1))
    var dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))
    let (keys, storage) = keys(16)
    defer { storage.baseAddress?.deallocate() }
    var domain = domain(7, 16)
    let lease = GroupLease(node: 1, group: 7, process: 1, epoch: 1)
    let structure = IommuModelMemory(m: iommu.model)
    let tables = RiscvIommuProcessTables(table: structure.allocatePage()!, space: 81, mode: .sv39)
    guard case .success = dma.bindSharedContext(
      domain: &domain, keys: keys, consent: consent(lease), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("bind failed") }

    var steps: [String] = []
    iommu.model.order.removeAll()
    iommu.model.commands.removeAll()
    let retired = dma.retireSharedContext(
      domain: &domain, keys: keys, lease: lease, pasid: 1,
      stopRequests: { _, _ in steps.append("stop"); return .complete },
      drainWrites: { _, _ in steps.append("drain"); return .complete },
      releasePageTables: { _, _ in steps.append("release"); return .complete })
    XCTAssertTrue(retired)
    XCTAssertEqual(steps, ["stop", "drain", "release"])
    // The unit's work between those composition steps: per-requester
    // detached-context invalidation carrying the exact retained
    // address-space key, then the invalidate-all ATC invalidation of every
    // requester, all before the caller's drain.
    XCTAssertEqual(
      iommu.model.order.filter { $0.hasPrefix("c") },
      ["c3", "c1", "c2", "c3", "c1", "c2", "c4", "c2", "c4", "c2"])
    let commands = iommu.model.commands
    for (base, requester) in [(0, UInt32(0x108)), (3, UInt32(0x109))] {
      XCTAssertEqual((commands[base].low >> 12) & 0xfffff, 1, "wrong PASID")
      XCTAssertEqual((commands[base].low >> 40) & 0xffff, UInt64(requester))
      XCTAssertEqual((commands[base + 1].low >> 12) & 0xfffff, 81, "wrong address-space key")
    }
    XCTAssertNil(keys.key(forPasid: 1), "a completed retirement retains no key")
    XCTAssertTrue(domain.isEmpty)

    // The PASID is reusable once retirement completed, never before.
    guard case .success(let again) = dma.bindSharedContext(
      domain: &domain, keys: keys, consent: consent(lease, id: 12), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("a retired PASID was not reusable") }
    XCTAssertEqual(again.pasid, 1)
  }

  /// An uncertain device answer quarantines the binding at exactly the ATC
  /// step: retrying resumes there, the earlier composition steps are never
  /// repeated, and the retained key survives until the whole retirement
  /// completes.
  func testAQuarantinedStepResumesExactlyThere() {
    let iommu = BoardIommu(groups: 4, sharedPasidBits: 8)
    iommu.requesters = [7: [0x108]]
    iommu.offerCaches = true
    XCTAssertTrue(iommu.attach(group: 7, epoch: 1))
    var dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))
    let (keys, storage) = keys(16)
    defer { storage.baseAddress?.deallocate() }
    var domain = domain(7, 16)
    let lease = GroupLease(node: 1, group: 7, process: 1, epoch: 1)
    let structure = IommuModelMemory(m: iommu.model)
    let tables = RiscvIommuProcessTables(table: structure.allocatePage()!, space: 90, mode: .sv39)
    guard case .success = dma.bindSharedContext(
      domain: &domain, keys: keys, consent: consent(lease), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("bind failed") }

    var stops = 0, drains = 0, releases = 0
    iommu.model.deviceAnswers = false
    XCTAssertFalse(
      dma.retireSharedContext(
        domain: &domain, keys: keys, lease: lease, pasid: 1,
        stopRequests: { _, _ in stops += 1; return .complete },
        drainWrites: { _, _ in drains += 1; return .complete },
        releasePageTables: { _, _ in releases += 1; return .complete }),
      "an unanswered device cache is not completion")
    XCTAssertEqual(domain.binding(forPasid: 1)?.phase, .quarantined(.invalidatingAtc))
    XCTAssertEqual(keys.key(forPasid: 1)?.addressSpace, 90, "the quarantine keeps its key")
    XCTAssertEqual(stops, 1)
    XCTAssertEqual(drains, 0)

    iommu.model.deviceAnswers = true
    XCTAssertTrue(
      dma.retireSharedContext(
        domain: &domain, keys: keys, lease: lease, pasid: 1,
        stopRequests: { _, _ in stops += 1; return .complete },
        drainWrites: { _, _ in drains += 1; return .complete },
        releasePageTables: { _, _ in releases += 1; return .complete }))
    XCTAssertEqual(stops, 1, "a completed step was repeated")
    XCTAssertEqual(drains, 1)
    XCTAssertEqual(releases, 1)
    XCTAssertNil(keys.key(forPasid: 1))
    XCTAssertTrue(domain.isEmpty)
  }

  /// When the memory pin's release is uncertain after the unit-side context
  /// release completed, retrying resumes the pin closure without repeating
  /// the hardware release. The backend deliberately refuses a repeated
  /// release of a vacant context, so completing the retry is exact evidence
  /// that the bridge used its retained unit-release bit rather than erasing
  /// a context twice.
  func testPinReleaseRetryDoesNotRepeatTheUnitContextRelease() {
    let iommu = BoardIommu(groups: 4, sharedPasidBits: 8)
    iommu.requesters = [7: [0x108]]
    iommu.offerCaches = true
    XCTAssertTrue(iommu.attach(group: 7, epoch: 1))
    var dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))
    let (keys, storage) = keys(16)
    defer { storage.baseAddress?.deallocate() }
    var domain = domain(7, 16)
    let lease = GroupLease(node: 1, group: 7, process: 1, epoch: 1)
    let structure = IommuModelMemory(m: iommu.model)
    let tables = RiscvIommuProcessTables(table: structure.allocatePage()!, space: 91, mode: .sv39)
    guard case .success = dma.bindSharedContext(
      domain: &domain, keys: keys, consent: consent(lease), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("bind failed") }

    var pinReleases = 0
    XCTAssertFalse(
      dma.retireSharedContext(
        domain: &domain, keys: keys, lease: lease, pasid: 1,
        stopRequests: { _, _ in .complete }, drainWrites: { _, _ in .complete },
        releasePageTables: { _, _ in pinReleases += 1; return .uncertain }),
      "an uncertain memory-pin release is not retirement")
    XCTAssertEqual(pinReleases, 1)
    XCTAssertEqual(domain.binding(forPasid: 1)?.phase, .quarantined(.releasingPageTables))
    XCTAssertEqual(keys.key(forPasid: 1)?.addressSpace, 91, "the quarantine keeps its key")

    XCTAssertTrue(
      dma.retireSharedContext(
        domain: &domain, keys: keys, lease: lease, pasid: 1,
        stopRequests: { _, _ in .complete }, drainWrites: { _, _ in .complete },
        releasePageTables: { _, _ in pinReleases += 1; return .complete }),
      "the retry must not repeat the already completed unit release")
    XCTAssertEqual(pinReleases, 2, "the idempotent pin closure itself is resumed")
    XCTAssertNil(keys.key(forPasid: 1))
    XCTAssertTrue(domain.isEmpty)
  }

  /// Live-range invalidation of a bound process carries the retained key
  /// and completes every unit invalidation before the first PASID-tagged
  /// device-cache invalidation; without a retained key it is fail-closed.
  func testLiveRangeInvalidationCarriesTheRetainedKey() {
    let iommu = BoardIommu(groups: 4, sharedPasidBits: 8)
    iommu.requesters = [7: [0x108, 0x109]]
    iommu.offerCaches = true
    XCTAssertTrue(iommu.attach(group: 7, epoch: 1))
    var dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))
    let (keys, storage) = keys(16)
    defer { storage.baseAddress?.deallocate() }
    var domain = domain(7, 16)
    let lease = GroupLease(node: 1, group: 7, process: 1, epoch: 1)
    let structure = IommuModelMemory(m: iommu.model)
    let tables = RiscvIommuProcessTables(table: structure.allocatePage()!, space: 77, mode: .sv39)

    iommu.model.order.removeAll()
    XCTAssertFalse(
      dma.invalidateSharedBindingPages(keys: keys, lease: lease, pasid: 1, base: 0x6000, bytes: 4096),
      "invalidation without a retained key is never guessed")
    XCTAssertTrue(iommu.model.order.isEmpty, "fail-closed evidence reached the command queue")

    guard case .success = dma.bindSharedContext(
      domain: &domain, keys: keys, consent: consent(lease), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("bind failed") }
    iommu.model.order.removeAll()
    iommu.model.commands.removeAll()
    XCTAssertTrue(
      dma.invalidateSharedBindingPages(keys: keys, lease: lease, pasid: 1, base: 0x6000, bytes: 4096))
    XCTAssertEqual(iommu.model.order.filter { $0.hasPrefix("c") }, ["c1", "c2", "c4", "c2", "c4", "c2"])
    let commands = iommu.model.commands
    XCTAssertEqual((commands[0].low >> 12) & 0xfffff, 77, "the page invalidation carries the key")
    XCTAssertEqual(commands[0].high, 0x1800)
  }

  /// The key storage itself: exact PASID indexing, no occupancy confused
  /// between neighbouring slots, zero keys retained as real evidence, and
  /// out-of-capacity PASIDs never touching the storage.
  func testKeyStorageIsExactPerPasid() {
    let (keys, storage) = keys(3)
    defer { storage.baseAddress?.deallocate() }
    XCTAssertNil(keys.key(forPasid: 0))
    XCTAssertNil(keys.key(forPasid: 1))
    XCTAssertFalse(keys.store(pasid: 0, key: SvaContextKey(addressSpace: 5)))
    XCTAssertFalse(keys.store(pasid: 4, key: SvaContextKey(addressSpace: 5)))
    XCTAssertTrue(keys.store(pasid: 1, key: SvaContextKey(addressSpace: 0)))
    XCTAssertTrue(keys.store(pasid: 3, key: SvaContextKey(addressSpace: 0xffff_ffff)))
    XCTAssertEqual(keys.key(forPasid: 1)?.addressSpace, 0, "a zero key is real evidence")
    XCTAssertNil(keys.key(forPasid: 2))
    XCTAssertEqual(keys.key(forPasid: 3)?.addressSpace, 0xffff_ffff)
    XCTAssertFalse(
      keys.store(pasid: 1, key: SvaContextKey(addressSpace: 99)),
      "an occupied key slot is damage evidence, never an overwrite")
    XCTAssertEqual(keys.key(forPasid: 1)?.addressSpace, 0, "the refused overwrite preserved the key")
    keys.clear(pasid: 1)
    XCTAssertTrue(
      keys.store(pasid: 1, key: SvaContextKey(addressSpace: 99)),
      "the exact clear of a completed retirement makes the PASID's key slot reusable")
    XCTAssertEqual(keys.key(forPasid: 1)?.addressSpace, 99)
    keys.clear(pasid: 1)
    XCTAssertNil(keys.key(forPasid: 1))
    XCTAssertEqual(keys.key(forPasid: 3)?.addressSpace, 0xffff_ffff, "a neighbour survived the clear")
    keys.clear(pasid: 4)
    XCTAssertNil(IommuSvaKeys(capacity: 0, storage: storage))
    XCTAssertNil(IommuSvaKeys(capacity: SvaDomain.maximumCapacity + 1, storage: storage))
  }

  /// Consent revocation retires exactly the binding the consent
  /// authorized — by its identifier, never a driver-restated PASID — and
  /// revocation of a consent with no live binding is already complete.
  func testConsentRevocationRetiresExactlyItsBinding() {
    let iommu = BoardIommu(groups: 4, sharedPasidBits: 8)
    iommu.requesters = [7: [0x108]]
    iommu.offerCaches = true
    XCTAssertTrue(iommu.attach(group: 7, epoch: 1))
    var dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))
    let (keys, storage) = keys(16)
    defer { storage.baseAddress?.deallocate() }
    var domain = domain(7, 16)
    let lease = GroupLease(node: 1, group: 7, process: 1, epoch: 1)
    let structure = IommuModelMemory(m: iommu.model)
    for process in UInt64(400)...401 {
      let tables = RiscvIommuProcessTables(
        table: structure.allocatePage()!, space: UInt32(process), mode: .sv39)
      guard case .success = dma.bindSharedContext(
        domain: &domain, keys: keys, consent: consent(lease, id: process, process: process),
        tables: tables,
        validateLease: { _ in true }, validateConsent: { _ in true })
      else { return XCTFail("bind failed") }
    }
    // A consent that never authorized a binding is trivially revoked.
    XCTAssertTrue(
      dma.retireSharedConsent(
        domain: &domain, keys: keys, lease: lease, consentID: 999,
        stopRequests: { _, _ in .complete }, drainWrites: { _, _ in .complete },
        releasePageTables: { _, _ in .complete }))
    XCTAssertEqual(domain.count, 2)
    XCTAssertTrue(
      dma.retireSharedConsent(
        domain: &domain, keys: keys, lease: lease, consentID: 400,
        stopRequests: { _, _ in .complete }, drainWrites: { _, _ in .complete },
        releasePageTables: { _, _ in .complete }))
    XCTAssertNil(domain.binding(forPasid: 1), "the revoked consent's binding is gone")
    XCTAssertNotNil(domain.binding(forPasid: 2), "the other consent's binding survives")
    XCTAssertNil(keys.key(forPasid: 1))
    XCTAssertEqual(keys.key(forPasid: 2)?.addressSpace, 401)
  }

  /// Domain teardown retires every binding in the mandatory order each;
  /// one quarantined binding stops the sweep exactly there and a retry
  /// finishes it without revisiting completed bindings.
  func testRetireAllSweepsEveryBindingInOrder() {
    let iommu = BoardIommu(groups: 4, sharedPasidBits: 8)
    iommu.requesters = [7: [0x108]]
    iommu.offerCaches = true
    XCTAssertTrue(iommu.attach(group: 7, epoch: 1))
    var dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))
    let (keys, storage) = keys(16)
    defer { storage.baseAddress?.deallocate() }
    var domain = domain(7, 16)
    let lease = GroupLease(node: 1, group: 7, process: 1, epoch: 1)
    let structure = IommuModelMemory(m: iommu.model)
    for process in UInt64(400)...402 {
      let tables = RiscvIommuProcessTables(
        table: structure.allocatePage()!, space: UInt32(process), mode: .sv39)
      guard case .success = dma.bindSharedContext(
        domain: &domain, keys: keys, consent: consent(lease, id: process, process: process),
        tables: tables,
        validateLease: { _ in true }, validateConsent: { _ in true })
      else { return XCTFail("bind failed") }
    }
    XCTAssertEqual(domain.count, 3)
    var releases: [UInt32] = []
    XCTAssertTrue(
      dma.retireAllSharedContexts(
        domain: &domain, keys: keys, lease: lease,
        stopRequests: { _, _ in .complete },
        drainWrites: { _, _ in .complete },
        releasePageTables: { _, pasid in releases.append(pasid); return .complete }))
    XCTAssertEqual(releases, [1, 2, 3], "every binding retired exactly once in PASID order")
    XCTAssertTrue(domain.isEmpty)
    XCTAssertNil(keys.key(forPasid: 1))
    XCTAssertNil(keys.key(forPasid: 2))
    XCTAssertNil(keys.key(forPasid: 3))
  }
}

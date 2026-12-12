import Foundation
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject
import XCTest

/// The enablement gate at the composition boundary (Tarwin §13.12,
/// DeviceKit.md §10.1): a bind reaches the translation unit only behind
/// recorded ATS/PRI/PASID enablement of the exact live lease, the enabled
/// width bounds the kernel-chosen PASID, and teardown of the feature is
/// fenced while any binding of the node still exists.
final class IommuSvaAtsGateTests: XCTestCase {
  private func keys(_ capacity: Int) -> (IommuSvaKeys, UnsafeMutableRawBufferPointer) {
    let bytes = IommuSvaKeys.storageBytes(capacity: capacity)!
    let storage = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16), count: bytes)
    return (IommuSvaKeys(capacity: capacity, storage: storage)!, storage)
  }

  private func consent(_ lease: GroupLease, id: UInt64 = 11, process: UInt64 = 400)
    -> SvaConsentProof
  {
    SvaConsentProof(id: id, process: process, lease: lease)!
  }

  private func processTables(_ structure: IommuModelMemory, space: UInt32)
    -> RiscvIommuProcessTables
  {
    let root = structure.allocatePage()!
    let middle = structure.allocatePage()!
    let leaf = structure.allocatePage()!
    let frame = structure.allocatePage()!
    structure.m.words[root] = ((middle >> 12) << 10) | 1
    structure.m.words[middle] = ((leaf >> 12) << 10) | 1
    structure.m.words[leaf + 3 * 8] = ((frame >> 12) << 10) | 1 | 2 | (1 << 4) | (1 << 6)
    return RiscvIommuProcessTables(table: root, space: space, mode: .sv39)
  }

  /// A function whose SVA features were never enabled is refused before
  /// authority runs and reaches no hardware; enablement of the exact live
  /// lease admits the same consent, and the independent architectural
  /// model proves the install.
  func testBindIsRefusedWithoutEnablementAndAdmittedBehindIt() {
    let iommu = BoardIommu(groups: 4, sharedPasidBits: 8)
    iommu.requesters = [7: [0x108]]
    XCTAssertTrue(iommu.attach(group: 7, epoch: 1))
    var dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))
    let (keys, storage) = keys(16)
    defer { storage.baseAddress?.deallocate() }
    var domain = SvaDomain(group: 7, capacity: 16)!
    let lease = GroupLease(node: 1, group: 7, process: 1, epoch: 1)
    let structure = IommuModelMemory(m: iommu.model)
    let tables = processTables(structure, space: 61)
    var gate = SvaEnablementGate(capacity: 8)!

    // No enablement recorded: even an exact consent of the live lease is
    // fail-closed, and the install never runs.
    guard case .failure(.deviceSvaNotEnabled) = dma.bindSharedContext(
      domain: &domain, keys: keys, gate: gate, consent: consent(lease), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("a bind without enablement was admitted") }
    XCTAssertNil(
      iommu.model.reach(0x108, 0x3000, write: false, process: 1),
      "a refused bind installed a context")
    XCTAssertNil(keys.key(forPasid: 1), "a refused bind retained a key")

    // Enablement of another node does not admit this lease.
    XCTAssertTrue(
      gate.enable(
        lease: GroupLease(node: 2, group: 7, process: 1, epoch: 1),
        translationUnitShift: 12, pasidWidthBits: 8))
    guard case .failure(.deviceSvaNotEnabled) = dma.bindSharedContext(
      domain: &domain, keys: keys, gate: gate, consent: consent(lease), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("another node's enablement admitted this lease") }

    // Neither does the same node's evidence under another lease: the dead
    // epoch's record is never this lease's enablement. Because differing
    // evidence is never overwritten, the dead epoch's record is torn down
    // with its exact lease before this lease's enablement can exist.
    XCTAssertTrue(
      gate.enable(
        lease: GroupLease(node: 1, group: 7, process: 1, epoch: 9),
        translationUnitShift: 12, pasidWidthBits: 8))
    guard case .failure(.deviceSvaNotEnabled) = dma.bindSharedContext(
      domain: &domain, keys: keys, gate: gate, consent: consent(lease), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("another lease's enablement admitted this lease") }
    XCTAssertEqual(
      gate.disable(
        lease: GroupLease(node: 1, group: 7, process: 1, epoch: 9), bindingsLive: false),
      .disabled)

    // The exact live lease's completed enablement admits the bind; the
    // install is visible only to the architectural model, not to the
    // composition's own belief.
    XCTAssertTrue(gate.enable(lease: lease, translationUnitShift: 12, pasidWidthBits: 8))
    guard case .success(let binding) = dma.bindSharedContext(
      domain: &domain, keys: keys, gate: gate, consent: consent(lease), tables: tables,
      validateLease: { $0 == lease }, validateConsent: { $0.id == 11 })
    else { return XCTFail("an enabled exact lease was refused") }
    XCTAssertEqual(binding.pasid, 1)
    XCTAssertNotNil(
      iommu.model.reach(0x108, 0x3000, write: false, process: 1),
      "the admitted bind never reached the translation unit")
  }

  /// The width the device was enabled with bounds the kernel-chosen PASID
  /// at the exact install step: a domain whose free PASID exceeds the
  /// enabled width fails the attach rather than installing a context the
  /// device cannot name.
  func testTheEnabledWidthBoundsTheChosenPasid() {
    let iommu = BoardIommu(groups: 4, sharedPasidBits: 20)
    iommu.requesters = [7: [0x108]]
    XCTAssertTrue(iommu.attach(group: 7, epoch: 1))
    var dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))
    let (keys, storage) = keys(16)
    defer { storage.baseAddress?.deallocate() }
    // Two bindings: the first takes PASID 1, so the second is offered
    // PASID 2 — outside a one-bit width, which carries only PASIDs 0...1
    // and zero is never a binding.
    var domain = SvaDomain(group: 7, capacity: 16)!
    let lease = GroupLease(node: 1, group: 7, process: 1, epoch: 1)
    let structure = IommuModelMemory(m: iommu.model)
    let tables = processTables(structure, space: 62)
    var gate = SvaEnablementGate(capacity: 8)!
    XCTAssertTrue(gate.enable(lease: lease, translationUnitShift: 12, pasidWidthBits: 1))

    guard case .success = dma.bindSharedContext(
      domain: &domain, keys: keys, gate: gate, consent: consent(lease), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("a PASID inside the width was refused") }
    guard case .failure(.attachFailed) = dma.bindSharedContext(
      domain: &domain, keys: keys, gate: gate, consent: consent(lease, id: 12, process: 401),
      tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("a PASID outside the enabled width was installed") }
    XCTAssertNil(keys.key(forPasid: 2), "a refused install retained a key")
    XCTAssertNil(
      iommu.model.reach(0x108, 0x3000, write: false, process: 2),
      "a PASID outside the width reached the process tables")
    // The surviving binding is undisturbed.
    XCTAssertNotNil(iommu.model.reach(0x108, 0x3000, write: false, process: 1))
  }

  /// Feature teardown is fenced exactly: while a binding of the node
  /// exists in any phase the enablement evidence survives, and only after
  /// the completed retirement does the exact lease's disable erase it —
  /// after which no new bind of the dead feature is admitted even though
  /// the consent surface would still pass it.
  func testTeardownIsFencedUntilRetirementCompletes() {
    let iommu = BoardIommu(groups: 4, sharedPasidBits: 8)
    iommu.requesters = [7: [0x108]]
    iommu.offerCaches = true
    XCTAssertTrue(iommu.attach(group: 7, epoch: 1))
    var dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))
    let (keys, storage) = keys(16)
    defer { storage.baseAddress?.deallocate() }
    var domain = SvaDomain(group: 7, capacity: 16)!
    let lease = GroupLease(node: 1, group: 7, process: 1, epoch: 1)
    let structure = IommuModelMemory(m: iommu.model)
    let tables = processTables(structure, space: 63)
    var gate = SvaEnablementGate(capacity: 8)!
    XCTAssertTrue(gate.enable(lease: lease, translationUnitShift: 12, pasidWidthBits: 8))
    guard case .success = dma.bindSharedContext(
      domain: &domain, keys: keys, gate: gate, consent: consent(lease), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("bind failed") }

    // While the binding lives, disablement is refused and the evidence
    // keeps admitting nothing new only because the domain is full of the
    // process, not because the feature died.
    XCTAssertEqual(gate.disable(lease: lease, bindingsLive: true), .bindingsLive)
    XCTAssertTrue(gate.isEnabled(node: 1))

    // An uncertain retirement step quarantines the binding; the fence
    // holds exactly as long as that quarantine does.
    var drainAttempts = 0
    let incomplete = dma.retireSharedContext(
      domain: &domain, keys: keys, lease: lease, pasid: 1,
      stopRequests: { _, _ in .complete },
      drainWrites: { _, _ in
        drainAttempts += 1
        return drainAttempts == 1 ? .uncertain : .complete
      },
      releasePageTables: { _, _ in .complete })
    XCTAssertFalse(incomplete)
    XCTAssertEqual(gate.disable(lease: lease, bindingsLive: true), .bindingsLive)
    XCTAssertTrue(gate.isEnabled(node: 1), "a quarantined binding lost its enablement")

    // The retried retirement completes; now the composition reports no
    // live bindings and the exact lease erases the evidence.
    XCTAssertTrue(
      dma.retireSharedContext(
        domain: &domain, keys: keys, lease: lease, pasid: 1,
        stopRequests: { _, _ in .complete },
        drainWrites: { _, _ in .complete },
        releasePageTables: { _, _ in .complete }))
    XCTAssertTrue(domain.isEmpty)
    XCTAssertEqual(gate.disable(lease: lease, bindingsLive: false), .disabled)
    XCTAssertFalse(gate.isEnabled(node: 1))

    // With the feature disabled, the same consent surface admits nothing.
    guard case .failure(.deviceSvaNotEnabled) = dma.bindSharedContext(
      domain: &domain, keys: keys, gate: gate, consent: consent(lease, id: 13, process: 402),
      tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("a bind behind disabled features was admitted") }
  }

  /// A driver restart's new epoch re-enables under its own lease; the
  /// dead epoch's teardown cannot erase the replacement's evidence and
  /// the replacement's bindings install under the exact new lease.
  func testRestartReEnablesUnderTheNewEpoch() {
    let iommu = BoardIommu(groups: 4, sharedPasidBits: 8)
    iommu.requesters = [7: [0x108]]
    XCTAssertTrue(iommu.attach(group: 7, epoch: 1))
    var dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))
    let (keys, storage) = keys(16)
    defer { storage.baseAddress?.deallocate() }
    var domain = SvaDomain(group: 7, capacity: 16)!
    let dead = GroupLease(node: 1, group: 7, process: 1, epoch: 1)
    let live = GroupLease(node: 1, group: 7, process: 2, epoch: 2)
    let structure = IommuModelMemory(m: iommu.model)
    let tables = processTables(structure, space: 64)
    var gate = SvaEnablementGate(capacity: 8)!

    // The restart composition moves the group's translation attachment to
    // the replacement epoch before any new binding: nothing was installed
    // under the dead epoch, so the detachment completes and the live
    // epoch carries every later install.
    var unit = iommu.unit
    XCTAssertTrue(iommu.domains.detach(group: 7, unit: &unit))
    XCTAssertTrue(iommu.attach(group: 7, epoch: 2))
    dma = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: Board()))

    // The dead instance's enablement is torn down with its lease; the
    // replacement's enablement is a new record under its own exact lease.
    XCTAssertTrue(gate.enable(lease: dead, translationUnitShift: 12, pasidWidthBits: 8))
    XCTAssertEqual(gate.disable(lease: dead, bindingsLive: false), .disabled)
    XCTAssertTrue(gate.enable(lease: live, translationUnitShift: 12, pasidWidthBits: 8))
    // The dead instance's late duplicate teardown reaches nothing.
    XCTAssertEqual(gate.disable(lease: dead, bindingsLive: false), .leaseMismatch)
    XCTAssertTrue(gate.isEnabled(node: 1))

    // The replacement epoch's consent binds; the dead epoch's consent is
    // refused even though its enablement once existed for the same node.
    guard case .failure(.deviceSvaNotEnabled) = dma.bindSharedContext(
      domain: &domain, keys: keys, gate: gate, consent: consent(dead), tables: tables,
      validateLease: { _ in true }, validateConsent: { _ in true })
    else { return XCTFail("the dead epoch inherited the replacement's enablement") }
    guard case .success(let binding) = dma.bindSharedContext(
      domain: &domain, keys: keys, gate: gate, consent: consent(live), tables: tables,
      validateLease: { $0 == live }, validateConsent: { _ in true })
    else { return XCTFail("the replacement epoch was refused") }
    XCTAssertEqual(binding.pasid, 1)
    XCTAssertNotNil(iommu.model.reach(0x108, 0x3000, write: false, process: 1))
  }
}

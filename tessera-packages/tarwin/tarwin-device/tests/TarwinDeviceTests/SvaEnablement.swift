import TarwinDevice
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The enablement gate's own contract (Tarwin §13.12, DeviceKit.md §10.1):
/// exact-lease recording, idempotent completion, refusal to overwrite or
/// erase another lease's evidence, the bindings-live teardown fence and
/// width-exact bind admission.
final class SvaEnablementTests: XCTestCase {
  private func nodeLease(_ node: UInt64, epoch: UInt64 = 1) -> GroupLease {
    GroupLease(node: node, group: 7, process: 50, epoch: epoch)
  }

  private func makeGate(capacity: Int = 4) -> SvaEnablementGate {
    guard let gate = SvaEnablementGate(capacity: capacity) else {
      fatalError("gate construction")
    }
    return gate
  }

  func testEnablementIsRecordedAndAdmitsInsideTheExactWidth() {
    var gate = makeGate()
    let lease = nodeLease(3)
    XCTAssertTrue(gate.enable(lease: lease, translationUnitShift: 12, pasidWidthBits: 8))
    XCTAssertTrue(gate.isEnabled(node: 3))
    XCTAssertEqual(
      gate.evidence(forNode: 3),
      SvaEnablement(lease: lease, translationUnitShift: 12, pasidWidthBits: 8))

    // PASIDs 1...255 fit an 8-bit width; zero never does and 256 is the
    // first value outside it.
    XCTAssertTrue(gate.admits(lease: lease, pasid: 1))
    XCTAssertTrue(gate.admits(lease: lease, pasid: 255))
    XCTAssertFalse(gate.admits(lease: lease, pasid: 256))
    XCTAssertFalse(gate.admits(lease: lease, pasid: 0))
  }

  func testRefusesMalformedEnablement() {
    var gate = makeGate()
    XCTAssertFalse(gate.enable(lease: nodeLease(3), translationUnitShift: 11, pasidWidthBits: 8))
    XCTAssertFalse(gate.enable(lease: nodeLease(3), translationUnitShift: 44, pasidWidthBits: 8))
    XCTAssertFalse(gate.enable(lease: nodeLease(3), translationUnitShift: 12, pasidWidthBits: 0))
    XCTAssertFalse(gate.enable(lease: nodeLease(3), translationUnitShift: 12, pasidWidthBits: 21))
    XCTAssertFalse(gate.isEnabled(node: 3), "refused enablement left evidence behind")
  }

  func testRecordingIsIdempotentOnlyForIdenticalEvidence() {
    var gate = makeGate()
    let lease = nodeLease(3)
    XCTAssertTrue(gate.enable(lease: lease, translationUnitShift: 12, pasidWidthBits: 8))
    // The serialized enable operation's retry is the same completion.
    XCTAssertTrue(gate.enable(lease: lease, translationUnitShift: 12, pasidWidthBits: 8))
    // Different evidence never overwrites what live translations depend on.
    XCTAssertFalse(gate.enable(lease: lease, translationUnitShift: 16, pasidWidthBits: 8))
    XCTAssertFalse(gate.enable(lease: lease, translationUnitShift: 12, pasidWidthBits: 10))
    XCTAssertFalse(gate.enable(lease: nodeLease(3, epoch: 2), translationUnitShift: 12, pasidWidthBits: 8))
    XCTAssertEqual(gate.evidence(forNode: 3)?.pasidWidthBits, 8)
    XCTAssertEqual(gate.evidence(forNode: 3)?.translationUnitShift, 12)
  }

  func testAdmissionRequiresTheExactLease() {
    var gate = makeGate()
    XCTAssertTrue(gate.enable(lease: nodeLease(3), translationUnitShift: 12, pasidWidthBits: 8))
    // A restarted driver's new epoch never inherits the dead instance's
    // enablement; other groups, processes and nodes likewise.
    XCTAssertFalse(gate.admits(lease: nodeLease(3, epoch: 2), pasid: 1))
    XCTAssertFalse(gate.admits(lease: GroupLease(node: 3, group: 8, process: 50, epoch: 1), pasid: 1))
    XCTAssertFalse(gate.admits(lease: GroupLease(node: 3, group: 7, process: 51, epoch: 1), pasid: 1))
    XCTAssertFalse(gate.admits(lease: nodeLease(4), pasid: 1))
  }

  func testAbsentEnablementIsFailClosed() {
    let gate = makeGate()
    XCTAssertNil(gate.evidence(forNode: 99))
    XCTAssertFalse(gate.admits(lease: nodeLease(99), pasid: 1))
    XCTAssertFalse(gate.isEnabled(node: 99))
  }

  func testDisableRequiresExactLeaseAndNoLiveBindings() {
    var gate = makeGate()
    let live = nodeLease(3)
    XCTAssertTrue(gate.enable(lease: live, translationUnitShift: 12, pasidWidthBits: 8))

    // A dead instance's late teardown cannot erase the replacement's
    // enablement, however often retried.
    XCTAssertEqual(gate.disable(lease: nodeLease(3, epoch: 2), bindingsLive: false), .leaseMismatch)
    XCTAssertTrue(gate.isEnabled(node: 3))

    // While any binding of the node is bound, retiring or quarantined the
    // evidence stays, because the device cache may still translate
    // through it.
    XCTAssertEqual(gate.disable(lease: live, bindingsLive: true), .bindingsLive)
    XCTAssertTrue(gate.isEnabled(node: 3))
    XCTAssertTrue(gate.admits(lease: live, pasid: 1))

    // With bindings retired the exact lease erases the record.
    XCTAssertEqual(gate.disable(lease: live, bindingsLive: false), .disabled)
    XCTAssertFalse(gate.isEnabled(node: 3))
    XCTAssertNil(gate.evidence(forNode: 3))
    XCTAssertFalse(gate.admits(lease: live, pasid: 1), "erased evidence still admitted")

    // Teardown of an already-disabled function is the terminal state.
    XCTAssertEqual(gate.disable(lease: live, bindingsLive: false), .alreadyDisabled)
  }

  func testSlotsAreReusedAcrossNodesAndCapacityIsExact() {
    var gate = makeGate(capacity: 2)
    XCTAssertTrue(gate.enable(lease: nodeLease(1), translationUnitShift: 12, pasidWidthBits: 8))
    XCTAssertTrue(gate.enable(lease: nodeLease(2), translationUnitShift: 12, pasidWidthBits: 8))
    // A full gate refuses rather than dropping another node's evidence.
    XCTAssertFalse(gate.enable(lease: nodeLease(3), translationUnitShift: 12, pasidWidthBits: 8))
    XCTAssertFalse(gate.isEnabled(node: 3))

    XCTAssertEqual(gate.disable(lease: nodeLease(1), bindingsLive: false), .disabled)
    XCTAssertTrue(gate.enable(lease: nodeLease(3), translationUnitShift: 12, pasidWidthBits: 8))
    XCTAssertTrue(gate.isEnabled(node: 3))
    // The surviving record is undisturbed by its neighbour's churn.
    XCTAssertTrue(gate.admits(lease: nodeLease(2), pasid: 1))
  }

  func testManyNodesProbeExactly() {
    var gate = makeGate(capacity: 64)
    for node in 1...64 {
      XCTAssertTrue(
        gate.enable(lease: nodeLease(UInt64(node)), translationUnitShift: 12, pasidWidthBits: 20),
        "node \(node)")
    }
    for node in 1...64 {
      XCTAssertTrue(gate.admits(lease: nodeLease(UInt64(node)), pasid: (1 << 20) - 1), "node \(node)")
      XCTAssertFalse(gate.admits(lease: nodeLease(UInt64(node), epoch: 9), pasid: 1), "node \(node)")
    }
    XCTAssertFalse(gate.enable(lease: nodeLease(65), translationUnitShift: 12, pasidWidthBits: 1))
    // Erasing every other node leaves the survivors exact.
    for node in stride(from: 2, through: 64, by: 2) {
      XCTAssertEqual(gate.disable(lease: nodeLease(UInt64(node)), bindingsLive: false), .disabled)
    }
    for node in 1...64 {
      XCTAssertEqual(gate.isEnabled(node: UInt64(node)), node % 2 == 1, "node \(node)")
    }
  }

  /// Bind admission is the SVA hot path: every install probes the gate.
  /// The probe must stay indexed as unrelated functions enable SVA, never
  /// a scan of the machine's inventory.
  func testGateProbesStayFlatBesideUnrelatedEnablements() {
    func measure(population: UInt64, iterations: Int) -> UInt64 {
      guard var gate = SvaEnablementGate(capacity: SvaEnablementGate.maximumCapacity)
      else { fatalError("maximum gate capacity was not accepted") }
      let target = population + 10_000
      for node in 1...population {
        let lease = GroupLease(node: node, group: 7, process: 50, epoch: 1)
        if !gate.enable(lease: lease, translationUnitShift: 12, pasidWidthBits: 8) {
          fatalError("population setup did not fit")
        }
      }
      let live = GroupLease(node: target, group: 7, process: 50, epoch: 1)
      if !gate.enable(lease: live, translationUnitShift: 12, pasidWidthBits: 8) {
        fatalError("target setup did not fit")
      }

      var best = UInt64.max
      for _ in 0..<5 {
        var time = timespec()
        clock_gettime(CLOCK_MONOTONIC, &time)
        let start = UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
        for _ in 0..<iterations {
          if !gate.admits(lease: live, pasid: 200) { fatalError("indexed probe missed") }
          if gate.admits(lease: live, pasid: 256) { fatalError("width boundary moved") }
          if gate.evidence(forNode: target) == nil { fatalError("evidence probe missed") }
          if gate.isEnabled(node: target + 1) { fatalError("absent node read as enabled") }
        }
        clock_gettime(CLOCK_MONOTONIC, &time)
        best = min(
          best,
          UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec) - start)
      }
      return best
    }

    let iterations = 256
    let small = measure(population: 16, iterations: iterations)
    let large = measure(population: 1_000, iterations: iterations)
    print("SVA enablement gate benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 2_000_000,
      "gate probes grew with unrelated enablement population")
  }

  func testConstructionValidation() {
    // Noncopyable evidence cannot be handed to XCTAssertNil; nil-match the
    // optionals instead.
    if case nil = SvaEnablementGate(capacity: 0) {} else { XCTFail("zero capacity constructed") }
    if case nil = SvaEnablementGate(capacity: SvaEnablementGate.maximumCapacity + 1) {
    } else {
      XCTFail("oversized capacity constructed")
    }
    // Undersized or misaligned caller storage is refused.
    let bytes = SvaEnablementGate.storageBytes(capacity: 4)!
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes + 16, alignment: 16)
    defer { storage.deallocate() }
    if case nil = SvaEnablementGate(
      capacity: 4, storage: UnsafeMutableRawBufferPointer(start: storage.baseAddress, count: 4))
    {
    } else {
      XCTFail("undersized storage constructed a gate")
    }
    if case nil = SvaEnablementGate(capacity: 4, storage: storage) {
      XCTFail("exactly sized storage was refused")
    }
  }
}

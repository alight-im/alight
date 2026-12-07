import TarwinObject
import XCTest

@testable import TarwinGPU

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func nanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// Runs `iterations` of `step` in batches and requires the cheapest late
/// batch to cost no more than three times the cheapest early one.
private func flat(
  _ label: String, iterations: Int = 20000, batch: Int = 2000, _ step: (Int) -> Bool
) {
  var times: [UInt64] = []
  var failures = 0
  var start = nanoseconds()
  for iteration in 0..<iterations {
    if !step(iteration) { failures &+= 1 }
    if (iteration + 1) % batch == 0 {
      let end = nanoseconds()
      times.append(end - start)
      start = end
    }
  }
  XCTAssertEqual(failures, 0, label)
  let half = times.count / 2
  guard let first = times[1..<half].min(), let second = times[half...].min() else {
    return XCTFail(label)
  }
  print("\(label): \(Double(second) / Double(batch)) ns per operation; batches \(times)")
  XCTAssertLessThanOrEqual(second, first * 3, "\(label) grew from \(first) to \(second) ns")
}

/// Output-protection admission sits on every protected present, program
/// proofs on every command naming a program, and recovery indication on the
/// device-reset path. None may cost more with history or population.
final class GpuProtectionProgramRecoveryScaleBenchmarkTests: XCTestCase {
  func testProtectedPresentCostDoesNotGrowWithLinkHistory() {
    protectedPresentationFixture { client, tree, _, adapter, context, protected, _, _, _ in
      connectorSlots(1024) { storage in
        guard var links = GpuOutputProtectionRegistry(slots: storage) else { return XCTFail() }
        var tickets: [UInt64] = []
        for connector in 1...1023 {
          guard let ticket = links.register(adapter: adapter, connector: UInt64(connector))
          else { return XCTFail() }
          tickets.append(ticket)
        }
        flat("gpu protected present register+renegotiate+admit+latch+remove") { iteration in
          let busy = tickets[iteration % tickets.count]
          guard let ticket = links.register(adapter: adapter, connector: 5000),
            links.report(ticket, device: 55, slotEpoch: 77, state: .protected(level: 2)),
            links.report(busy, device: 55, slotEpoch: 77, state: .protected(level: 1)),
            links.report(busy, device: 55, slotEpoch: 77, state: .unprotected),
            let frame = links.admit(
              connector: ticket, context: context, resource: protected, requiredLevel: 2,
              client: client, tree: tree),
            links.stillProtected(frame), links.takeChange(ticket) != nil
          else { return false }
          return links.remove(ticket, scanoutDrained: { true })
        }
      }
    }
  }

  func testProgramAdmissionAndUseCostDoesNotGrowWithHistory() {
    protectedPresentationFixture(operations: GpuOperationClass.render | GpuOperationClass.compute) {
      client, tree, _, adapter, context, _, _, _, allocation in
      programSlots(1024) { storage in
        guard var programs = GpuProgramRegistry(slots: storage),
          let family = GpuAdapterFamily(adapter: adapter, family: 6, revision: 2, engines: 1)
        else { return XCTFail() }
        for _ in 0..<1023 {
          guard
            programs.admit(
              context: context, family: family, evidence: programEvidence(debugInformation: true),
              allocation: allocation, operation: GpuOperationClass.compute, client: client,
              tree: tree) != nil
          else { return XCTFail() }
        }
        flat("gpu program admit+proof+inspection+remove") { _ in
          guard
            let program = programs.admit(
              context: context, family: family, evidence: programEvidence(debugInformation: true),
              allocation: allocation, operation: GpuOperationClass.compute, client: client,
              tree: tree),
            programs.proof(
              for: program.program, context: context, engine: 1, client: client, tree: tree)
              != nil,
            programs.inspectionProof(
              for: program.program, context: context,
              inspector: .owner(context.process)) != nil
          else { return false }
          return programs.remove(program.program, referencesDrained: { true })
        }
      }
    }
  }

  func testRecoveryCostDoesNotDependOnContextPopulation() {
    struct Ready: GpuRecoveryEvidence {
      mutating func complete(_ stage: GpuRecoveryStage) -> Bool { true }
    }
    // The same recovery of two contexts, beside 2 and beside 4094 enrolled
    // bystanders that withdrew before it began, and across growing epoch
    // history.
    func measure(population: Int) -> UInt64 {
      let members = UnsafeMutableBufferPointer<GpuRecoveryMember>.allocate(capacity: 4096)
      members.initialize(repeating: GpuRecoveryMember())
      defer {
        members.deinitialize()
        members.deallocate()
      }
      guard
        let adapter = GpuAdapterFacts(
          adapter: 44, device: 55, slotEpoch: 1,
          supportedOperations: GpuOperationClass.render, capabilities: 0, replacing: false),
        var r = GpuDeviceRecovery(adapter: adapter, members: members)
      else {
        XCTFail()
        return 0
      }
      var ready = Ready()
      var best = UInt64.max
      for round in 0..<200 {
        let epoch = UInt64(round + 1)
        // Bystanders of this epoch are never indicated: the rebind withdraws
        // them all at once.
        for context in 2..<population { _ = r.enroll(context: context, epoch: epoch) }
        guard r.enroll(context: 0, epoch: epoch), r.enroll(context: 1, epoch: epoch) else {
          XCTFail()
          return 0
        }
        for context in 2..<population { _ = r.withdraw(context: context) }
        for context in 2..<population { _ = r.enroll(context: context, epoch: epoch) }
        for context in 2..<population { _ = r.withdraw(context: context) }
        let start = nanoseconds()
        guard r.begin(scope: .device, reconstructible: true),
          r.indicate(context: 0) == .reset, r.indicate(context: 1) == .reset,
          r.advance(evidence: &ready) == .rebind, r.rebind(newEpoch: epoch + 1),
          !r.acceptsWork(context: 0, epoch: epoch + 1)
        else {
          XCTFail("recovery round \(round) failed")
          return 0
        }
        best = min(best, nanoseconds() - start)
      }
      return best
    }
    let small = measure(population: 4)
    let large = measure(population: 4096)
    print("gpu device recovery of 2 contexts: \(small) ns beside 2, \(large) ns beside 4094")
    XCTAssertLessThanOrEqual(large, max(small, 200) * 4)

    // Rebind withdraws every context of the old epoch without visiting it.
    func rebind(population: Int) -> UInt64 {
      let members = UnsafeMutableBufferPointer<GpuRecoveryMember>.allocate(capacity: 4096)
      members.initialize(repeating: GpuRecoveryMember())
      defer {
        members.deinitialize()
        members.deallocate()
      }
      guard
        let adapter = GpuAdapterFacts(
          adapter: 44, device: 55, slotEpoch: 1,
          supportedOperations: GpuOperationClass.render, capabilities: 0, replacing: false),
        var r = GpuDeviceRecovery(adapter: adapter, members: members)
      else { return 0 }
      var ready = Ready()
      var best = UInt64.max
      for round in 0..<100 {
        let epoch = UInt64(round + 1)
        for context in 0..<population { _ = r.enroll(context: context, epoch: epoch) }
        _ = r.begin(scope: .device, reconstructible: false)
        for context in 0..<population { _ = r.indicate(context: context) }
        let start = nanoseconds()
        guard r.advance(evidence: &ready) == .rebind, r.rebind(newEpoch: epoch + 1) else {
          XCTFail()
          return 0
        }
        best = min(best, nanoseconds() - start)
        XCTAssertFalse(r.acceptsWork(context: population - 1, epoch: epoch + 1))
      }
      return best
    }
    let few = rebind(population: 2)
    let many = rebind(population: 4096)
    print("gpu device rebind: \(few) ns with 2 contexts, \(many) ns with 4096")
    XCTAssertLessThanOrEqual(many, max(few, 200) * 4)
  }
}

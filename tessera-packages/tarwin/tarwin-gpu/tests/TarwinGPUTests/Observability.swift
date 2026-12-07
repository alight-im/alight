import TarwinObject
import XCTest

@testable import TarwinGPU

private func bit(_ index: UInt32) -> UInt64 {
  guard let bit = TarwinEntitlement.kmetal(index) else { fatalError("bad entitlement") }
  return bit
}

func counterSlots<T>(
  _ count: Int, _ body: (UnsafeMutableBufferPointer<GpuCounterSlot>) -> T
) -> T {
  let slots = UnsafeMutableBufferPointer<GpuCounterSlot>.allocate(capacity: count)
  slots.initialize(repeating: GpuCounterSlot())
  defer {
    slots.deinitialize()
    slots.deallocate()
  }
  return body(slots)
}

/// A process holding `entitlements`, a context registry of `contexts` slots
/// and an adapter that supports render.
func counterFixture(
  entitlements: UInt64, contexts count: Int = 2,
  _ body: (
    inout ProcessExecution, inout JobTree, JobKey, ProcessKey, GpuAdapterFacts,
    inout GpuContextRegistry
  ) -> Void
) {
  accounting(entitlements: entitlements, executableEntitlements: entitlements) {
    client, _, tree, child, sibling, _ in
    var storage = [GpuContextSlot](repeating: GpuContextSlot(), count: count)
    storage.withUnsafeMutableBufferPointer { slots in
      guard var contexts = GpuContextRegistry(slots: slots),
        let adapter = GpuAdapterFacts(
          adapter: 44, device: 55, slotEpoch: 77,
          supportedOperations: GpuOperationClass.render | GpuOperationClass.performance,
          capabilities: 0, replacing: false)
      else { return XCTFail("setup rejected") }
      body(&client, &tree, child, sibling, adapter, &contexts)
    }
  }
}

final class GpuCounterTests: XCTestCase {
  private let profiler = bit(0) | bit(6)

  func testContextScopeNeedsHardwareIsolationAndIsNeverWidened() {
    counterFixture(entitlements: profiler) { client, tree, _, _, adapter, contexts in
      counterSlots(2) { storage in
        guard var counters = GpuCounterRegistry(slots: storage),
          let context = contexts.create(
            client: client, tree: tree, adapter: adapter,
            operations: GpuOperationClass.render | GpuOperationClass.performance),
          let renderOnly = contexts.create(
            client: client, tree: tree, adapter: adapter, operations: GpuOperationClass.render),
          let capability = GpuCounterCapability(
            adapter: adapter, contextSets: 0b001, adapterSets: 0b111),
          let newer = GpuAdapterFacts(
            adapter: 44, device: 55, slotEpoch: 78,
            supportedOperations: GpuOperationClass.render, capabilities: 0, replacing: false),
          let stale = GpuCounterCapability(adapter: newer, contextSets: 0b001, adapterSets: 0b111)
        else { return XCTFail("setup rejected") }
        XCTAssertNil(GpuCounterCapability(adapter: adapter, contextSets: 0, adapterSets: 0))
        func open(
          _ scope: GpuCounterScope, _ sets: UInt64, _ facts: GpuCounterCapability? = nil,
          adapterWideAuthority: Bool = true
        ) -> GpuCounterProof? {
          counters.open(
            context: context, capability: facts ?? capability, scope: scope, sets: sets,
            adapterWideAuthority: adapterWideAuthority, client: client, tree: tree)
        }
        XCTAssertNil(
          counters.open(
            context: renderOnly, capability: capability, scope: .context, sets: 0b001,
            adapterWideAuthority: true, client: client, tree: tree),
          "a context without the performance class opened counters")
        XCTAssertNil(
          open(.adapter, 0b110, adapterWideAuthority: false),
          "adapter-wide counters opened without the broader profiling authority")
        XCTAssertNil(open(.context, 0b010), "a set the hardware cannot isolate was context scoped")
        XCTAssertNil(open(.context, 0b011))
        XCTAssertNil(open(.context, 0))
        XCTAssertNil(open(.adapter, 0b1000), "an absent counter set was opened")
        XCTAssertNil(open(.context, 0b001, stale), "facts of another epoch opened a session")
        XCTAssertEqual(counters.count, 0)
        guard let session = open(.context, 0b001) else { return XCTFail("isolated set refused") }
        XCTAssertEqual(session.scope, .context)
        XCTAssertNil(open(.adapter, 0b111), "a context held two sessions")
        XCTAssertNil(
          counters.proof(
            for: session.session, context: context, sets: 0b011,
            adapterWideAuthority: true, client: client, tree: tree),
          "a context session read a set outside it")
        XCTAssertNotNil(
          counters.proof(
            for: session.session, context: context, sets: 0b001,
            adapterWideAuthority: true, client: client, tree: tree))
        XCTAssertTrue(counters.close(session.session, isolated: { true }))
        guard let wide = open(.adapter, 0b110) else { return XCTFail("adapter session refused") }
        XCTAssertEqual(wide.scope, .adapter)
        XCTAssertNotEqual(wide.session, session.session)
        XCTAssertNil(
          counters.proof(
            for: wide.session, context: context, sets: 0b110,
            adapterWideAuthority: false, client: client, tree: tree),
          "adapter-wide state remained readable without the broader authority")
        XCTAssertNotNil(
          counters.proof(
            for: wide.session, context: context, sets: 0b110,
            adapterWideAuthority: true, client: client, tree: tree))
        XCTAssertNil(
          counters.proof(
            for: session.session, context: context, sets: 0b001,
            adapterWideAuthority: true, client: client, tree: tree),
          "a closed session resolved")
      }
    }
  }

  func testEveryCounterAccessNeedsTheLivePerformanceEntitlement() {
    counterFixture(entitlements: bit(0)) { client, tree, _, _, adapter, contexts in
      counterSlots(1) { storage in
        guard var counters = GpuCounterRegistry(slots: storage),
          let context = contexts.create(
            client: client, tree: tree, adapter: adapter, operations: GpuOperationClass.render),
          let capability = GpuCounterCapability(adapter: adapter, contextSets: 1, adapterSets: 1)
        else { return XCTFail("setup rejected") }
        for scope in [GpuCounterScope.context, .adapter] {
          XCTAssertNil(
            counters.open(
              context: context, capability: capability, scope: scope, sets: 1, adapterWideAuthority: true, client: client,
              tree: tree), "render alone read counters")
        }
      }
    }
    counterFixture(entitlements: profiler) { client, tree, child, _, adapter, contexts in
      counterSlots(2) { storage in
        guard var counters = GpuCounterRegistry(slots: storage),
          let context = contexts.create(
            client: client, tree: tree, adapter: adapter,
            operations: GpuOperationClass.render | GpuOperationClass.performance),
          let other = contexts.create(
            client: client, tree: tree, adapter: adapter,
            operations: GpuOperationClass.render | GpuOperationClass.performance),
          let capability = GpuCounterCapability(adapter: adapter, contextSets: 1, adapterSets: 1),
          let session = counters.open(
            context: context, capability: capability, scope: .context, sets: 1,
            adapterWideAuthority: true, client: client, tree: tree)
        else { return XCTFail("setup rejected") }
        XCTAssertNil(
          counters.proof(
            for: session.session, context: other, sets: 1, adapterWideAuthority: true, client: client, tree: tree),
          "another context read this context's counters")
        var narrowed = tree.policy(child)!
        narrowed.entitlements = bit(0)
        XCTAssertTrue(tree.tighten(child, to: narrowed))
        XCTAssertNil(
          counters.proof(
            for: session.session, context: context, sets: 1, adapterWideAuthority: true, client: client, tree: tree),
          "an open session outlived the performance entitlement")
        XCTAssertNil(
          counters.open(
            context: other, capability: capability, scope: .adapter, sets: 1, adapterWideAuthority: true, client: client,
            tree: tree))
      }
    }
  }

  func testCounterStateIsIsolatedBeforeAContextSlotServesAnotherClient() {
    counterFixture(entitlements: profiler, contexts: 1) {
      client, tree, _, _, adapter, contexts in
      counterSlots(1) { storage in
        guard var counters = GpuCounterRegistry(slots: storage),
          let first = contexts.create(
            client: client, tree: tree, adapter: adapter,
            operations: GpuOperationClass.render | GpuOperationClass.performance),
          let capability = GpuCounterCapability(adapter: adapter, contextSets: 1, adapterSets: 1),
          let session = counters.open(
            context: first, capability: capability, scope: .context, sets: 1,
            adapterWideAuthority: true, client: client, tree: tree)
        else { return XCTFail("setup rejected") }
        XCTAssertFalse(
          counters.endContext(first.context, isolated: { false }),
          "a context ended with readable counter state")
        XCTAssertEqual(counters.count, 0)
        XCTAssertNil(
          counters.proof(
            for: session.session, context: first, sets: 1, adapterWideAuthority: true, client: client, tree: tree),
          "an ending session was still readable")
        XCTAssertTrue(contexts.remove(first.context, referencesDrained: { true }))
        guard
          let second = contexts.create(
            client: client, tree: tree, adapter: adapter,
            operations: GpuOperationClass.render | GpuOperationClass.performance)
        else { return XCTFail("slot reuse rejected") }
        XCTAssertNotEqual(second.context, first.context)
        XCTAssertNil(
          counters.open(
            context: second, capability: capability, scope: .context, sets: 1,
            adapterWideAuthority: true, client: client, tree: tree),
          "a successor context opened counters that were not reset")
        XCTAssertNil(
          counters.proof(
            for: session.session, context: second, sets: 1, adapterWideAuthority: true, client: client, tree: tree),
          "a successor context read its predecessor's session")
        var asked = 0
        XCTAssertTrue(
          counters.endContext(
            second.context,
            isolated: {
              asked += 1
              return true
            }))
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(
          counters.endContext(
            second.context,
            isolated: {
              asked += 1
              return true
            }), "a context without counter state could not end")
        XCTAssertEqual(asked, 1, "isolation was requested for state that no longer exists")
        guard
          let reopened = counters.open(
            context: second, capability: capability, scope: .context, sets: 1,
            adapterWideAuthority: true, client: client, tree: tree)
        else { return XCTFail("isolated slot refused") }
        XCTAssertNotEqual(reopened.session, session.session)
        XCTAssertFalse(counters.endContext(first.context & ~0xfff | 0xfff, isolated: { true }))
        XCTAssertFalse(counters.endContext(reopened.session, isolated: { true }))
        XCTAssertFalse(
          counters.endContext(first.context, isolated: { true }),
          "a retired context ended its successor's session")
        XCTAssertEqual(counters.count, 1)
      }
    }
  }
}

final class GpuInspectionTests: XCTestCase {
  private func foreign(_ context: GpuContextProof, process: ProcessKey? = nil, id: UInt64? = nil)
    -> GpuContextProof
  {
    GpuContextProof(
      process: process ?? context.process, context: id ?? context.context,
      adapter: context.adapter, device: context.device, slotEpoch: context.slotEpoch,
      operations: context.operations, effectiveEntitlements: context.effectiveEntitlements)
  }

  func testCaptureRecordsOnlyTheCapturingContextAndNoProtectedBytes() {
    accounting { _, _, _, _, sibling, _ in
      protectedPresentationFixture { _, _, _, _, context, protected, plain, _, _ in
        let otherContext = self.foreign(context, id: context.context ^ 1)
        let otherProcess = self.foreign(context, process: sibling)
        XCTAssertTrue(
          GpuInspection.captureAdmits(
            .command(process: context.process, context: context.context), capturing: context))
        XCTAssertTrue(GpuInspection.captureAdmits(.metadata(plain), capturing: context))
        XCTAssertTrue(GpuInspection.captureAdmits(.metadata(protected), capturing: context))
        XCTAssertTrue(GpuInspection.captureAdmits(.contents(plain), capturing: context))
        XCTAssertFalse(
          GpuInspection.captureAdmits(.contents(protected), capturing: context),
          "a capture recorded protected bytes")
        for capturer in [otherContext, otherProcess] {
          XCTAssertFalse(
            GpuInspection.captureAdmits(
              .command(process: context.process, context: context.context), capturing: capturer))
          XCTAssertFalse(GpuInspection.captureAdmits(.metadata(plain), capturing: capturer))
          XCTAssertFalse(
            GpuInspection.captureAdmits(.contents(plain), capturing: capturer),
            "a capture recorded memory of another client")
        }
      }
    }
  }

  func testReadbackExistsOnlyInDevelopmentBuildsForOwnUnprotectedObjects() {
    protectedPresentationFixture { _, _, _, _, context, protected, plain, _, _ in
      XCTAssertFalse(
        GpuInspection.readbackAdmits(plain, context: context, build: .release),
        "a release build read GPU memory back")
      XCTAssertTrue(GpuInspection.readbackAdmits(plain, context: context, build: .development))
      XCTAssertFalse(
        GpuInspection.readbackAdmits(protected, context: context, build: .development))
      XCTAssertFalse(
        GpuInspection.readbackAdmits(
          plain, context: self.foreign(context, id: context.context ^ 1), build: .development))
    }
  }

  func testShaderDebuggingNeedsDebugInformationAndInspectAuthority() {
    let both = GpuOperationClass.render | GpuOperationClass.compute
    accounting { _, _, _, _, sibling, _ in
      protectedPresentationFixture(operations: both) {
        client, tree, _, adapter, context, _, _, _, allocation in
        programSlots(2) { storage in
          guard var programs = GpuProgramRegistry(slots: storage),
            let family = GpuAdapterFamily(adapter: adapter, family: 6, revision: 2, engines: 1),
            let stripped = programs.admit(
              context: context, family: family, evidence: programEvidence(),
              allocation: allocation, operation: GpuOperationClass.compute, client: client,
              tree: tree),
            let debuggable = programs.admit(
              context: context, family: family,
              evidence: GpuProgramEvidence(
                form: .verifiedBinary, verifier: 12, family: 6, revision: 2, engine: 1,
                digest: .init(5, 6, 7, 8), bytes: 4096, debugInformation: true),
              allocation: allocation, operation: GpuOperationClass.compute, client: client,
              tree: tree),
            let resolved = programs.proof(
              for: debuggable.program, context: context, engine: 1, client: client, tree: tree)
          else { return XCTFail("setup rejected") }
          let owner = GpuInspector.owner(context.process)
          XCTAssertFalse(
            GpuInspection.debugAdmits(program: stripped, inspector: owner),
            "a binary without debug information was debugged")
          XCTAssertTrue(GpuInspection.debugAdmits(program: resolved, inspector: owner))
          XCTAssertFalse(
            GpuInspection.debugAdmits(program: resolved, inspector: .owner(sibling)),
            "another process debugged a program")
          XCTAssertTrue(
            GpuInspection.debugAdmits(
              program: resolved,
              inspector: .tool(target: context.process, rights: TarwinRights.inspect)))
          XCTAssertFalse(
            GpuInspection.debugAdmits(
              program: resolved,
              inspector: .tool(
                target: context.process, rights: TarwinRights.read | TarwinRights.manage)),
            "a tool without inspect authority debugged a program")
          XCTAssertFalse(
            GpuInspection.debugAdmits(
              program: resolved, inspector: .tool(target: sibling, rights: TarwinRights.inspect)),
            "a tool inspected through a handle to another process")
        }
      }
    }
  }
}

import TarwinKMetal
import XCTest

private func adapterFacts(epoch: UInt64 = 7, operations: UInt64 = KMetalOperation.all) -> KMetalAdapterEpochFacts? {
  KMetalAdapterEpochFacts(
    adapter: 31, device: 41, epoch: epoch, supportedOperations: operations,
    capabilities: 0b1011)
}

private func proofResolved(_ proof: consuming KMetalContext?) -> Bool {
  if case .some(_) = proof { return true }
  return false
}

private func withContexts(
  capacity: Int = 8,
  operations: UInt64 = KMetalOperation.all,
  _ body: (inout KMetalContextTable, inout KMetalAdapterEpoch) -> Void
) {
  var slotStorage = [KMetalContextSlot](repeating: KMetalContextSlot(), count: capacity)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    guard let facts = adapterFacts(operations: operations),
      var adapter = KMetalAdapterEpoch(facts: facts),
      var contexts = KMetalContextTable(slots: slots)
    else { return XCTFail("context table setup refused") }
    body(&contexts, &adapter)
  }
}

/// Driver-side context admission, epoch invalidation and drain-gated object
/// lifetime (Tarwin.md sections 22.5 and 22.6).
final class KMetalContextTableTests: XCTestCase {
  func testCreationComposesProcessEpochFeaturesAndEntitlements() {
    withContexts(operations: KMetalOperation.render | KMetalOperation.compute) {
      contexts, adapter in
      let operations = KMetalOperation.render | KMetalOperation.compute
      XCTAssertNil(
        contexts.create(
          process: 0, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        "a zero process identity became a context")
      XCTAssertNil(
        contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: KMetalOperation.render),
        "creation-time entitlement loss did not refuse compute")
      XCTAssertNil(
        contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          requiredFeatures: 0b0100, entitledOperations: operations),
        "an absent family feature was emulated")
      XCTAssertNil(
        contexts.create(
          process: 5, adapter: &adapter, operations: KMetalOperation.performance,
          entitledOperations: KMetalOperation.all),
        "an operation outside this adapter's exact support was admitted")
      guard
        let context = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          requiredFeatures: 0b0011, entitledOperations: operations)
      else { return XCTFail("valid context refused") }
      guard
        let description = contexts.description(
          of: context, adapter: adapter, process: 5,
          requiredOperations: KMetalOperation.render,
          entitledOperations: operations)
      else { return XCTFail("valid context did not resolve") }
      XCTAssertEqual(description.process, 5)
      XCTAssertEqual(description.adapter, 31)
      XCTAssertEqual(description.device, 41)
      XCTAssertEqual(description.epoch, 7)
      XCTAssertEqual(description.operations, operations)
      XCTAssertEqual(description.currentEntitledOperations, operations)
      XCTAssertEqual(description.capabilities, 0b1011)
      XCTAssertEqual(description.requiredFeatures, 0b0011)
    }
  }

  func testResolutionRepeatsTheCurrentEntitlementQueryAndNarrowsAuthority() {
    withContexts { contexts, adapter in
      let operations = KMetalOperation.render | KMetalOperation.compute
      guard
        let context = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail() }
      guard
        let narrowed = contexts.resolve(
          context, adapter: adapter, process: 5,
          requiredOperations: KMetalOperation.render,
          entitledOperations: KMetalOperation.render)
      else { return XCTFail("render resolution refused") }
      XCTAssertEqual(narrowed.operations, KMetalOperation.render)
      XCTAssertFalse(
        proofResolved(contexts.resolve(
          context, adapter: adapter, process: 5,
          requiredOperations: KMetalOperation.compute,
          entitledOperations: KMetalOperation.render)),
        "a tightened job ceiling still authorized compute")
      XCTAssertFalse(
        proofResolved(contexts.resolve(
          context, adapter: adapter, process: 6,
          requiredOperations: KMetalOperation.render,
          entitledOperations: operations)),
        "another process used the context ticket")
      XCTAssertFalse(
        proofResolved(contexts.resolve(
          context, adapter: adapter, process: 5,
          requiredOperations: KMetalOperation.render,
          entitledOperations: 0)),
        "a dead process retained positive entitlement authority")
    }
  }

  func testEpochEndBlocksAdmissionAndRequiresExactIndicationsBeforeRebind() {
    withContexts { contexts, adapter in
      let operations = KMetalOperation.render
      guard
        let first = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        let second = contexts.create(
          process: 6, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail() }
      XCTAssertTrue(adapter.endEpoch(.reset))
      XCTAssertEqual(adapter.pendingIndications, 2)
      XCTAssertFalse(
        proofResolved(contexts.resolve(
          first, adapter: adapter, process: 5,
          requiredOperations: operations, entitledOperations: operations)),
        "an ended epoch accepted work")
      XCTAssertNil(
        contexts.create(
          process: 7, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        "an ending epoch admitted a new context")
      XCTAssertEqual(contexts.indicate(first, adapter: &adapter), .reset)
      XCTAssertNil(contexts.indicate(first, adapter: &adapter), "one indication was delivered twice")
      XCTAssertEqual(adapter.pendingIndications, 1)
      XCTAssertFalse(
        adapter.rebind(to: adapterFacts(epoch: 8)!),
        "rebind overtook a client still owed indication")
      XCTAssertEqual(contexts.indicate(second, adapter: &adapter), .reset)
      XCTAssertEqual(adapter.pendingIndications, 0)
      XCTAssertTrue(adapter.rebind(to: adapterFacts(epoch: 8)!))
      XCTAssertFalse(
        proofResolved(contexts.resolve(
          first, adapter: adapter, process: 5,
          requiredOperations: operations, entitledOperations: operations)),
        "an old enrollment affected the replacement epoch")
      XCTAssertNotNil(
        contexts.create(
          process: 8, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        "the replacement epoch admitted no context")
    }
  }

  func testEscalationToLossIsASecondExactIndication() {
    withContexts { contexts, adapter in
      let operations = KMetalOperation.render
      guard
        let context = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail() }
      XCTAssertTrue(adapter.endEpoch(.reset))
      XCTAssertEqual(contexts.indicate(context, adapter: &adapter), .reset)
      XCTAssertEqual(adapter.pendingIndications, 0)
      XCTAssertTrue(adapter.escalateToDeviceLoss())
      XCTAssertEqual(adapter.pendingIndications, 1)
      XCTAssertEqual(contexts.indicate(context, adapter: &adapter), .deviceLost)
      XCTAssertNil(contexts.indicate(context, adapter: &adapter))
      XCTAssertTrue(adapter.rebind(to: adapterFacts(epoch: 8)!))
    }
  }

  func testRemovalNeverRebinds() {
    withContexts { contexts, adapter in
      let operations = KMetalOperation.render
      guard
        let context = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail() }
      adapter.remove()
      XCTAssertEqual(adapter.pendingIndications, 1)
      XCTAssertEqual(contexts.indicate(context, adapter: &adapter), .deviceLost)
      XCTAssertEqual(adapter.pendingIndications, 0)
      XCTAssertFalse(adapter.rebind(to: adapterFacts(epoch: 8)!))
      XCTAssertEqual(adapter.state, .removed)
    }
  }

  func testClosingBeforeIndicationRemovesOnlyThatClientsObligation() {
    withContexts { contexts, adapter in
      let operations = KMetalOperation.render
      guard
        let closing = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        let open = contexts.create(
          process: 6, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail() }
      XCTAssertTrue(adapter.endEpoch(.reset))
      XCTAssertEqual(adapter.pendingIndications, 2)
      XCTAssertEqual(
        contexts.close(closing, adapter: &adapter, referencesDrained: { true }), .released)
      XCTAssertEqual(adapter.pendingIndications, 1)
      XCTAssertNil(contexts.indicate(closing, adapter: &adapter))
      XCTAssertEqual(contexts.indicate(open, adapter: &adapter), .reset)
      XCTAssertTrue(adapter.rebind(to: adapterFacts(epoch: 8)!))
    }
  }

  func testCloseIsImmediateForAdmissionButDrainGatedForSlotReuse() {
    withContexts { contexts, adapter in
      let operations = KMetalOperation.render
      guard
        let context = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        let use = contexts.beginUse(
          context, adapter: adapter, process: 5,
          requiredOperations: operations, entitledOperations: operations)
      else { return XCTFail() }
      XCTAssertTrue(contexts.inUse(context))
      XCTAssertEqual(use.process, 5)
      XCTAssertEqual(use.adapter, 31)
      XCTAssertEqual(use.epoch, 7)
      var drainEvidence = false
      XCTAssertEqual(
        contexts.close(context, adapter: &adapter, referencesDrained: { drainEvidence }),
        .draining)
      XCTAssertFalse(
        proofResolved(contexts.resolve(
          context, adapter: adapter, process: 5,
          requiredOperations: operations, entitledOperations: operations)),
        "a closed context admitted new work")
      XCTAssertTrue(contexts.endUse(context))
      XCTAssertEqual(
        contexts.close(context, adapter: &adapter, referencesDrained: { drainEvidence }),
        .draining,
        "positive drain evidence was not required")
      drainEvidence = true
      XCTAssertEqual(
        contexts.close(context, adapter: &adapter, referencesDrained: { drainEvidence }),
        .released)
      XCTAssertFalse(contexts.endUse(context), "a use outlived its released slot")
    }
  }

  func testGenerationReuseIsExactAndStaleTicketsDoNotResolve() {
    withContexts(capacity: 2) { contexts, adapter in
      let operations = KMetalOperation.render
      guard
        let old = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        let oldProof = contexts.resolve(
          old, adapter: adapter, process: 5,
          requiredOperations: operations, entitledOperations: operations)
      else { return XCTFail() }
      XCTAssertEqual(
        contexts.close(old, adapter: &adapter, referencesDrained: { true }), .released)
      guard
        let replacement = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail("slot generation was not recycled") }
      guard
        let replacementProof = contexts.resolve(
          replacement, adapter: adapter, process: 5,
          requiredOperations: operations, entitledOperations: operations)
      else { return XCTFail("replacement did not resolve") }
      XCTAssertEqual(
        replacementProof.id & ((1 << 20) - 1), oldProof.id & ((1 << 20) - 1),
        "the drained slot was not the one reused")
      XCTAssertNotEqual(replacement, old)
      XCTAssertFalse(
        proofResolved(contexts.resolve(
          old, adapter: adapter, process: 5,
          requiredOperations: operations, entitledOperations: operations)),
        "a stale generation resolved as its replacement")
      XCTAssertTrue(
        proofResolved(contexts.resolve(
          replacement, adapter: adapter, process: 5,
          requiredOperations: operations, entitledOperations: operations)))
    }
  }

  func testUseCountingIsExactAcrossCloseAndEpochEnd() {
    withContexts { contexts, adapter in
      let operations = KMetalOperation.render
      guard
        let context = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail() }
      XCTAssertTrue(
        proofResolved(contexts.beginUse(
          context, adapter: adapter, process: 5,
          requiredOperations: operations, entitledOperations: operations)))
      XCTAssertTrue(
        proofResolved(contexts.beginUse(
          context, adapter: adapter, process: 5,
          requiredOperations: operations, entitledOperations: operations)))
      XCTAssertTrue(adapter.endEpoch(.deviceLost))
      XCTAssertFalse(
        proofResolved(contexts.beginUse(
          context, adapter: adapter, process: 5,
          requiredOperations: operations, entitledOperations: operations)),
        "a use began after epoch end")
      XCTAssertTrue(contexts.endUse(context))
      XCTAssertTrue(contexts.inUse(context), "one ended use released both")
      XCTAssertEqual(
        contexts.close(context, adapter: &adapter, referencesDrained: { true }), .draining)
      XCTAssertTrue(contexts.endUse(context))
      XCTAssertEqual(
        contexts.close(context, adapter: &adapter, referencesDrained: { true }), .released)
    }
  }

  func testFixedStorageExhaustionPublishesNoPartialContext() {
    withContexts(capacity: 1) { contexts, adapter in
      let operations = KMetalOperation.render
      XCTAssertNotNil(
        contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations))
      XCTAssertNil(
        contexts.create(
          process: 6, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        "a full table fabricated another context")
      XCTAssertEqual(contexts.count, 1)
    }
  }
}

import TarwinGPU
import TarwinObject
import XCTest

private func kmetal(_ index: UInt32) -> UInt64 {
  guard let bit = TarwinEntitlement.kmetal(index) else {
    fatalError("invalid test entitlement index")
  }
  return bit
}

final class GpuContextTests: XCTestCase {
  private func storage(
    _ capacity: Int, _ body: (UnsafeMutableBufferPointer<GpuContextSlot>) -> Void
  ) {
    let slots = UnsafeMutableBufferPointer<GpuContextSlot>.allocate(capacity: capacity)
    slots.initialize(repeating: GpuContextSlot())
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    body(slots)
  }

  private func adapter(
    operations: UInt64 = GpuOperationClass.render | GpuOperationClass.compute,
    capabilities: UInt64 = 3,
    replacing: Bool = false,
    epoch: UInt64 = 77
  ) -> GpuAdapterFacts? {
    GpuAdapterFacts(
      adapter: 44, device: 55, slotEpoch: epoch,
      supportedOperations: operations, capabilities: capabilities, replacing: replacing)
  }

  func testContextCreationUsesExecutableJobEntitlementIntersection() {
    let render = kmetal(0)
    let compute = kmetal(1)
    accounting(entitlements: render | compute, executableEntitlements: render | compute) {
      client, _, tree, _, _, _ in
      storage(4) { slots in
        guard var registry = GpuContextRegistry(slots: slots), let facts = adapter() else {
          XCTFail("valid registry or adapter rejected")
          return
        }
        guard let proof = registry.create(
          client: client, tree: tree, adapter: facts,
          operations: GpuOperationClass.render | GpuOperationClass.compute,
          requiredFeatures: 1)
        else {
          XCTFail("entitled supported context rejected")
          return
        }
        XCTAssertEqual(registry.count, 1)
        XCTAssertEqual(proof.process, client.member)
        XCTAssertEqual(proof.adapter, 44)
        XCTAssertEqual(proof.device, 55)
        XCTAssertEqual(proof.slotEpoch, 77)
        XCTAssertTrue(proof.permits(GpuOperationClass.render))
        XCTAssertTrue(proof.permits(GpuOperationClass.compute))
        XCTAssertFalse(proof.permits(GpuOperationClass.performance))
        XCTAssertEqual(
          proof.effectiveEntitlements & (render | compute), render | compute)
        XCTAssertEqual(
          registry.proof(
            for: proof.context, client: client, tree: tree, device: 55,
            slotEpoch: 77, requiredOperations: GpuOperationClass.render),
          proof)
        XCTAssertNil(
          registry.proof(
            for: proof.context, client: client, tree: tree, device: 55,
            slotEpoch: 78, requiredOperations: GpuOperationClass.render),
          "a stale device epoch resolved against replacement state")
        XCTAssertNil(
          registry.proof(
            for: proof.context, client: client, tree: tree, device: 56,
            slotEpoch: 77, requiredOperations: GpuOperationClass.render),
          "a cross-device proof resolved")
        XCTAssertNil(
          registry.proof(
            for: proof.context, client: client, tree: tree, device: 55,
            slotEpoch: 77, requiredOperations: GpuOperationClass.performance),
          "an operation absent from creation authority was admitted at use")
      }
    }
  }

  func testMissingEitherSideOfEntitlementIntersectionDeniesCreation() {
    let render = kmetal(0)
    let compute = kmetal(1)
    accounting(entitlements: render | compute, executableEntitlements: render) {
      client, _, tree, _, _, _ in
      storage(2) { slots in
        guard var registry = GpuContextRegistry(slots: slots), let facts = adapter() else {
          XCTFail("valid registry or adapter rejected")
          return
        }
        XCTAssertNil(
          registry.create(
            client: client, tree: tree, adapter: facts,
            operations: GpuOperationClass.compute),
          "compute creation succeeded without the executable grant")
        XCTAssertNotNil(
          registry.create(
            client: client, tree: tree, adapter: facts,
            operations: GpuOperationClass.render),
          "render creation failed despite intersection")
      }
    }
    accounting(entitlements: render, executableEntitlements: render | compute) {
      client, _, tree, _, _, _ in
      storage(2) { slots in
        guard var registry = GpuContextRegistry(slots: slots), let facts = adapter() else {
          XCTFail("valid registry or adapter rejected")
          return
        }
        XCTAssertNil(
          registry.create(
            client: client, tree: tree, adapter: facts,
            operations: GpuOperationClass.compute),
          "compute creation succeeded beyond the job ceiling")
      }
    }
  }

  func testAdapterSupportReplacementFeatureAndRemovalAreExact() {
    let render = kmetal(0)
    accounting(entitlements: render, executableEntitlements: render) {
      client, _, tree, _, _, _ in
      storage(1) { slots in
        guard var registry = GpuContextRegistry(slots: slots),
          let facts = adapter(operations: GpuOperationClass.render, capabilities: 1)
        else {
          XCTFail("valid registry or adapter rejected")
          return
        }
        XCTAssertNil(
          registry.create(
            client: client, tree: tree, adapter: facts,
            operations: GpuOperationClass.compute),
          "unsupported operation admitted")
        XCTAssertNil(
          registry.create(
            client: client, tree: tree, adapter: facts,
            operations: GpuOperationClass.render, requiredFeatures: 2),
          "missing adapter feature admitted")
        guard let replacing = adapter(
          operations: GpuOperationClass.render, capabilities: 1, replacing: true)
        else { return XCTFail() }
        XCTAssertNil(
          registry.create(
            client: client, tree: tree, adapter: replacing,
            operations: GpuOperationClass.render),
          "context published into a replacing slot")
        guard let first = registry.create(
          client: client, tree: tree, adapter: facts,
          operations: GpuOperationClass.render)
        else { return XCTFail("valid context rejected") }
        XCTAssertNil(
          registry.create(
            client: client, tree: tree, adapter: facts,
            operations: GpuOperationClass.render),
          "fixed storage overflow published a partial context")
        XCTAssertFalse(registry.remove(first.context, referencesDrained: { false }))
        XCTAssertEqual(registry.count, 1)
        XCTAssertTrue(registry.remove(first.context, referencesDrained: { true }))
        XCTAssertEqual(registry.count, 0)
        XCTAssertFalse(registry.remove(first.context, referencesDrained: { true }))
        XCTAssertNil(
          registry.proof(
            for: first.context, client: client, tree: tree, device: 55,
            slotEpoch: 77, requiredOperations: GpuOperationClass.render),
          "removed generation resolved")
        guard let second = registry.create(
          client: client, tree: tree, adapter: facts,
          operations: GpuOperationClass.render)
        else { return XCTFail("generation-safe slot reuse rejected") }
        XCTAssertNotEqual(second.context, first.context)
      }
    }
  }

  func testTightenedJobCeilingDeniesUseEvenWithAnExistingContext() {
    let render = kmetal(0)
    accounting(entitlements: render, executableEntitlements: render) {
      client, _, tree, child, _, _ in
      storage(1) { slots in
        guard var registry = GpuContextRegistry(slots: slots), let facts = adapter(
          operations: GpuOperationClass.render, capabilities: 0),
          let created = registry.create(
            client: client, tree: tree, adapter: facts,
            operations: GpuOperationClass.render)
        else { return XCTFail("valid context rejected") }
        XCTAssertNotNil(
          registry.proof(
            for: created.context, client: client, tree: tree, device: 55,
            slotEpoch: 77, requiredOperations: GpuOperationClass.render))
        guard var narrowed = tree.policy(child) else { return XCTFail("job policy missing") }
        narrowed.entitlements = 0
        XCTAssertTrue(tree.tighten(child, to: narrowed))
        XCTAssertNil(
          registry.proof(
            for: created.context, client: client, tree: tree, device: 55,
            slotEpoch: 77, requiredOperations: GpuOperationClass.render),
          "creation-time entitlement authority survived a tightened job ceiling")
      }
    }
  }

  func testDeadProcessAndMalformedRequestsCannotCreateOrResolve() {
    let render = kmetal(0)
    accounting(entitlements: render, executableEntitlements: render) {
      client, _, tree, child, _, _ in
      storage(1) { slots in
        guard var registry = GpuContextRegistry(slots: slots), let facts = adapter(
          operations: GpuOperationClass.render, capabilities: 0)
        else {
          XCTFail("valid registry or adapter rejected")
          return
        }
        XCTAssertNil(
          registry.create(
            client: client, tree: tree, adapter: facts, operations: 0),
          "zero operation mask admitted")
        XCTAssertNil(
          registry.create(
            client: client, tree: tree, adapter: facts, operations: 1 << 20),
          "unknown operation admitted")
        XCTAssertTrue(tree.kill(child))
        XCTAssertNil(
          registry.create(
            client: client, tree: tree, adapter: facts,
            operations: GpuOperationClass.render),
          "context created for a killed process")
      }
    }
  }

  func testRemovalDoesNotPollDrainEvidenceForInvalidOrStaleTickets() {
    let render = kmetal(0)
    accounting(entitlements: render, executableEntitlements: render) {
      client, _, tree, _, _, _ in
      storage(1) { slots in
        guard var registry = GpuContextRegistry(slots: slots), let facts = adapter(
          operations: GpuOperationClass.render, capabilities: 0),
          let context = registry.create(
            client: client, tree: tree, adapter: facts,
            operations: GpuOperationClass.render)
        else { return XCTFail("valid context rejected") }
        var calls = 0
        let probe = {
          calls += 1
          return true
        }
        let malformed = registry.remove(0, referencesDrained: probe)
        let stale = registry.remove(context.context &+ (1 << 12), referencesDrained: probe)
        XCTAssertEqual([calls, malformed ? 1 : 0, stale ? 1 : 0], [0, 0, 0])
      }
    }
  }
}

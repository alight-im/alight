import TarwinGPU
import TarwinObject
import TarwinSched
import XCTest

private func presentationKMetal(_ index: UInt32) -> UInt64 {
  guard let bit = TarwinEntitlement.kmetal(index) else { fatalError("bad entitlement") }
  return bit
}

private func withPresentationContext(
  operations: UInt64, epoch: UInt64,
  client: borrowing ProcessExecution, tree: borrowing JobTree,
  _ body: (inout GpuContextRegistry, GpuContextProof) -> Void
) {
  let storage = UnsafeMutableBufferPointer<GpuContextSlot>.allocate(capacity: 1)
  storage.initialize(repeating: GpuContextSlot())
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var registry = GpuContextRegistry(slots: storage),
    let adapter = GpuAdapterFacts(
      adapter: 44, device: 55, slotEpoch: epoch,
      supportedOperations: operations, capabilities: 0, replacing: false),
    let proof = registry.create(
      client: client, tree: tree, adapter: adapter, operations: operations)
  else {
    XCTFail("entitled presentation context rejected")
    return
  }
  body(&registry, proof)
}

final class PresentationTests: XCTestCase {
  func testOnlyDriverWorkersReceiveTheFrameDeadline() {
    let render = presentationKMetal(0)
    accounting(entitlements: render, executableEntitlements: render) { client, _, tree, _, _, _ in
      withPresentationContext(
        operations: GpuOperationClass.render, epoch: 4, client: client, tree: tree
      ) { registry, proof in
        var storage = [UInt64](repeating: 0, count: 2)
        storage.withUnsafeMutableBufferPointer { slab in
          guard var q = PresentationQueue(
            queue: 10, presenter: client.member.id, driver: 20, slotEpoch: 4,
            context: proof.context, device: proof.device,
            operations: GpuOperationClass.render,
            registry: registry, client: client, tree: tree,
            referenceCapacity: 1024, members: slab)
          else { return XCTFail("entitled presentation queue rejected") }
          XCTAssertFalse(q.addWorker(101, owner: client.member.id, epoch: 4))
          XCTAssertFalse(q.addWorker(101, owner: 20, epoch: 3))
          XCTAssertFalse(q.addWorker(0, owner: 20, epoch: 4))
          XCTAssertTrue(q.addWorker(101, owner: 20, epoch: 4))
          XCTAssertFalse(q.addWorker(101, owner: 20, epoch: 4))
          XCTAssertTrue(q.addWorker(102, owner: 20, epoch: 4))
          XCTAssertFalse(q.addWorker(103, owner: 20, epoch: 4))
          XCTAssertNil(q.present(
            by: 20, epoch: 4, now: 0, deadline: 100,
            registry: registry, client: client, tree: tree))
          XCTAssertNil(q.present(
            by: client.member.id, epoch: 5, now: 0, deadline: 100,
            registry: registry, client: client, tree: tree))
          XCTAssertNil(q.present(
            by: client.member.id, epoch: 4, now: 100, deadline: 100,
            registry: registry, client: client, tree: tree))
          guard let f = q.present(
            by: client.member.id, epoch: 4, now: 1, deadline: 100,
            registry: registry, client: client, tree: tree)
          else { return XCTFail("live presentation admission rejected") }
          XCTAssertEqual(f.deadline, 100)
          XCTAssertEqual(f.queue, 10)
          XCTAssertEqual(f.slotEpoch, 4)
          XCTAssertNil(q.present(
            by: client.member.id, epoch: 4, now: 2, deadline: 90,
            registry: registry, client: client, tree: tree))
          XCTAssertFalse(q.charge(f, worker: 103, from: 1, to: 51, capacity: 512))
          XCTAssertTrue(q.charge(f, worker: 101, from: 1, to: 51, capacity: 512))
          XCTAssertFalse(q.complete(f, by: client.member.id, now: 80))
          XCTAssertFalse(q.complete(f, by: 20, now: 50))
          XCTAssertTrue(q.complete(f, by: 20, now: 80))
          XCTAssertFalse(q.complete(f, by: 20, now: 80))
          XCTAssertEqual(q.demand(101, now: 200), 0)
          XCTAssertNil(q.present(
            by: client.member.id, epoch: 4, now: 75, deadline: 100,
            registry: registry, client: client, tree: tree))
          guard let second = q.present(
            by: client.member.id, epoch: 4, now: 100, deadline: 200,
            registry: registry, client: client, tree: tree)
          else { return XCTFail("second live presentation admission rejected") }
          XCTAssertNotEqual(f, second)
          XCTAssertFalse(q.charge(f, worker: 101, from: 140, to: 150, capacity: 1024))
          XCTAssertFalse(q.complete(f, by: 20, now: 150))
          XCTAssertEqual(q.demand(101, now: 150), 512)
          XCTAssertEqual(q.demand(102, now: 200), 1024)
          XCTAssertTrue(q.removeWorker(102))
          XCTAssertEqual(q.demand(102, now: 200), 0)
          let points = [point(256), point(512), point(1024, ceiling: 512)]
          points.withUnsafeBufferPointer {
            XCTAssertEqual(
              selectOperatingPoint(
                $0, required: 0, job: 3, qos: SchedClass.interactive,
                demand: q.demand(101, now: 100), haveEfficiency: false), 0)
            XCTAssertEqual(
              selectOperatingPoint(
                $0, required: 0, job: 3, qos: SchedClass.interactive,
                demand: q.demand(101, now: 150), haveEfficiency: false), 1)
            XCTAssertEqual(
              selectOperatingPoint(
                $0, required: 0, job: 3, qos: SchedClass.interactive,
                demand: q.demand(101, now: 200), haveEfficiency: false), 1)
          }
        }
      }
    }
  }

  func testRestartCannotChargeOrFinishAReplacementFrame() {
    let render = presentationKMetal(0)
    accounting(entitlements: render, executableEntitlements: render) { client, _, tree, _, _, _ in
      var bytes = [UInt64](repeating: 0, count: 1)
      bytes.withUnsafeMutableBufferPointer { slab in
        var oldFrame: PresentationFrame?
        do {
          withPresentationContext(
            operations: GpuOperationClass.render, epoch: 5, client: client, tree: tree
          ) { registry, proof in
            guard var q = PresentationQueue(
              queue: 1, presenter: client.member.id, driver: 2, slotEpoch: 5,
              context: proof.context, device: proof.device,
              operations: GpuOperationClass.render,
              registry: registry, client: client, tree: tree, referenceCapacity: 100, members: slab)
            else { return XCTFail("old-epoch presentation queue rejected") }
            XCTAssertTrue(q.addWorker(10, owner: 2, epoch: 5))
            guard let frame = q.present(
              by: client.member.id, epoch: 5, now: 1, deadline: 20,
              registry: registry, client: client, tree: tree)
            else { return XCTFail("old-epoch frame rejected") }
            XCTAssertEqual(q.demand(10, now: 20), 100)
            q.disconnect()
            XCTAssertEqual(q.demand(10, now: 20), 0)
            XCTAssertFalse(q.complete(frame, by: 2, now: 22))
            XCTAssertFalse(q.charge(frame, worker: 10, from: 10, to: 20, capacity: 100))
            XCTAssertNil(q.present(
              by: client.member.id, epoch: 5, now: 3, deadline: 20,
              registry: registry, client: client, tree: tree))
            oldFrame = frame
          }
        }
        withPresentationContext(
          operations: GpuOperationClass.render, epoch: 6, client: client, tree: tree
        ) { registry, proof in
          guard var next = PresentationQueue(
            queue: 1, presenter: client.member.id, driver: 2, slotEpoch: 6,
            context: proof.context, device: proof.device,
            operations: GpuOperationClass.render,
            registry: registry, client: client, tree: tree, referenceCapacity: 100, members: slab)
          else { return XCTFail("replacement presentation queue rejected") }
          XCTAssertTrue(next.addWorker(10, owner: 2, epoch: 6))
          guard let f = next.present(
            by: client.member.id, epoch: 6, now: 1, deadline: 20,
            registry: registry, client: client, tree: tree)
          else { return XCTFail("replacement frame rejected") }
          guard let old = oldFrame else { return XCTFail("old frame missing") }
          XCTAssertEqual(old.interval, f.interval)
          XCTAssertFalse(next.complete(old, by: 2, now: 10))
          XCTAssertFalse(next.charge(old, worker: 10, from: 1, to: 10, capacity: 100))
          XCTAssertTrue(next.complete(f, by: 2, now: 10))
        }
      }
    }
  }

  func testLowLatencyPresentationUsesLiveEntitlementsAndExactContext() {
    let render = presentationKMetal(0)
    let lowLatency = presentationKMetal(5)
    let both = render | lowLatency
    let lowOperations = GpuOperationClass.render | GpuOperationClass.lowLatencyPresent

    accounting(entitlements: render, executableEntitlements: render) { client, _, tree, _, _, _ in
      withPresentationContext(
        operations: GpuOperationClass.render, epoch: 8, client: client, tree: tree
      ) { registry, proof in
        var members = [UInt64](repeating: 0, count: 1)
        members.withUnsafeMutableBufferPointer { slab in
          if case .some = PresentationQueue(
            queue: 9, presenter: client.member.id, driver: 2, slotEpoch: 8,
            context: proof.context, device: proof.device,
            operations: lowOperations,
            registry: registry, client: client, tree: tree, referenceCapacity: 100, members: slab)
          {
            XCTFail("a render-only context minted a low-latency presentation queue")
          }
        }
      }
    }

    accounting(entitlements: both, executableEntitlements: both) { client, _, tree, child, _, _ in
      let storage = UnsafeMutableBufferPointer<GpuContextSlot>.allocate(capacity: 2)
      storage.initialize(repeating: GpuContextSlot())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      guard var registry = GpuContextRegistry(slots: storage),
        let adapter = GpuAdapterFacts(
          adapter: 44, device: 55, slotEpoch: 8,
          supportedOperations: lowOperations, capabilities: 0, replacing: false),
        let proof = registry.create(
          client: client, tree: tree, adapter: adapter, operations: lowOperations),
        let other = registry.create(
          client: client, tree: tree, adapter: adapter, operations: lowOperations)
      else { return XCTFail("low-latency presentation contexts rejected") }
      var members = [UInt64](repeating: 0, count: 1)
      members.withUnsafeMutableBufferPointer { slab in
        guard var q = PresentationQueue(
          queue: 9, presenter: client.member.id, driver: 2, slotEpoch: 8,
          context: proof.context, device: proof.device,
          operations: lowOperations,
          registry: registry, client: client, tree: tree, referenceCapacity: 100, members: slab)
        else { return XCTFail("entitled low-latency presentation queue rejected") }
        guard let frame = q.present(
          by: client.member.id, epoch: 8, now: 1, deadline: 20,
          registry: registry, client: client, tree: tree)
        else { return XCTFail("live exact low-latency presentation rejected") }
        XCTAssertTrue(q.complete(frame, by: 2, now: 10))
        XCTAssertTrue(
          registry.remove(proof.context, referencesDrained: { true }),
          "positive drain evidence did not retire the first context")
        XCTAssertNil(
          q.present(
            by: client.member.id, epoch: 8, now: 11, deadline: 30,
            registry: registry, client: client, tree: tree),
          "a copied proof or retired context generation admitted new presentation")

        guard var replacementQueue = PresentationQueue(
          queue: 10, presenter: client.member.id, driver: 2, slotEpoch: 8,
          context: other.context, device: other.device,
          operations: lowOperations,
          registry: registry, client: client, tree: tree, referenceCapacity: 100, members: slab)
        else { return XCTFail("replacement low-latency presentation queue rejected") }
        guard let replacementFrame = replacementQueue.present(
          by: client.member.id, epoch: 8, now: 12, deadline: 40,
          registry: registry, client: client, tree: tree)
        else { return XCTFail("replacement low-latency presentation rejected") }
        XCTAssertTrue(replacementQueue.complete(replacementFrame, by: 2, now: 20))
        guard var narrowed = tree.policy(child) else { return XCTFail("job policy missing") }
        narrowed.entitlements = render
        XCTAssertTrue(tree.tighten(child, to: narrowed))
        XCTAssertNil(
          replacementQueue.present(
            by: client.member.id, epoch: 8, now: 21, deadline: 50,
            registry: registry, client: client, tree: tree),
          "creation-time low-latency authority survived job tightening")
      }
    }
  }
}

private func point(_ capacity: UInt32, ceiling: UInt64 = 1024) -> OperatingPoint {
  OperatingPoint(
    offer: CpuOffer(
      online: true, features: 0, capacity: capacity, energy: capacity, load: 0,
      efficiency: true, idle: true, thermalHeadroom: true, runningSiblingJob: 0,
      isolatedSiblings: true),
    hz: UInt64(capacity), ceilingHz: ceiling)
}

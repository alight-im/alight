import TarwinGPU
import TarwinObject
import XCTest

private func bit(_ index: UInt32) -> UInt64 {
  guard let bit = TarwinEntitlement.kmetal(index) else { fatalError("bad entitlement") }
  return bit
}

/// A charged client with one context and three images: protected scanout,
/// unprotected scanout and protected memory that cannot reach scanout.
func protectedPresentationFixture(
  operations: UInt64 = GpuOperationClass.render | GpuOperationClass.protected,
  entitlements: UInt64? = nil,
  _ body: (
    inout ProcessExecution, inout JobTree, JobKey, GpuAdapterFacts, GpuContextProof,
    _ protected: GpuResourceProof, _ plain: GpuResourceProof, _ offscreen: GpuResourceProof,
    inout GpuAllocation
  ) -> Void
) {
  let all = entitlements ?? (bit(0) | bit(1) | bit(4))
  accounting(entitlements: all, executableEntitlements: all) { client, driver, tree, child, _, _ in
    guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
      return XCTFail("process handle rejected")
    }
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
    var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
    var allocation = GpuAllocation(id: 31, bytes: 12288, backing: .system)!
    XCTAssertTrue(
      footprint.charge(
        &allocation, client: client, name: name, driver: driver.reader,
        nonGpu: client.member.fixedFootprint, tree: tree, retire: retire))
    var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
    var resourceStorage = [GpuResourceSlot](repeating: GpuResourceSlot(), count: 3)
    contextStorage.withUnsafeMutableBufferPointer { contextSlots in
      resourceStorage.withUnsafeMutableBufferPointer { resourceSlots in
        guard var contexts = GpuContextRegistry(slots: contextSlots),
          let adapter = GpuAdapterFacts(
            adapter: 44, device: 55, slotEpoch: 77, supportedOperations: operations,
            capabilities: 0, replacing: false),
          let context = contexts.create(
            client: client, tree: tree, adapter: adapter, operations: operations),
          var resources = GpuResourceRegistry(slots: resourceSlots)
        else { return XCTFail("context setup rejected") }
        let protectedClass = operations & GpuOperationClass.protected
        guard
          let plain = resources.createBuffer(
            context: context, allocation: allocation, offset: 4096, bytes: 4096,
            usage: GpuResourceUsage.scanout, operations: GpuOperationClass.render,
            client: client, tree: tree)
        else { return XCTFail("plain image rejected") }
        let protected =
          resources.createBuffer(
            context: context, allocation: allocation, offset: 0, bytes: 4096,
            usage: GpuResourceUsage.scanout | GpuResourceUsage.protected,
            operations: GpuOperationClass.render | protectedClass,
            client: client, tree: tree) ?? plain
        let offscreen =
          resources.createBuffer(
            context: context, allocation: allocation, offset: 8192, bytes: 4096,
            usage: GpuResourceUsage.rendering | GpuResourceUsage.protected,
            operations: GpuOperationClass.render | protectedClass,
            client: client, tree: tree) ?? plain
        body(&client, &tree, child, adapter, context, protected, plain, offscreen, &allocation)
      }
    }
  }
}

func connectorSlots<T>(
  _ count: Int, _ body: (UnsafeMutableBufferPointer<GpuConnectorSlot>) -> T
) -> T {
  let slots = UnsafeMutableBufferPointer<GpuConnectorSlot>.allocate(capacity: count)
  slots.initialize(repeating: GpuConnectorSlot())
  defer {
    slots.deinitialize()
    slots.deallocate()
  }
  return body(slots)
}

final class GpuOutputProtectionTests: XCTestCase {
  func testProtectedPresentationRequiresTheWholeProtectedPath() {
    protectedPresentationFixture { client, tree, _, adapter, context, protected, plain, offscreen, _ in
      connectorSlots(2) { storage in
        guard var links = GpuOutputProtectionRegistry(slots: storage),
          let connector = links.register(adapter: adapter, connector: 3)
        else { return XCTFail("connector rejected") }
        func admit(_ image: GpuResourceProof, level: UInt32 = 2) -> GpuProtectedPresentationProof? {
          links.admit(
            connector: connector, context: context, resource: image, requiredLevel: level,
            client: client, tree: tree)
        }
        XCTAssertNil(admit(protected), "a disconnected connector presented protected content")
        XCTAssertTrue(links.report(connector, device: 55, slotEpoch: 77, state: .unprotected))
        XCTAssertNil(admit(protected), "an unprotected link presented protected content")
        XCTAssertTrue(links.report(connector, device: 55, slotEpoch: 77, state: .authenticating))
        XCTAssertNil(admit(protected), "an unfinished negotiation presented protected content")
        XCTAssertTrue(
          links.report(connector, device: 55, slotEpoch: 77, state: .protected(level: 2)))
        XCTAssertNotNil(admit(protected))
        XCTAssertNil(admit(protected, level: 3), "content was shown on a weaker link than it requires")
        XCTAssertNil(admit(protected, level: 0), "a protected presentation required no protection")
        XCTAssertNil(admit(plain), "unprotected memory entered the protected path")
        XCTAssertNil(admit(offscreen), "memory that cannot reach scanout was presented")
        XCTAssertNil(
          links.admit(
            connector: connector ^ 0x1000, context: context, resource: protected,
            requiredLevel: 2, client: client, tree: tree),
          "a stale connector generation resolved")
      }
    }
  }

  func testUnprotectedContextAndRevokedEntitlementCannotPresentProtected() {
    protectedPresentationFixture(operations: GpuOperationClass.render) {
      client, tree, _, adapter, context, protected, _, _, _ in
      connectorSlots(1) { storage in
        guard var links = GpuOutputProtectionRegistry(slots: storage),
          let connector = links.register(adapter: adapter, connector: 1),
          links.report(connector, device: 55, slotEpoch: 77, state: .protected(level: 1))
        else { return XCTFail("connector rejected") }
        XCTAssertNil(
          links.admit(
            connector: connector, context: context, resource: protected, requiredLevel: 1,
            client: client, tree: tree),
          "a context without the protected class presented on the protected path")
      }
    }
    protectedPresentationFixture { client, tree, child, adapter, context, protected, _, _, _ in
      connectorSlots(1) { storage in
        guard var links = GpuOutputProtectionRegistry(slots: storage),
          let connector = links.register(adapter: adapter, connector: 1),
          links.report(connector, device: 55, slotEpoch: 77, state: .protected(level: 1))
        else { return XCTFail("connector rejected") }
        XCTAssertNotNil(
          links.admit(
            connector: connector, context: context, resource: protected, requiredLevel: 1,
            client: client, tree: tree))
        var narrowed = tree.policy(child)!
        narrowed.entitlements = bit(0)
        XCTAssertTrue(tree.tighten(child, to: narrowed))
        XCTAssertNil(
          links.admit(
            connector: connector, context: context, resource: protected, requiredLevel: 1,
            client: client, tree: tree),
          "a revoked protected entitlement still presented")
      }
    }
  }

  func testDowngradeFailsAdmittedFramesAndIsReportedOnce() {
    protectedPresentationFixture { client, tree, _, adapter, context, protected, _, _, _ in
      connectorSlots(1) { storage in
        guard var links = GpuOutputProtectionRegistry(slots: storage),
          let connector = links.register(adapter: adapter, connector: 9),
          links.report(connector, device: 55, slotEpoch: 77, state: .protected(level: 3))
        else { return XCTFail("connector rejected") }
        XCTAssertEqual(
          links.takeChange(connector),
          GpuLinkChange(connector: 9, state: .protected(level: 3), downgraded: false))
        XCTAssertNil(links.takeChange(connector), "one change was reported twice")
        guard
          let frame = links.admit(
            connector: connector, context: context, resource: protected, requiredLevel: 2,
            client: client, tree: tree)
        else { return XCTFail("protected frame rejected") }
        XCTAssertTrue(links.stillProtected(frame))
        // An unchanged report is not a change.
        XCTAssertTrue(
          links.report(connector, device: 55, slotEpoch: 77, state: .protected(level: 3)))
        XCTAssertNil(links.takeChange(connector))
        XCTAssertTrue(links.stillProtected(frame))

        // The link drops and renegotiates before anyone looks.
        XCTAssertTrue(links.report(connector, device: 55, slotEpoch: 77, state: .unprotected))
        XCTAssertFalse(links.stillProtected(frame))
        XCTAssertTrue(
          links.report(connector, device: 55, slotEpoch: 77, state: .protected(level: 3)))
        XCTAssertFalse(
          links.stillProtected(frame),
          "a frame admitted before a downgrade reached the renegotiated link")
        XCTAssertEqual(
          links.takeChange(connector),
          GpuLinkChange(connector: 9, state: .protected(level: 3), downgraded: true),
          "a downgrade between two reads was lost")
        XCTAssertNil(links.takeChange(connector))
        // A new admission against the new negotiation is good.
        guard
          let next = links.admit(
            connector: connector, context: context, resource: protected, requiredLevel: 2,
            client: client, tree: tree)
        else { return XCTFail("renegotiated link rejected") }
        XCTAssertTrue(links.stillProtected(next))
        // A downgrade that still satisfies the content is still a downgrade
        // of the negotiation the frame was admitted against.
        XCTAssertTrue(
          links.report(connector, device: 55, slotEpoch: 77, state: .protected(level: 2)))
        XCTAssertFalse(links.stillProtected(next))
        XCTAssertEqual(links.takeChange(connector)?.downgraded, true)
      }
    }
  }

  func testReportsAreBoundToTheDriverEpochAndRemovalIsDrainGated() {
    protectedPresentationFixture { client, tree, _, adapter, context, protected, _, _, _ in
      connectorSlots(1) { storage in
        guard var links = GpuOutputProtectionRegistry(slots: storage),
          let connector = links.register(adapter: adapter, connector: 4)
        else { return XCTFail("connector rejected") }
        XCTAssertNil(links.register(adapter: adapter, connector: 5), "capacity was exceeded")
        XCTAssertFalse(
          links.report(connector, device: 55, slotEpoch: 76, state: .protected(level: 9)),
          "a stale driver epoch reported protection")
        XCTAssertFalse(
          links.report(connector, device: 56, slotEpoch: 77, state: .protected(level: 9)),
          "another device reported protection")
        XCTAssertFalse(
          links.report(connector, device: 55, slotEpoch: 77, state: .protected(level: 0)))
        XCTAssertEqual(links.state(connector), .disconnected)
        XCTAssertTrue(
          links.report(connector, device: 55, slotEpoch: 77, state: .protected(level: 1)))
        guard
          let frame = links.admit(
            connector: connector, context: context, resource: protected, requiredLevel: 1,
            client: client, tree: tree)
        else { return XCTFail("protected frame rejected") }
        XCTAssertFalse(links.remove(connector, scanoutDrained: { false }))
        XCTAssertTrue(links.stillProtected(frame))
        XCTAssertTrue(links.remove(connector, scanoutDrained: { true }))
        XCTAssertFalse(links.stillProtected(frame), "a removed connector still carried a frame")
        XCTAssertNil(links.state(connector))
        guard let reused = links.register(adapter: adapter, connector: 4) else {
          return XCTFail("slot reuse rejected")
        }
        XCTAssertNotEqual(reused, connector)
        XCTAssertEqual(links.state(reused), .disconnected)
        XCTAssertFalse(links.stillProtected(frame))
      }
    }
  }

  func testProtectedMemoryHasNoUnprotectedExit() {
    protectedPresentationFixture { _, _, _, _, _, protected, plain, _, _ in
      let exits: [GpuContentPath] = [
        .cpuMapping(read: true, protectedMapping: false), .compression, .swap, .capture,
        .debugging,
      ]
      for path in exits {
        XCTAssertFalse(GpuProtectedContent.permits(path, resource: protected), "\(path)")
        XCTAssertTrue(GpuProtectedContent.permits(path, resource: plain), "\(path)")
      }
      XCTAssertTrue(
        GpuProtectedContent.permits(
          .cpuMapping(read: true, protectedMapping: true), resource: protected))
      XCTAssertTrue(
        GpuProtectedContent.permits(
          .cpuMapping(read: false, protectedMapping: false), resource: protected))
    }
  }
}

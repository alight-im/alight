import TarwinGPU
import TarwinObject
import XCTest

private func videoEntitlement(_ index: UInt32) -> UInt64 {
  guard let bit = TarwinEntitlement.kmetal(index) else { fatalError("bad entitlement") }
  return bit
}

private func videoSlots<T>(
  _ count: Int, _ body: (UnsafeMutableBufferPointer<GpuVideoSessionSlot>) -> T
) -> T {
  let slots = UnsafeMutableBufferPointer<GpuVideoSessionSlot>.allocate(capacity: count)
  slots.initialize(repeating: GpuVideoSessionSlot())
  defer {
    slots.deinitialize()
    slots.deallocate()
  }
  return body(slots)
}

private func contextSlots<T>(
  _ count: Int, _ body: (UnsafeMutableBufferPointer<GpuContextSlot>) -> T
) -> T {
  let slots = UnsafeMutableBufferPointer<GpuContextSlot>.allocate(capacity: count)
  slots.initialize(repeating: GpuContextSlot())
  defer {
    slots.deinitialize()
    slots.deallocate()
  }
  return body(slots)
}

private func videoDescriptor(
  _ kind: GpuVideoSessionKind = .decode, protected: Bool = false,
  codec: UInt32 = 7, width: ClosedRange<UInt32> = 64...1280,
  height: ClosedRange<UInt32> = 64...720, references: UInt32 = 4
) -> GpuVideoSessionDescriptor? {
  GpuVideoSessionDescriptor(
    kind: kind, codec: codec, profile: 3, level: 2,
    minWidth: width.lowerBound, maxWidth: width.upperBound,
    minHeight: height.lowerBound, maxHeight: height.upperBound,
    referenceCapacity: references, outputFormat: 9, protected: protected)
}

private func videoCapability(
  _ kind: GpuVideoSessionKind = .decode,
  codec: UInt32 = 7, outputFormat: UInt32 = 9,
  width: ClosedRange<UInt32> = 32...1920, height: ClosedRange<UInt32> = 32...1080,
  references: UInt32 = 8, isolated: Bool = true, protectedPath: Bool = true
) -> GpuVideoCapabilityProof? {
  GpuVideoCapabilityProof(
    kind: kind, codec: codec, profile: 3, level: 2,
    minWidth: width.lowerBound, maxWidth: width.upperBound,
    minHeight: height.lowerBound, maxHeight: height.upperBound,
    referenceCapacity: references, outputFormat: outputFormat,
    isolated: isolated, protectedPath: protectedPath)
}

final class GpuVideoSessionTests: XCTestCase {
  private func makeContext(
    client: borrowing ProcessExecution, tree: borrowing JobTree,
    slots: UnsafeMutableBufferPointer<GpuContextSlot>, operations: UInt64
  ) -> GpuContextProof? {
    guard var registry = GpuContextRegistry(slots: slots),
      let adapter = GpuAdapterFacts(
        adapter: 44, device: 55, slotEpoch: 77,
        supportedOperations: operations, capabilities: 0, replacing: false)
    else { return nil }
    return registry.create(client: client, tree: tree, adapter: adapter, operations: operations)
  }

  func testSessionCreationComposesExactCapabilityEpochAndLiveEntitlements() {
    let decode = videoEntitlement(2)
    let encode = videoEntitlement(3)
    let protected = videoEntitlement(4)
    let all = decode | encode | protected
    accounting(entitlements: all, executableEntitlements: all) {
      client, _, tree, child, _, _ in
      contextSlots(1) { contextStorage in
        videoSlots(2) { sessionStorage in
          let operations = GpuOperationClass.videoDecode | GpuOperationClass.videoEncode
            | GpuOperationClass.protected
          guard let context = makeContext(
            client: client, tree: tree, slots: contextStorage, operations: operations),
            var sessions = GpuVideoSessionRegistry(slots: sessionStorage),
            let descriptor = videoDescriptor(protected: true),
            let capability = videoCapability()
          else { return XCTFail("valid session setup rejected") }

          for rejectedCapability in [
            videoCapability(.encode), videoCapability(codec: 8), videoCapability(outputFormat: 8),
            videoCapability(width: 32...1024), videoCapability(height: 32...600),
            videoCapability(references: 3), videoCapability(isolated: false),
            videoCapability(protectedPath: false),
          ] {
            guard let rejectedCapability else { return XCTFail() }
            XCTAssertNil(
              sessions.create(
                context: context, descriptor: descriptor,
                capability: rejectedCapability, client: client, tree: tree),
              "an unsupported or unisolated session shape was admitted")
          }
          guard let wrongEncode = videoDescriptor(.encode, protected: false),
            let unprotected = videoDescriptor(protected: false)
          else { return XCTFail() }
          // Capabilities are exact per operation-family shape; the same codec
          // facts do not create a protected session without protected class.
          var narrowed = tree.policy(child)!
          narrowed.entitlements = decode | encode
          XCTAssertTrue(tree.tighten(child, to: narrowed))
          XCTAssertNil(
            sessions.create(
              context: context, descriptor: descriptor, capability: capability,
              client: client, tree: tree),
            "protected session created after protected authority left the job ceiling")
          guard let open = sessions.create(
            context: context, descriptor: unprotected, capability: capability,
            client: client, tree: tree)
          else { return XCTFail("unprotected decode session rejected") }
          XCTAssertEqual(open.device, 55)
          XCTAssertEqual(open.slotEpoch, 77)
          XCTAssertEqual(open.descriptor, unprotected)
          XCTAssertEqual(
            sessions.proof(for: open.session, context: context, client: client, tree: tree),
            open)
          narrowed.entitlements = decode
          XCTAssertTrue(tree.tighten(child, to: narrowed))
          XCTAssertNil(
            sessions.create(
              context: context, descriptor: wrongEncode, capability: capability,
              client: client, tree: tree),
            "encode session created after encode authority left the job ceiling")

          XCTAssertFalse(sessions.remove(open.session, referencesDrained: { false }))
          XCTAssertEqual(sessions.count, 1)
          XCTAssertTrue(sessions.remove(open.session, referencesDrained: { true }))
          XCTAssertEqual(sessions.count, 0)
          XCTAssertNil(
            sessions.proof(for: open.session, context: context, client: client, tree: tree),
            "removed session generation resolved")
          guard let reused = sessions.create(
            context: context, descriptor: unprotected, capability: capability,
            client: client, tree: tree)
          else { return XCTFail("generation-safe reuse rejected") }
          XCTAssertNotEqual(reused.session, open.session)
        }
      }
    }
  }

  func testSessionObjectsAreExplicitSameContextAndProtectednessMatches() {
    let decode = videoEntitlement(2)
    let protected = videoEntitlement(4)
    let render = videoEntitlement(0)
    let all = decode | protected | render
    accounting(entitlements: all, executableEntitlements: all) {
      client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail("process handle rejected")
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 91, bytes: 8192, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: retire))
      contextSlots(1) { contextStorage in
        videoSlots(2) { sessionStorage in
          var resourceStorage = [GpuResourceSlot](repeating: GpuResourceSlot(), count: 3)
          resourceStorage.withUnsafeMutableBufferPointer { resourceSlots in
            let operations = GpuOperationClass.videoDecode | GpuOperationClass.protected
              | GpuOperationClass.render
            guard let context = makeContext(
              client: client, tree: tree, slots: contextStorage, operations: operations),
              var sessions = GpuVideoSessionRegistry(slots: sessionStorage),
              var resources = GpuResourceRegistry(slots: resourceSlots),
              let capability = videoCapability(),
              let plainDescriptor = videoDescriptor(protected: false),
              let protectedDescriptor = videoDescriptor(protected: true),
              let plainSession = sessions.create(
                context: context, descriptor: plainDescriptor, capability: capability,
                client: client, tree: tree),
              let protectedSession = sessions.create(
                context: context, descriptor: protectedDescriptor, capability: capability,
                client: client, tree: tree),
              let plainObject = resources.createBuffer(
                context: context, allocation: allocation, offset: 0, bytes: 4096,
                usage: GpuResourceUsage.videoReference,
                operations: GpuOperationClass.videoDecode, client: client, tree: tree),
              let protectedObject = resources.createBuffer(
                context: context, allocation: allocation, offset: 4096, bytes: 4096,
                usage: GpuResourceUsage.videoReference | GpuResourceUsage.protected,
                operations: GpuOperationClass.videoDecode | GpuOperationClass.protected,
                client: client, tree: tree),
              let renderOnly = resources.createBuffer(
                context: context, allocation: allocation, offset: 0, bytes: 2048,
                usage: GpuResourceUsage.rendering,
                operations: GpuOperationClass.render, client: client, tree: tree)
            else { return XCTFail("valid object/session setup rejected") }

            XCTAssertTrue(sessions.validateObject(plainObject, session: plainSession))
            XCTAssertFalse(
              sessions.validateObject(renderOnly, session: plainSession),
              "an object never admitted for the video operation became session evidence")
            XCTAssertFalse(
              sessions.validateObject(protectedObject, session: plainSession),
              "protected memory entered an unprotected session")
            XCTAssertTrue(sessions.validateObject(protectedObject, session: protectedSession))
            XCTAssertFalse(
              sessions.validateObject(plainObject, session: protectedSession),
              "unprotected memory entered a protected session")
          }
        }
      }
    }
  }
}

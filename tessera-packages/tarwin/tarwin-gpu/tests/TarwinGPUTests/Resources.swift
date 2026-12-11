import TarwinGPU
import TarwinObject
import XCTest

private func kmetalBit(_ index: UInt32) -> UInt64 {
  guard let bit = TarwinEntitlement.kmetal(index) else { fatalError("bad entitlement") }
  return bit
}

final class GpuResourceTests: XCTestCase {
  private func resourceStorage(
    _ capacity: Int, _ body: (UnsafeMutableBufferPointer<GpuResourceSlot>) -> Void
  ) {
    let slots = UnsafeMutableBufferPointer<GpuResourceSlot>.allocate(capacity: capacity)
    slots.initialize(repeating: GpuResourceSlot())
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    body(slots)
  }

  private func contextStorage(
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

  private func makeContext(
    client: borrowing ProcessExecution, tree: borrowing JobTree,
    slots: UnsafeMutableBufferPointer<GpuContextSlot>, operations: UInt64
  ) -> GpuContextProof? {
    guard var registry = GpuContextRegistry(slots: slots),
      let adapter = GpuAdapterFacts(
        adapter: 44, device: 55, slotEpoch: 77,
        supportedOperations: operations, capabilities: 0, replacing: false)
    else { return nil }
    return registry.create(
      client: client, tree: tree, adapter: adapter, operations: operations)
  }

  func testBufferAdmissionComposesChargeContextUsageAndExactRemoval() {
    let render = kmetalBit(0)
    accounting(entitlements: render, executableEntitlements: render) {
      client, driver, tree, child, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail("process handle rejected")
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 70, bytes: 8192, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: retire))
      contextStorage(1) { contextSlots in
        resourceStorage(2) { resourceSlots in
          guard let context = makeContext(
            client: client, tree: tree, slots: contextSlots,
            operations: GpuOperationClass.render),
            var resources = GpuResourceRegistry(slots: resourceSlots)
          else { return XCTFail("context or resource registry rejected") }

          XCTAssertNil(
            resources.createBuffer(
              context: context, allocation: allocation, offset: 4096, bytes: 4097,
              usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
              client: client, tree: tree),
            "an overflowing linear range admitted")
          XCTAssertNil(
            resources.createBuffer(
              context: context, allocation: allocation, offset: 0, bytes: 4096,
              usage: GpuResourceUsage.blitSource, operations: GpuOperationClass.compute,
              client: client, tree: tree),
            "a blit resource admitted without render-class authority")
          XCTAssertNil(
            resources.createBuffer(
              context: context, allocation: allocation, offset: 0, bytes: 4096,
              usage: 0, operations: GpuOperationClass.render,
              client: client, tree: tree),
            "a usageless object admitted")
          guard let resource = resources.createBuffer(
            context: context, allocation: allocation, offset: 1024, bytes: 4096,
            usage: GpuResourceUsage.rendering | GpuResourceUsage.sharing,
            operations: GpuOperationClass.render, client: client, tree: tree)
          else { return XCTFail("valid buffer rejected") }
          XCTAssertEqual(resources.count, 1)
          XCTAssertEqual(resource.process, client.member)
          XCTAssertEqual(resource.context, context.context)
          XCTAssertEqual(resource.device, 55)
          XCTAssertEqual(resource.slotEpoch, 77)
          XCTAssertEqual(resource.allocation, 70)
          XCTAssertEqual(resource.memoryObject, 0)
          XCTAssertFalse(resource.texture)
          XCTAssertEqual(resource.offset, 1024)
          XCTAssertEqual(resource.bytes, 4096)
          XCTAssertEqual(
            resources.proof(
              for: resource.resource, context: context, usage: GpuResourceUsage.rendering,
              operations: GpuOperationClass.render, client: client, tree: tree),
            resource)
          XCTAssertNil(
            resources.proof(
              for: resource.resource, context: context, usage: GpuResourceUsage.scanout,
              operations: GpuOperationClass.render, client: client, tree: tree),
            "usage absent at creation passed command validation")
          XCTAssertNil(
            resources.proof(
              for: resource.resource &+ (1 << 12), context: context,
              usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
              client: client, tree: tree),
            "a future generation resolved before reuse")
          XCTAssertNil(
            resources.proof(
              for: context.context, context: context, usage: GpuResourceUsage.rendering,
              operations: GpuOperationClass.render, client: client, tree: tree),
            "a context ticket type-confused as a resource")
          XCTAssertFalse(resources.remove(resource.resource) { false })
          XCTAssertTrue(resources.remove(resource.resource) { true })
          XCTAssertEqual(resources.count, 0)
          XCTAssertNil(
            resources.proof(
              for: resource.resource, context: context, usage: GpuResourceUsage.rendering,
              operations: GpuOperationClass.render, client: client, tree: tree),
            "a removed object remained usable")
          guard let reused = resources.createBuffer(
            context: context, allocation: allocation, offset: 0, bytes: 1024,
            usage: GpuResourceUsage.sharing, operations: GpuOperationClass.render,
            client: client, tree: tree)
          else { return XCTFail("generation reuse rejected") }
          XCTAssertEqual(reused.resource & 0xfff, resource.resource & 0xfff)
          XCTAssertNotEqual(reused.resource, resource.resource)
          guard var narrowed = tree.policy(child) else { return XCTFail("job policy missing") }
          narrowed.entitlements = 0
          XCTAssertTrue(tree.tighten(child, to: narrowed))
          XCTAssertNil(
            resources.proof(
              for: reused.resource, context: context, usage: GpuResourceUsage.sharing,
              operations: GpuOperationClass.render, client: client, tree: tree),
            "an admitted object remained usable after its job ceiling lost render")
          XCTAssertNil(
            resources.createBuffer(
              context: context, allocation: allocation, offset: 0, bytes: 1024,
              usage: GpuResourceUsage.sharing, operations: GpuOperationClass.render,
              client: client, tree: tree),
            "object creation reused a stale context proof after entitlement tightening")
        }
      }
    }
  }

  func testForeignContextAndUnchargedOrDeviceLocalUnboundAllocationAreDenied() {
    let render = kmetalBit(0)
    accounting(entitlements: render, executableEntitlements: render) {
      client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail("process handle rejected")
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 3)
      var system = GpuAllocation(id: 71, bytes: 4096, backing: .system)!
      var local = GpuAllocation(id: 72, bytes: 4096, backing: .deviceLocal)!
      var firmware = GpuAllocation(id: 79, bytes: 4096, backing: .firmwareResident)!
      XCTAssertTrue(
        footprint.charge(
          &system, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: retire))
      XCTAssertTrue(
        footprint.charge(
          &local, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: retire))
      XCTAssertTrue(
        footprint.charge(
          &firmware, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: retire))
      contextStorage(3) { contextSlots in
        resourceStorage(2) { resourceSlots in
          guard var contexts = GpuContextRegistry(slots: contextSlots),
            let adapter = GpuAdapterFacts(
              adapter: 44, device: 55, slotEpoch: 77,
              supportedOperations: GpuOperationClass.render, capabilities: 0,
              replacing: false),
            let foreignAdapter = GpuAdapterFacts(
              adapter: 45, device: 56, slotEpoch: 77,
              supportedOperations: GpuOperationClass.render, capabilities: 0,
              replacing: false),
            let first = contexts.create(
              client: client, tree: tree, adapter: adapter,
              operations: GpuOperationClass.render),
            let second = contexts.create(
              client: client, tree: tree, adapter: adapter,
              operations: GpuOperationClass.render),
            let foreignDevice = contexts.create(
              client: client, tree: tree, adapter: foreignAdapter,
              operations: GpuOperationClass.render),
            var resources = GpuResourceRegistry(slots: resourceSlots)
          else { return XCTFail("valid setup rejected") }
          let uncharged = GpuAllocation(id: 73, bytes: 4096, backing: .system)!
          XCTAssertNil(
            resources.createBuffer(
              context: first, allocation: uncharged, offset: 0, bytes: 4096,
              usage: GpuResourceUsage.sharing, operations: GpuOperationClass.render,
              client: client, tree: tree),
            "an uncharged allocation became a resource")
          XCTAssertNil(
            resources.createBuffer(
              context: first, allocation: local, offset: 0, bytes: 4096,
              usage: GpuResourceUsage.sharing, operations: GpuOperationClass.render,
              client: client, tree: tree),
            "device-local memory admitted before exact object binding")
          XCTAssertNil(
            resources.createBuffer(
              context: first, allocation: firmware, offset: 0, bytes: 4096,
              usage: GpuResourceUsage.sharing, operations: GpuOperationClass.render,
              client: client, tree: tree),
            "firmware-resident memory became an ordinary render resource")
          guard let aperture = GpuMemoryAperture(
            deviceBase: 0x10_0000, deviceBytes: 0x1000, pageBytes: 0x1000)
          else { return XCTFail("valid aperture rejected") }
          let records = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 1)
          records.initialize(repeating: DeviceMemoryRecord())
          defer {
            records.deinitialize()
            records.deallocate()
          }
          let ids = KoidSource()
          let physical = gpuTestMemoryObject(ids)
          defer { releaseGpuTestObject(physical) }
          guard var memory = DeviceMemoryTable(storage: records, aperture: aperture, device: 55),
            memory.register(base: 0x10_0000, bytes: 4096, cpuVisible: false),
            memory.bindAllocation(&local, base: 0x10_0000, memoryObject: physical)
          else { return XCTFail("device-local object binding rejected") }
          XCTAssertNil(
            resources.createBuffer(
              context: foreignDevice, allocation: local, offset: 0, bytes: 4096,
              usage: GpuResourceUsage.sharing, operations: GpuOperationClass.render,
              client: client, tree: tree),
            "one device's aperture allocation admitted to another device's context")
          guard let localObject = resources.createBuffer(
            context: first, allocation: local, offset: 0, bytes: 4096,
            usage: GpuResourceUsage.sharing, operations: GpuOperationClass.render,
            client: client, tree: tree)
          else { return XCTFail("bound device-local allocation rejected") }
          XCTAssertEqual(localObject.memoryObject, physical.pointee.koid)
          guard let object = resources.createBuffer(
            context: first, allocation: system, offset: 0, bytes: 4096,
            usage: GpuResourceUsage.sharing, operations: GpuOperationClass.render,
            client: client, tree: tree)
          else { return XCTFail("charged system allocation rejected") }
          XCTAssertNil(
            resources.proof(
              for: object.resource, context: second, usage: GpuResourceUsage.sharing,
              operations: GpuOperationClass.render, client: client, tree: tree),
            "a sibling context reused another context-local object ID")
        }
      }
    }
  }

  func testTextureUsageRequiresExactVideoAndProtectedClassAuthority() {
    XCTAssertFalse(
      GpuResourceUsage.validClassAuthority(
        GpuResourceUsage.scanout, operations: GpuOperationClass.compute),
      "scanout bypassed render-class authority")
    XCTAssertTrue(
      GpuResourceUsage.validClassAuthority(
        GpuResourceUsage.scanout, operations: GpuOperationClass.render))
    let render = kmetalBit(0)
    let decode = kmetalBit(2)
    let protected = kmetalBit(4)
    let all = render | decode | protected
    accounting(entitlements: all, executableEntitlements: all, footprint: 32768) {
      client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail("process handle rejected")
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 74, bytes: 16384, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: retire))
      contextStorage(1) { contextSlots in
        resourceStorage(2) { resourceSlots in
          let operations = GpuOperationClass.render | GpuOperationClass.videoDecode
            | GpuOperationClass.protected
          guard let context = makeContext(
            client: client, tree: tree, slots: contextSlots, operations: operations),
            var resources = GpuResourceRegistry(slots: resourceSlots),
            let texture = GpuTextureDescriptor(
              width: 64, height: 64, format: 1, layout: 1, memoryBytes: 4096)
          else { return XCTFail("valid texture setup rejected") }
          XCTAssertNil(GpuTextureDescriptor(width: 0, height: 64, format: 1, layout: 1, memoryBytes: 1))
          XCTAssertNil(GpuTextureDescriptor(width: 64, height: 64, format: 0, layout: 1, memoryBytes: 1))
          XCTAssertNil(GpuTextureDescriptor(width: 64, height: 64, format: 1, layout: 1, memoryBytes: 0))
          XCTAssertNil(
            resources.createTexture(
              context: context, allocation: allocation, descriptor: texture, offset: 0,
              usage: GpuResourceUsage.videoReference, operations: GpuOperationClass.render,
              client: client, tree: tree),
            "video reference admitted without a video operation class")
          XCTAssertNil(
            resources.createTexture(
              context: context, allocation: allocation, descriptor: texture, offset: 0,
              usage: GpuResourceUsage.protected, operations: GpuOperationClass.videoDecode,
              client: client, tree: tree),
            "protected memory admitted without protected-class authority")
          guard let object = resources.createTexture(
            context: context, allocation: allocation, descriptor: texture, offset: 8192,
            usage: GpuResourceUsage.videoReference | GpuResourceUsage.protected,
            operations: GpuOperationClass.videoDecode | GpuOperationClass.protected,
            client: client, tree: tree)
          else { return XCTFail("valid protected video texture rejected") }
          XCTAssertTrue(object.texture)
          XCTAssertEqual(object.offset, 8192)
          XCTAssertEqual(object.bytes, 4096)
          XCTAssertEqual(object.width, 64)
          XCTAssertEqual(object.height, 64)
          XCTAssertEqual(object.depth, 1)
          XCTAssertEqual(object.layers, 1)
          XCTAssertEqual(object.mipLevels, 1)
          XCTAssertEqual(object.sampleCount, 1)
          XCTAssertEqual(object.format, 1)
          XCTAssertEqual(object.layout, 1)
          XCTAssertEqual(object.compression, 0)
          XCTAssertNotNil(
            resources.proof(
              for: object.resource, context: context, usage: GpuResourceUsage.videoReference,
              operations: GpuOperationClass.videoDecode, client: client, tree: tree))
        }
      }
    }
  }

  func testRemovalDoesNotPollDrainEvidenceForInvalidOrStaleTickets() {
    let render = kmetalBit(0)
    accounting(entitlements: render, executableEntitlements: render) {
      client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail("process handle rejected")
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 75, bytes: 4096, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: retire))
      contextStorage(1) { contextSlots in
        resourceStorage(1) { resourceSlots in
          guard let context = makeContext(
            client: client, tree: tree, slots: contextSlots,
            operations: GpuOperationClass.render),
            var resources = GpuResourceRegistry(slots: resourceSlots),
            let object = resources.createBuffer(
              context: context, allocation: allocation, offset: 0, bytes: 4096,
              usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
              client: client, tree: tree)
          else { return XCTFail("valid resource rejected") }
          var calls = 0
          let probe = {
            calls += 1
            return true
          }
          let malformed = resources.remove(0, referencesDrained: probe)
          let stale = resources.remove(object.resource &+ (1 << 12), referencesDrained: probe)
          XCTAssertEqual([calls, malformed ? 1 : 0, stale ? 1 : 0], [0, 0, 0])
        }
      }
    }
  }
}

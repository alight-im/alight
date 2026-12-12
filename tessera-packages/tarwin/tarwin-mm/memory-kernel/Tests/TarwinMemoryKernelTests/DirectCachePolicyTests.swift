import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// `KernelMemorySpace.setObjectCachePolicy` is the composition's own
/// cache-policy mutation: the device-memory composition applying the MMIO
/// caching a published object must carry, with no Memory call of its own.
/// These tests hold it to `Memory.setCachePolicy`'s exact behavioral
/// contract — the domain is the whole backing object, every consumer leaves
/// every processor and every bound device before the attribute mutates, and
/// refusal precedes any change — because a composition that edited the
/// object record directly would leave processors and devices caching frames
/// under mixed attributes, the coherence failure section 13.3 forbids.
final class DirectCachePolicyTests: XCTestCase {
  private let base: UInt64 = 0x800_0070_0000

  /// Create a composition-owned anonymous object of `pages` pages, exactly
  /// as a kernel subsystem building device or DMA memory does.
  private func createObject(_ host: Host, pages: Int) -> MemoryObjectHandle? {
    let created: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.create(kind: .anonymous, pages: pages)
    }
    return created ?? nil
  }

  /// The composition path itself: mutate the backing domain of `object` to
  /// the attribute word `policy`.
  private func mutate(
    _ host: Host, _ object: MemoryObjectHandle, policy: UInt64
  ) -> Bool? {
    KernelMemorySpace<HostLock>.setObjectCachePolicy(
      UnsafePointer(host.memory), object: object, policy: policy, machine: host.machine())
  }

  /// Map the object into the client's space through the composition's own
  /// map path, as the device-memory composition publishing an object does.
  private func map(
    _ host: Host, _ client: inout Client, _ object: MemoryObjectHandle,
    pages: UInt64, at address: UInt64
  ) -> UInt64? {
    guard let map = client.process.pointee.initialMap else { return nil }
    _ = client.memory.call(
      TarwinCall.memoryReserve, [pages * Host.pageSize, Host.pageSize, address])
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapObject(
      UnsafePointer(host.memory),
      object: object, offset: 0, size: pages * Host.pageSize,
      protection: Client.readWrite, rights: TarwinRights.read | TarwinRights.write,
      at: address, in: map, machine: host.machine())
    return placed ?? nil
  }

  /// A mutation withdraws the published translation before the attribute
  /// changes, and the next fault publishes the object's live policy.
  func testMutationRevokesThenRepublishesNewPolicy() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .writeBack)

    XCTAssertEqual(mutate(host, object, policy: 1), true)

    // The consumer of the old attribute is gone before the mutation
    // completed; nothing republishes it, because publication is the fault
    // path's and the fault carries the object's live attribute.
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .writeCombining)
  }

  /// Write-back is a valid mutation target too: the attribute words are the
  /// call layer's own and nothing about the composition path narrows them.
  func testWriteBackRoundTrip() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)

    XCTAssertEqual(mutate(host, object, policy: 1), true)
    XCTAssertEqual(mutate(host, object, policy: 0), true)
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .writeBack)
  }

  /// An attribute word outside the call layer's four is refused before any
  /// validation of the object itself, and nothing changes.
  func testInvalidPolicyWordIsRefused() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)

    XCTAssertEqual(mutate(host, object, policy: 4), false)
    XCTAssertEqual(mutate(host, object, policy: UInt64.max), false)

    // The refusal preceded every edit: the published translation still
    // stands, exactly as a refused Memory call changes nothing.
    XCTAssertNotNil(host.translation(client.process, base))
  }

  /// Ordinary RAM never becomes uncached or device memory through the
  /// composition, exactly as it never can through a Memory call: mixing
  /// device caching attributes into RAM backing is forbidden whoever asks.
  func testUncachedAndDeviceAreRefusedOnOrdinaryRAM() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)

    XCTAssertEqual(mutate(host, object, policy: 2), false)
    XCTAssertEqual(mutate(host, object, policy: 3), false)

    XCTAssertNotNil(host.translation(client.process, base))
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .writeBack)
  }

  /// The revocation domain is backing sharing, not one address space: an
  /// object published into one space and a shared window of the same backing
  /// published into another both lose their consumers before the attribute
  /// mutates, because the domain is every frame of the backing object however
  /// it is reached. The composition maps both because the device-memory
  /// composition publishing one object through several views is exactly the
  /// shape the path exists for.
  func testMutationRevokesConsumersAcrossAddressSpaces() {
    let host = Host()
    var first = Client(host)
    var second = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let windowed: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.sliceShared(object, offset: 0, count: 1)
    }
    guard let window = windowed ?? nil else {
      return XCTFail("shared window creation refused")
    }
    let secondBase = base + 2 * Host.pageSize
    XCTAssertEqual(map(host, &first, object, pages: 1, at: base), base)
    XCTAssertEqual(map(host, &second, window, pages: 1, at: secondBase), secondBase)
    XCTAssertEqual(host.fault(first.process, base, .read), .resume)
    XCTAssertEqual(host.fault(second.process, secondBase, .read), .resume)
    XCTAssertNotNil(host.translation(first.process, base))
    XCTAssertNotNil(host.translation(second.process, secondBase))

    XCTAssertEqual(mutate(host, object, policy: 1), true)

    XCTAssertNil(host.translation(first.process, base))
    XCTAssertNil(host.translation(second.process, secondBase))
    XCTAssertEqual(host.fault(first.process, base, .read), .resume)
    XCTAssertEqual(host.fault(second.process, secondBase, .read), .resume)
    XCTAssertEqual(host.translation(first.process, base)?.cachePolicy, .writeCombining)
    XCTAssertEqual(host.translation(second.process, secondBase)?.cachePolicy, .writeCombining)
  }

  /// A device that refuses its invalidation refuses the whole mutation:
  /// the attribute stays unchanged even though translations the partial
  /// revocation already withdrew legitimately fault again, and a later
  /// fault republishes exactly the old policy.
  func testRefusedDeviceInvalidationLeavesAttributeUnchanged() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    guard let name = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    XCTAssertNotNil(host.memory.pointee.bindDeviceMemory(device: 7, pasid: 3, ofAddressSpace: name))
    host.deviceInvalidationFails = true

    XCTAssertEqual(mutate(host, object, policy: 1), false)

    // The device was asked for exactly the range the object occupied in the
    // bound space; its refusal ended the mutation before the attribute edit.
    XCTAssertTrue(
      host.deviceInvalidations.contains { invalidation in
        invalidation.device == 7 && invalidation.pasid == 3 && invalidation.base == base
          && invalidation.size == Host.pageSize
      })
    host.deviceInvalidationFails = false
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .writeBack)
  }

  /// Memory a device owns admits every attribute, including uncached and
  /// device — the composition wiring MMIO is exactly the publisher these
  /// attributes exist for — and the mutation revokes and republishes as for
  /// RAM.
  func testDeviceMemoryAdmitsDeviceAttributes() {
    let host = Host(deviceFrames: 1)
    var client = Client(host)
    // The last frame of the fixture's memory, claimed before any demand-zero
    // allocation can reach it, stands in for the device's MMIO range. The
    // object space indexes physical objects by frame number, so the base is
    // the frame index in pages, not the fixture's published physical base.
    let physicalBase = 31 * Host.pageSize
    let created: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.create(
        kind: .physical, pages: 1, physicalBase: physicalBase, physicalUse: .mmioRange)
    }
    guard let object = created ?? nil else {
      return XCTFail("device object creation refused")
    }
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .device)

    XCTAssertEqual(mutate(host, object, policy: 2), true)
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .uncached)

    XCTAssertEqual(mutate(host, object, policy: 3), true)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .device)
  }

  /// A handle the object space cannot resolve a backing domain for — here
  /// the stale handle of an object already destroyed — is refused with
  /// nothing changed.
  func testUnresolvableObjectIsRefused() {
    let host = Host()
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let destroyed: Bool? = host.memory.pointee.serialized {
      host.composition.pointee.objects.destroy(object)
    }
    XCTAssertEqual(destroyed, true)
    XCTAssertEqual(mutate(host, object, policy: 1), false)
  }
}

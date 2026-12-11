import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinSyscall
import XCTest

private final class DeviceFaultResult: @unchecked Sendable {
  var value: ObjectFaultResolution? = nil
}

/// Shared virtual addressing with devices (Tarwin section 13.12) over the
/// kernel memory space: bindings, device fault servicing, and the
/// propagation of memory revocation to device translation caches.
final class SharedVirtualTests: XCTestCase {
  private let base: UInt64 = 0x800_0040_0000
  private let page: UInt64 = 4096

  private func reclaim(_ host: Host) -> ReclaimMechanism? {
    host.memory.pointee.reclaimStep(
      device: .laptop, coldThreshold: .max, translations: host.translations,
      invalidateDevice: { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(
          device: device, pasid: pasid, base: base, size: size)
      })
  }

  /// Compress the one page of the mapping at `base` through reclamation.
  private func compress(_ host: Host, _ client: Client) -> Bool {
    for _ in 0..<8 where backing(host, client) == .resident {
      guard let step = reclaim(host), step != .exhausted else { return false }
    }
    return backing(host, client) == .compressed
  }

  /// The backing state of the page at `base` in `client`'s address space.
  private func backing(_ host: Host, _ client: Client) -> FaultBacking? {
    guard let map = client.process.pointee.initialMap,
      let mapped = host.memory.pointee.mappedPage(at: base, in: map)
    else { return nil }
    return host.composition.pointee.objects.faultBacking(mapped.object, page: mapped.page)
  }

  private func mappedClient(_ host: Host) -> Client {
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    return client
  }

  /// Service a device page request as the composition's device layer does.
  private func serve(_ host: Host, device: UInt64, pasid: UInt32, process: UInt64,
    address: UInt64, write: Bool, execute: Bool = false, epochOverride: UInt64? = nil
  ) -> ObjectFaultResolution? {
    let epoch = epochOverride
      ?? host.memory.pointee.devicePageTableEpoch(device: device, pasid: pasid, process: process)
      ?? 0
    return host.memory.pointee.serviceDeviceFault(
      DevicePageRequest(
        kind: .pageRequestInterface, device: device, pasid: pasid, process: process,
        address: address, write: write, execute: execute, pageTableEpoch: epoch),
      translations: host.translations,
      invalidateDevice: { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(
          device: device, pasid: pasid, base: base, size: size)
      })
  }

  private func bind(_ host: Host, _ client: Client, device: UInt64 = 9, pasid: UInt32 = 4)
    -> SharedVirtualBindingHandle?
  {
    guard let map = client.process.pointee.initialMap else { return nil }
    return host.memory.pointee.bindDeviceMemory(device: device, pasid: pasid, ofAddressSpace: map)
  }

  func testReclamationInvalidatesTheDeviceTranslationsOfABoundProcess() {
    let host = Host()
    let client = mappedClient(host)
    let before = host.deviceInvalidationCount()
    // Nothing is invalidated for a process no device is bound to.
    XCTAssertTrue(compress(host, client))
    XCTAssertEqual(host.deviceInvalidationCount(), before)
    XCTAssertEqual(backing(host, client), .compressed)

    // Bind and fault the page back in, then reclaim again: the device
    // translation cache is invalidated for exactly the mapping's range.
    guard bind(host, client) != nil else { return XCTFail("bind") }
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertEqual(backing(host, client), .resident)
    XCTAssertTrue(compress(host, client))
    guard let last = host.deviceInvalidations.last else {
      return XCTFail("no device invalidation")
    }
    XCTAssertEqual(last.device, 9)
    XCTAssertEqual(last.pasid, 4)
    XCTAssertEqual(last.base, base)
    XCTAssertEqual(last.size, page)
  }

  func testADeviceInvalidationRefusalKeepsThePageResident() {
    let host = Host()
    let client = mappedClient(host)
    guard bind(host, client) != nil else { return XCTFail("bind") }
    host.deviceInvalidationFails = true
    // Reclamation cannot take the page while its device translation
    // survives: the backing stays resident. The processor's own
    // translation, revoked first, costs the owner a fault, as a table
    // refusal's does.
    for _ in 0..<8 {
      guard let step = reclaim(host), step != .exhausted else { break }
    }
    XCTAssertEqual(backing(host, client), .resident)
    host.deviceInvalidationFails = false
    XCTAssertTrue(compress(host, client))
    XCTAssertEqual(backing(host, client), .compressed)
  }

  func testADevicePageRequestIsServicedLikeACpuFault() {
    let host = Host()
    var client = mappedClient(host)
    guard let map = client.process.pointee.initialMap else { return XCTFail("no address space") }
    guard bind(host, client) != nil else { return XCTFail("bind") }
    // A read request publishes read-only, as a processor's read fault
    // does; a write request on the exclusively owned frame publishes
    // writable. Execute is never published for data.
    let read = serve(host, device: 9, pasid: 4, process: map,
      address: base, write: false, execute: false)
    XCTAssertEqual(read?.permission, .mapReadOnly)
    let unauthenticated = serve(host, device: 9, pasid: 4, process: map,
      address: base, write: false, execute: false, epochOverride: 0)
    XCTAssertEqual(unauthenticated?.permission, .exception)
    let write = serve(host, device: 9, pasid: 4, process: map,
      address: base, write: true, execute: false)
    XCTAssertEqual(write?.permission, .mapWritable)
    // A writable device answer grants write authority without a processor
    // publication or a later kernel observation. The grant itself is write
    // evidence of exactly the requested base page.
    let deviceWrittenObject = client.create(pages: 1).first
    let deviceWrittenBase = base + page
    XCTAssertEqual(client.map(deviceWrittenObject, pages: 1, at: deviceWrittenBase).status, 0)
    let deviceWrite = serve(host, device: 9, pasid: 4, process: map,
      address: deviceWrittenBase, write: true, execute: false)
    XCTAssertEqual(deviceWrite?.permission, .mapWritable)
    guard let deviceWritten = host.memory.pointee.mappedPage(at: deviceWrittenBase, in: map)
    else { return XCTFail("no device-written mapping") }
    let deviceWriteDirty = host.memory.pointee.serialized {
      host.composition.pointee.objects.pageDebugState(
        deviceWritten.object, page: deviceWritten.page)?.dirty
    } ?? nil
    XCTAssertEqual(deviceWriteDirty, true)
    let execute = serve(host, device: 9, pasid: 4, process: map,
      address: base, write: false, execute: true)
    XCTAssertEqual(execute?.permission, .exception)
    // A tuple that was never bound is an exception.
    let unbound = serve(host, device: 9, pasid: 5, process: map,
      address: base, write: false, execute: false)
    XCTAssertEqual(unbound?.permission, .exception)
    // Compress the page; the device fault restores it exactly as a CPU
    // fault would, and the word the page held reads back.
    XCTAssertTrue(compress(host, client))
    XCTAssertEqual(backing(host, client), .compressed)
    let restored = serve(host, device: 9, pasid: 4, process: map,
      address: base, write: false, execute: false)
    XCTAssertEqual(restored?.permission, .mapReadOnly)
    XCTAssertEqual(backing(host, client), .resident)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the fault published nothing")
    }
    XCTAssertEqual(host.load(leaf), 5)
  }

  func testTeardownDropsBindingsAndInvalidatesTheWholeRange() {
    let host = Host()
    let client = mappedClient(host)
    guard let map = client.process.pointee.initialMap else { return XCTFail("no address space") }
    guard bind(host, client, device: 9, pasid: 4) != nil,
      bind(host, client, device: 11, pasid: 2) != nil
    else { return XCTFail("bind") }
    let before = host.deviceInvalidationCount()
    // End the process as its exit does, and settle the teardown.
    client.exit()
    host.tick()
    // Both bindings were dropped with one whole-range invalidation each.
    let invalidations = host.deviceInvalidations
    XCTAssertEqual(host.deviceInvalidationCount(), before + 2)
    let devices = invalidations.suffix(2).map { $0.device }.sorted()
    XCTAssertEqual(devices, [9, 11])
    for invalidation in invalidations.suffix(2) {
      XCTAssertEqual(invalidation.base, 0)
      XCTAssertEqual(invalidation.size, UInt64(1) << 47)
    }
    // A device page request of the dead process is never serviced.
    let stale = serve(host, device: 9, pasid: 4, process: map,
      address: base, write: false, execute: false)
    XCTAssertEqual(stale?.permission, .exception)
  }

  func testUnbindRunsTheRetirementInvalidationUnderTheMemoryLock() {
    let host = Host()
    let client = mappedClient(host)
    guard let map = client.process.pointee.initialMap else { return XCTFail("no address space") }
    guard let binding = bind(host, client) else { return XCTFail("bind") }
    guard let retiredEpoch = host.memory.pointee.devicePageTableEpoch(
      device: 9, pasid: 4, process: map)
    else { return XCTFail("no page-table epoch") }
    var retired: (device: UInt64, pasid: UInt32, process: UInt64)?
    let refused = host.memory.pointee.unbindDeviceMemory(binding) { device, pasid, process in
      retired = (device, pasid, process)
      return false
    }
    XCTAssertFalse(refused)
    XCTAssertEqual(retired?.device, 9)
    XCTAssertEqual(retired?.pasid, 4)
    XCTAssertEqual(retired?.process, map)
    // A refused unbind keeps the binding serviced.
    let still = serve(host, device: 9, pasid: 4, process: map,
      address: base, write: true, execute: false)
    XCTAssertEqual(still?.permission, .mapWritable)
    XCTAssertTrue(host.memory.pointee.unbindDeviceMemory(binding) { _, _, _ in true })
    let gone = serve(host, device: 9, pasid: 4, process: map,
      address: base, write: false, execute: false)
    XCTAssertEqual(gone?.permission, .exception)

    // Rebinding the same hardware tuple is a new translation context. The
    // replacement is serviced through its own epoch; a request still carrying
    // the retired one is stale and never receives a translation.
    guard bind(host, client) != nil,
      let replacementEpoch = host.memory.pointee.devicePageTableEpoch(
        device: 9, pasid: 4, process: map)
    else { return XCTFail("rebind") }
    XCTAssertNotEqual(replacementEpoch, retiredEpoch)
    let stale = serve(host, device: 9, pasid: 4, process: map,
      address: base, write: false, execute: false, epochOverride: retiredEpoch)
    XCTAssertEqual(stale?.permission, .exception)
    let current = serve(host, device: 9, pasid: 4, process: map,
      address: base, write: false, execute: false)
    XCTAssertEqual(current?.permission, .mapReadOnly)
  }

  func testBindingValidationAtTheKernelBoundary() {
    let host = Host()
    let client = mappedClient(host)
    guard let map = client.process.pointee.initialMap else { return XCTFail("no address space") }
    // Zero identities, a duplicate tuple and a second binding of the same
    // process on one device are refused; one process may bind two devices.
    XCTAssertNil(host.memory.pointee.bindDeviceMemory(device: 0, pasid: 4, ofAddressSpace: map))
    XCTAssertNil(host.memory.pointee.bindDeviceMemory(device: 9, pasid: 0, ofAddressSpace: map))
    XCTAssertNotNil(bind(host, client, device: 9, pasid: 4))
    XCTAssertNil(host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map))
    XCTAssertNil(host.memory.pointee.bindDeviceMemory(device: 9, pasid: 5, ofAddressSpace: map))
    XCTAssertNotNil(bind(host, client, device: 10, pasid: 4))
    // A name that is no live address space binds nothing.
    XCTAssertNil(host.memory.pointee.bindDeviceMemory(device: 12, pasid: 1, ofAddressSpace: 0))
    XCTAssertNil(
      host.memory.pointee.bindDeviceMemory(device: 12, pasid: 1, ofAddressSpace: map + (1 << 32)))
  }

  /// Run a device fault that needs a frame on another thread while this one
  /// is the pressure thread.
  private func serveWaiting(
    _ pressure: Pressure, device: UInt64, pasid: UInt32, process: UInt64,
    address: UInt64, write: Bool
  ) -> (resolution: ObjectFaultResolution?, finished: Bool, waits: Int) {
    let done = DispatchSemaphore(value: 0)
    let result = DeviceFaultResult()
    let host = pressure.host
    let initialWaits = host.sleepers.waits
    let epoch = host.memory.pointee.devicePageTableEpoch(device: device, pasid: pasid, process: process) ?? 0
    let request = DevicePageRequest(
      kind: .pageRequestInterface, device: device, pasid: pasid, process: process,
      address: address, write: write, execute: false, pageTableEpoch: epoch)
    Thread.detachNewThread {
      result.value = host.memory.pointee.serviceDeviceFaultWaitingForMemory(
        request, translations: host.translations,
        pressure: UnsafePointer(pressure.pointer), host: host.machine(cpu: 2)
      ) { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
      }
      done.signal()
    }
    for _ in 0..<2000 {
      if host.sleepers.waits > initialWaits { _ = pressure.step() }
      if done.wait(timeout: .now() + .milliseconds(2)) == .success {
        return (result.value, true, host.sleepers.waits - initialWaits)
      }
    }
    return (nil, false, host.sleepers.waits - initialWaits)
  }

  func testADevicePageRequestThatNeedsAFrameWaitsForReclamationAndRetries() {
    let host = Host(objects: 8, pages: 8, pagesPerObject: 8)
    let pressure = Pressure(host)
    var owner = Client(host)
    var client = Client(host, cpu: 1)

    // Every frame belongs to the owner's compressible pages.
    let full = owner.create(pages: 8).first
    for page in 0..<8 {
      XCTAssertEqual(owner.write(full, offset: UInt64(page) * Host.pageSize, [UInt64(page) + 1]), 0)
    }
    XCTAssertEqual(pressure.freePages, 0)

    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap else { return XCTFail("no address space") }
    guard bind(host, client) != nil else { return XCTFail("bind") }

    let outcome = serveWaiting(
      pressure, device: 9, pasid: 4, process: map, address: base, write: true)
    XCTAssertTrue(outcome.finished, "the device fault never stopped waiting")
    XCTAssertEqual(outcome.resolution?.permission, .mapWritable)
    XCTAssertGreaterThan(outcome.waits, 0)
    XCTAssertEqual(backing(host, client), .resident)

    // Reclamation compressed the owner's pages rather than destroying them.
    XCTAssertEqual(owner.read(full, offset: 0, count: 1), [1])
  }
}

extension SharedVirtualTests {
  func testARejectedDeviceWriteDoesNotRevokeACopyOnWriteTranslation() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, protection: Client.read, at: base).status, 0)
    let made = client.memory.call(TarwinCall.memorySlice, [object, 0, page, 1])
    XCTAssertEqual(made.status, 0)
    guard let map = client.process.pointee.initialMap else { return XCTFail("no address space") }
    guard bind(host, client) != nil else { return XCTFail("bind") }
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertEqual(backing(host, client), .copyOnWrite)
    XCTAssertNotNil(host.translation(client.process, base))
    let invalidationsBefore = host.deviceInvalidationCount()

    // The write is outside the read-only mapping's rights. It is rejected
    // before copy-on-write revocation, so the valid read translation stays.
    let write = serve(host, device: 9, pasid: 4, process: map, address: base, write: true)
    XCTAssertEqual(write?.permission, .exception)
    XCTAssertNotNil(host.translation(client.process, base))
    XCTAssertEqual(host.deviceInvalidationCount(), invalidationsBefore)
    client.close(made.first)
  }

  /// A device write fault on a copy-on-write page copies the frame exactly
  /// as a processor's write fault does, and the translations of the old
  /// frame — the processor's own in the same address space — go first.
  func testADeviceWriteOnACopyOnWritePageCopiesAndRevokes() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    let made = client.memory.call(TarwinCall.memorySlice, [object, 0, page, 1])
    XCTAssertEqual(made.status, 0)
    let snapshot = made.first
    guard let map = client.process.pointee.initialMap else { return XCTFail("no address space") }
    guard bind(host, client) != nil else { return XCTFail("bind") }
    XCTAssertEqual(host.fault(client.process, base), .resume)
    let invalidationsBefore = host.deviceInvalidationCount()
    // The device's write request resolves the private copy; the processor's
    // translation of the old frame is revoked and the device invalidation
    // for the range ran.
    let write = serve(host, device: 9, pasid: 4, process: map, address: base, write: true)
    XCTAssertEqual(write?.permission, .mapWritable)
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertGreaterThan(host.deviceInvalidationCount(), invalidationsBefore)
    // What the device wrote through its translation is the object's; the
    // snapshot keeps the old frame.
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the fault published nothing")
    }
    XCTAssertTrue(leaf.writable)
    host.frameBytes.storeBytes(
      of: 63, toByteOffset: Int(leaf.physical - Host.frameBase), as: UInt64.self)
    XCTAssertEqual(client.read(object, count: 1), [63])
    XCTAssertEqual(client.read(snapshot, count: 1), [5])
  }
}

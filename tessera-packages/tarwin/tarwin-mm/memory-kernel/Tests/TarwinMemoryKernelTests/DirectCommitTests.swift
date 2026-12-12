import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// `KernelMemorySpace.commitRange` and `decommitRange` are the
/// composition's own backing-commitment paths. These tests hold them to
/// the Memory calls' exact behavior because a composition that committed or
/// released object backing directly would bypass range validation, the
/// no-commit contract and the cross-object translation withdrawal.
final class DirectCommitTests: XCTestCase {
  private let base: UInt64 = 0x800_0040_0000
  private let secondBase: UInt64 = 0x800_0080_0000

  private func commit(
    _ host: Host, _ client: Client, _ base: UInt64, pages: UInt64,
    cpu: Int = 0
  ) -> Bool? {
    guard let map = client.process.pointee.initialMap else { return nil }
    return KernelMemorySpace<HostLock>.commitRange(
      UnsafePointer(host.memory), base: base, size: pages * Host.pageSize,
      in: map, machine: host.machine(cpu: cpu))
  }

  private func decommit(
    _ host: Host, _ client: Client, _ base: UInt64, pages: UInt64
  ) -> Bool? {
    guard let map = client.process.pointee.initialMap else { return nil }
    return KernelMemorySpace<HostLock>.decommitRange(
      UnsafePointer(host.memory), base: base, size: pages * Host.pageSize,
      in: map, machine: host.machine())
  }

  private func freePages(_ host: Host) -> Int {
    host.memory.pointee.serialized {
      host.memory.pointee.memory.objects.freeOrdinaryPages()
    } ?? -1
  }

  /// Create a composition-owned anonymous object, exactly as a kernel
  /// subsystem building process memory does.
  private func createObject(_ host: Host, pages: Int) -> MemoryObjectHandle? {
    let created: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.create(kind: .anonymous, pages: pages)
    }
    return created ?? nil
  }

  /// Populate a composition-owned object through the composition's own
  /// write path.
  private func writeObject(
    _ host: Host, _ object: MemoryObjectHandle, bytes: [UInt8]
  ) -> Bool? {
    bytes.withUnsafeBytes { input in
      KernelMemorySpace<HostLock>.writeObject(
        UnsafePointer(host.memory), object: object, offset: 0, from: input,
        machine: host.machine())
    }
  }

  /// Map a composition-owned object with an exact authority ceiling.
  private func mapOwned(
    _ host: Host, _ client: inout Client, _ object: MemoryObjectHandle,
    protection: UInt64, rights: UInt64, at address: UInt64
  ) -> UInt64? {
    guard let map = client.process.pointee.initialMap,
      host.memory.pointee.reserveRange(base: address, size: Host.pageSize, in: map) == true
    else { return nil }
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapObject(
      UnsafePointer(host.memory), object: object, offset: 0, size: Host.pageSize,
      protection: protection, rights: rights, at: address, in: map,
      machine: host.machine())
    return placed ?? nil
  }

  /// Explicit commitment is first touch by the thread that requested the
  /// backing. With firmware topology installed, the machine's current CPU
  /// chooses the node before the allocator falls back by distance.
  func testCommitAllocatesInTheCurrentProcessorsMemoryNode() {
    let host = Host(pages: 32, twoMemoryNodes: true)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    XCTAssertEqual(commit(host, client, base, pages: 1, cpu: 7), true)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)

    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the committed page did not publish")
    }
    let frame = Int((leaf.physical - Host.frameBase) / Host.pageSize)
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(frame), 1)
  }

  func testCommitMakesEveryPageOfTheRangeResident() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 2).first
    XCTAssertEqual(client.map(object, pages: 2, at: base).status, 0)
    let before = freePages(host)

    XCTAssertEqual(commit(host, client, base, pages: 2), true)

    // Both pages are resident before either faults. Committing the same
    // range again is success without a second allocation.
    XCTAssertEqual(freePages(host), before - 2)
    XCTAssertEqual(commit(host, client, base, pages: 2), true)
    XCTAssertEqual(freePages(host), before - 2)
    for page in 0..<UInt64(2) {
      XCTAssertEqual(host.fault(client.process, base + page * Host.pageSize), .resume)
      XCTAssertNotNil(host.translation(client.process, base + page * Host.pageSize))
    }
  }

  func testCommitValidatesTheWholeRangeBeforeAllocating() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 2).first
    // Only the first page is mapped; the second page of the range is a
    // hole, which Memory.commit refuses before touching backing.
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    let before = freePages(host)

    XCTAssertEqual(commit(host, client, base, pages: 2), false)

    XCTAssertEqual(freePages(host), before)
  }

  func testCommitRefusesNoCommitMemory() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1, options: MemoryCallConstants.optionNoCommit).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    let before = freePages(host)

    XCTAssertEqual(commit(host, client, base, pages: 1), false)

    XCTAssertEqual(freePages(host), before)
  }

  func testDecommitReleasesBackingAndALaterFaultReadsZero() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [0x5A5A_0101]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the write fault published nothing")
    }
    XCTAssertEqual(host.load(leaf), 0x5A5A_0101)
    let before = freePages(host)

    XCTAssertEqual(decommit(host, client, base, pages: 1), true)

    XCTAssertNil(host.translation(client.process, base))
    XCTAssertEqual(freePages(host), before + 1)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard let zero = host.translation(client.process, base) else {
      return XCTFail("the read fault after decommit published nothing")
    }
    XCTAssertEqual(host.load(zero), 0)
  }

  func testDecommitWithdrawsEveryAddressSpaceThatSharesTheFrame() {
    let host = Host()
    var first = Client(host)
    var second = Client(host)
    let object = first.create(pages: 1).first
    let shared = second.receive(object, from: &first)
    XCTAssertEqual(first.write(object, [5]), 0)
    XCTAssertEqual(first.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(second.map(shared, pages: 1, at: secondBase).status, 0)
    XCTAssertEqual(host.fault(first.process, base), .resume)
    XCTAssertEqual(host.fault(second.process, secondBase), .resume)
    XCTAssertNotNil(host.translation(first.process, base))
    XCTAssertNotNil(host.translation(second.process, secondBase))

    XCTAssertEqual(decommit(host, first, base, pages: 1), true)

    // The caller-range withdrawal alone would have removed only the first
    // process's table entry. The object-scoped decommit edge removes the
    // second process's consumer of the same frame before the backing goes.
    XCTAssertNil(host.translation(first.process, base))
    XCTAssertNil(host.translation(second.process, secondBase))
    XCTAssertEqual(host.fault(second.process, secondBase), .resume)
    XCTAssertEqual(host.translation(second.process, secondBase).map(host.load), 0)
  }

  func testDecommitInvalidatesBoundDeviceTranslations() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertNotNil(host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map))
    let before = host.deviceInvalidationCount()

    XCTAssertEqual(decommit(host, client, base, pages: 1), true)

    XCTAssertGreaterThan(host.deviceInvalidationCount(), before)
  }

  func testARefusedDeviceInvalidationReleasesNoBacking() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertNotNil(host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map))
    host.deviceInvalidationFails = true

    XCTAssertEqual(decommit(host, client, base, pages: 1), false)

    host.deviceInvalidationFails = false
    // Already withdrawn translations may cost a fault, but the backing was
    // not released: republication observes the original byte pattern.
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertEqual(host.translation(client.process, base).map(host.load), 5)
    XCTAssertEqual(client.read(object, count: 1), [5])
  }

  func testDecommitRefusesAMappingWithoutWriteAuthorityBeforeAnyWithdrawal() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(writeObject(host, object, bytes: [0xAA]), true)
    XCTAssertEqual(
      mapOwned(
        host, &client, object, protection: Client.read, rights: TarwinRights.read,
        at: base),
      base)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the read fault published nothing")
    }
    XCTAssertEqual(host.load(leaf), 0xAA)
    let invalidations = host.tableFrames.invalidations.count
    let free = freePages(host)

    XCTAssertEqual(decommit(host, client, base, pages: 1), false)

    // The authority failure is found in the validation pre-pass: neither
    // the caller translation nor the backing has been touched.
    XCTAssertEqual(host.tableFrames.invalidations.count, invalidations)
    XCTAssertNotNil(host.translation(client.process, base))
    XCTAssertEqual(host.load(leaf), 0xAA)
    XCTAssertEqual(freePages(host), free)
  }

  func testHolesAndInvalidRangesRefuseCommitAndDecommit() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    // A hole immediately after the valid page is not skipped.
    XCTAssertEqual(commit(host, client, base, pages: 2), false)
    XCTAssertEqual(decommit(host, client, base, pages: 2), false)
    // Empty, misaligned and overflowing ranges are refused, as is a dead
    // address-space name.
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.commitRange(
        UnsafePointer(host.memory), base: base, size: 0, in: map, machine: host.machine()),
      false)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.decommitRange(
        UnsafePointer(host.memory), base: base + 1, size: Host.pageSize,
        in: map, machine: host.machine()),
      false)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.commitRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize + 1,
        in: map, machine: host.machine()),
      false)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.decommitRange(
        UnsafePointer(host.memory), base: UInt64.max - 4095, size: 8192,
        in: map, machine: host.machine()),
      false)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.commitRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize, in: 0,
        machine: host.machine()),
      false)
    // Every refusal left the valid mapping resolvable.
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
  }

  func testCommitAndDecommitOfAnEndedProcessAreRefused() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    client.exit()
    host.tick()

    XCTAssertEqual(
      KernelMemorySpace<HostLock>.commitRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize,
        in: map, machine: host.machine()),
      false)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.decommitRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize,
        in: map, machine: host.machine()),
      false)
  }
}

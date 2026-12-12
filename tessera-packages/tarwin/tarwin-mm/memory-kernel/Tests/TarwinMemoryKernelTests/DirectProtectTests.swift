import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// `KernelMemorySpace.protectRange` is the composition's own reprotection
/// path: the loader applying an image's segment protections and process
/// operations that narrow part of an address space outside the Memory
/// calls. These tests hold it to `Memory.protect`'s exact contract —
/// authority validation before any change, scoped revocation of only what
/// the new protection withdraws, metadata changed after — because a
/// composition that edited the mapping index directly would leave a
/// processor or device caching authority the metadata no longer grants.
final class DirectProtectTests: XCTestCase {
  private let base: UInt64 = 0x800_0050_0000

  private func protect(
    _ host: Host, _ client: Client, _ base: UInt64, pages: UInt64, protection: UInt64
  ) -> Bool? {
    guard let map = client.process.pointee.initialMap else { return nil }
    return KernelMemorySpace<HostLock>.protectRange(
      UnsafePointer(host.memory),
      base: base, size: pages * Host.pageSize, protection: protection, in: map,
      machine: host.machine())
  }

  func testDowngradeWithdrawsWriteAndKeepsRead() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertNotNil(host.translation(client.process, base))

    XCTAssertEqual(
      protect(host, client, base, pages: 1, protection: Client.read), true)

    // The write authority is gone from the metadata and from the tables: a
    // write faults as a permission failure rather than resolving, while the
    // read authority the protection kept still resolves.
    switch host.fault(client.process, base, .write) {
    case .exception(let failure):
      XCTAssertEqual(failure.kind, .permission)
    default:
      XCTFail("a downgraded page accepted a write")
    }
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
  }

  func testUpgradeAndDowngradeRoundTrip() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(
      protect(host, client, base, pages: 1, protection: Client.read), true)
    switch host.fault(client.process, base, .write) {
    case .exception(let failure):
      XCTAssertEqual(failure.kind, .permission)
    default:
      XCTFail("a read-only page accepted a write")
    }

    XCTAssertEqual(
      protect(host, client, base, pages: 1, protection: Client.readWrite), true)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
  }

  func testProtectionNoneIsAFullWithdrawal() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)

    XCTAssertEqual(protect(host, client, base, pages: 1, protection: 0), true)

    // No authority remains: even a read faults as a permission failure, but
    // the mapping itself still exists — this is not an unmap.
    switch host.fault(client.process, base, .read) {
    case .exception(let failure):
      XCTAssertEqual(failure.kind, .permission)
    default:
      XCTFail("a none-protected page accepted a read")
    }
    XCTAssertEqual(
      protect(host, client, base, pages: 1, protection: Client.readWrite), true)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
  }

  func testWriteExecuteIsRefusedAndNothingChanges() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)

    let writeExecute = MemoryCallConstants.protectionWrite | MemoryCallConstants.protectionExecute
    XCTAssertEqual(protect(host, client, base, pages: 1, protection: writeExecute), false)

    // The refusal preceded every edit: the write translation still resolves.
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
  }

  func testAHoleInTheRangeIsRefused() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    // Page two of the range is a hole: `Memory.protect` refuses rather than
    // protecting part of the range, and nothing changes.
    XCTAssertEqual(
      protect(host, client, base, pages: 2, protection: Client.read), false)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
  }

  func testValidationRefusals() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    // Empty and misaligned ranges change nothing, and neither does a name
    // no live address space carries.
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.protectRange(
        UnsafePointer(host.memory),
        base: base, size: 0, protection: Client.read, in: map, machine: host.machine()),
      false)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.protectRange(
        UnsafePointer(host.memory),
        base: base + 1, size: 4096, protection: Client.read, in: map, machine: host.machine()),
      false)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.protectRange(
        UnsafePointer(host.memory),
        base: base, size: 4096, protection: Client.read, in: 0, machine: host.machine()),
      false)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
  }

  func testDowngradeInvalidatesBoundDeviceTranslations() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertNotNil(
      host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map))
    let before = host.deviceInvalidationCount()

    XCTAssertEqual(
      protect(host, client, base, pages: 1, protection: Client.read), true)

    // Device caches are not trusted to enumerate which authority they
    // retained: the invalidation names the whole range even though only the
    // write authority left the processor tables.
    XCTAssertEqual(host.deviceInvalidationCount(), before + 1)
  }

  func testAProtectionThatLosesNothingPublishesNoRevocation() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertNotNil(
      host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map))
    let before = host.deviceInvalidationCount()

    // Reprotecting to the protection the mapping already carries withdraws
    // no authority, so no translation leaves any processor or device.
    XCTAssertEqual(
      protect(host, client, base, pages: 1, protection: Client.readWrite), true)
    XCTAssertEqual(host.deviceInvalidationCount(), before)
  }

  func testProtectOfAnEndedProcessIsRefused() {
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
      KernelMemorySpace<HostLock>.protectRange(
        UnsafePointer(host.memory),
        base: base, size: 4096, protection: Client.read, in: map, machine: host.machine()),
      false)
  }
}

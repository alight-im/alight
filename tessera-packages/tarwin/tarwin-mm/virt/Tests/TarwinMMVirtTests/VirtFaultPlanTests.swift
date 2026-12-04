import TarwinMM
import TarwinMMVirt
import XCTest

final class VirtFaultPlanTests: XCTestCase {
  private let backingID = VirtBackingIdentity(object: 71, page: 2, backing: 71002)
  private let consumer = VirtConsumer.cpu(addressSpace: 9)

  private func request(
    access: VirtFaultAccess, origin: VirtFaultOrigin = .user,
    cause: VirtFaultCause = .translation, address: UInt64 = 0x1000
  ) -> VirtFaultRequest {
    VirtFaultRequest(
      consumer: consumer, address: address, access: access, origin: origin,
      cause: cause, userBits: 47, pageSize: 4096, architecture: .x64)
  }

  private func mapping(
    kind: VirtBackingKind, exclusive: Bool = false, write: Bool = true,
    execute: Bool = false, lease: VirtPagerLease? = nil
  ) -> VirtMappingLookup {
    .mapping(
      VirtMappingSnapshot(
        base: 0x1000, size: 4096, readable: true, writable: write, executable: execute,
        backing: VirtBackingSnapshot(
          identity: backingID, kind: kind, exclusive: exclusive, lease: lease), mappingEpoch: 1))
  }

  func testCopyOnWriteWriteCopiesOnlyAfterEveryConsumerIsRevoked() {
    let plan = planVirtFault(
      request(access: .write), lookup: mapping(kind: .copyOnWrite))
    guard case .resolve(let resolution) = plan else { return XCTFail("expected resolution") }
    XCTAssertEqual(resolution.revocation, .allConsumers)
    XCTAssertEqual(resolution.operation, .copyOnWrite)
    XCTAssertEqual(resolution.publication.permission, .writable)
  }

  func testCopyOnWriteReadPublishesSharedFrameReadOnlyWithoutCopying() {
    let plan = planVirtFault(
      request(access: .read), lookup: mapping(kind: .copyOnWrite))
    guard case .resolve(let resolution) = plan else { return XCTFail("expected resolution") }
    XCTAssertEqual(resolution.revocation, .none)
    XCTAssertEqual(resolution.operation, .none)
    XCTAssertEqual(resolution.publication.permission, .readOnly)
  }

  func testExclusiveCopyOnWriteWriteUsesTheFrameWithoutCopying() {
    let plan = planVirtFault(
      request(access: .write), lookup: mapping(kind: .copyOnWrite, exclusive: true))
    guard case .resolve(let resolution) = plan else { return XCTFail("expected resolution") }
    XCTAssertEqual(resolution.revocation, .none)
    XCTAssertEqual(resolution.operation, .none)
    XCTAssertEqual(resolution.publication.permission, .writable)
  }

  func testDeviceAndContiguousMemoryWriteThroughRatherThanCopyOnWrite() {
    for kind in [VirtBackingKind.physical, .contiguous] {
      let plan = planVirtFault(
        request(access: .write), lookup: mapping(kind: kind, exclusive: false))
      guard case .resolve(let resolution) = plan else { return XCTFail("expected resolution") }
      XCTAssertEqual(resolution.operation, .none)
      XCTAssertEqual(resolution.revocation, .none)
      XCTAssertEqual(resolution.publication.permission, .writable)
    }
  }

  func testCodeBackingNeverPublishesWritable() {
    let plan = planVirtFault(
      request(access: .write), lookup: mapping(kind: .code, exclusive: true, write: true))
    guard case .terminal(.exception(let exception)) = plan else {
      return XCTFail("expected permission exception")
    }
    XCTAssertEqual(exception.kind, .permission)
  }

  func testPrivateFileWriteCopiesAfterEveryConsumerIsRevoked() {
    let lease = VirtPagerLease(token: 4, physical: 0x8000)
    let plan = planVirtFault(
      request(access: .write), lookup: mapping(kind: .filePrivate, lease: lease))
    guard case .resolve(let resolution) = plan else { return XCTFail("expected resolution") }
    XCTAssertEqual(resolution.revocation, .allConsumers)
    XCTAssertEqual(resolution.operation, .copyPrivateFile)
  }

  func testSharedFileWriteRevokesOnlyWritableConsumersBeforeLeaseUpgrade() {
    let lease = VirtPagerLease(token: 4, physical: 0x8000)
    let plan = planVirtFault(
      request(access: .write), lookup: mapping(kind: .fileShared, lease: lease))
    guard case .resolve(let resolution) = plan else { return XCTFail("expected resolution") }
    XCTAssertEqual(resolution.revocation, .writableConsumers)
    XCTAssertEqual(resolution.operation, .pagerWriteUpgrade)
    XCTAssertEqual(resolution.publication.permission, .writable)
  }

  func testSharedFileWriteWithWritableLeasePublishesWithoutUpgradeOrRevocation() {
    let lease = VirtPagerLease(token: 4, physical: 0x8000, write: true)
    let plan = planVirtFault(
      request(access: .write), lookup: mapping(kind: .fileShared, lease: lease))
    guard case .resolve(let resolution) = plan else { return XCTFail("expected resolution") }
    XCTAssertEqual(resolution.revocation, .none)
    XCTAssertEqual(resolution.operation, .none)
    XCTAssertEqual(resolution.publication.permission, .writable)
  }

  func testCompressedAndSwappedPagesRestoreRatherThanFabricateMemory() {
    for (kind, operation) in [
      (VirtBackingKind.compressed, VirtBackingOperation.decompress),
      (.swapped, .swapIn),
    ] {
      let plan = planVirtFault(request(access: .read), lookup: mapping(kind: kind))
      guard case .resolve(let resolution) = plan else { return XCTFail("expected resolution") }
      XCTAssertEqual(resolution.operation, operation)
      XCTAssertEqual(resolution.publication.permission, .readOnly)
    }
  }

  func testMalformedBackingEvidenceFailsBeforePublication() {
    let invalidLease = VirtPagerLease(token: 0, physical: 0x8000)
    let leasePlan = planVirtFault(
      request(access: .read), lookup: mapping(kind: .fileShared, lease: invalidLease))
    guard case .terminal(.exception(let leaseException)) = leasePlan else {
      return XCTFail("invalid pager lease must not resolve")
    }
    XCTAssertEqual(leaseException.kind, .backingFailure)

    for kind in [VirtBackingKind.fileShared, .filePrivate, .physical, .contiguous, .code] {
      let taggedLookup = VirtMappingLookup.mapping(
        VirtMappingSnapshot(
          base: 0x1000, size: 4096, readable: true, writable: true, executable: false,
          backing: VirtBackingSnapshot(
            identity: backingID, kind: kind, exclusive: false, tagged: true), mappingEpoch: 1))
      let plan = planVirtFault(request(access: .read), lookup: taggedLookup)
      guard case .terminal(.exception(let exception)) = plan else {
        return XCTFail("non-heap backing must not carry memory tags")
      }
      XCTAssertEqual(exception.kind, .backingFailure)
    }
  }

  func testLargePageEvidenceProducesOnlyAMergeHintForEligibleBacking() {
    func largeLookup(
      kind: VirtBackingKind, aligned: Bool = true, populated: Bool = true
    ) -> VirtMappingLookup {
      .mapping(
        VirtMappingSnapshot(
          base: 0x20_0000, size: 0x20_0000, readable: true, writable: true,
          executable: false,
          backing: VirtBackingSnapshot(identity: backingID, kind: kind, exclusive: true),
          largePage: VirtLargePageEvidence(
            size: 0x20_0000, aligned: aligned, fullyPopulated: populated), mappingEpoch: 1))
    }

    let eligible = planVirtFault(
      request(access: .read, address: 0x20_1000), lookup: largeLookup(kind: .resident))
    guard case .resolve(let resolution) = eligible else { return XCTFail("expected resolution") }
    XCTAssertEqual(resolution.publication.largePageSize, 0x20_0000)
    XCTAssertEqual(resolution.publication.permission, .readOnly)

    for lookup in [
      largeLookup(kind: .resident, aligned: false),
      largeLookup(kind: .resident, populated: false),
      largeLookup(kind: .physical),
      largeLookup(kind: .code),
    ] {
      let plan = planVirtFault(request(access: .read, address: 0x20_1000), lookup: lookup)
      if case .resolve(let resolution) = plan {
        XCTAssertNil(resolution.publication.largePageSize)
      }
    }
  }

  func testTagCheckOfUserCopyIsCopyFaultNotMappingResolution() {
    let plan = planVirtFault(
      request(access: .read, origin: .kernelUserCopy, cause: .tagCheck),
      lookup: mapping(kind: .resident, exclusive: true))
    guard case .terminal(.copyFault(let exception)) = plan else {
      return XCTFail("expected copy fault")
    }
    XCTAssertEqual(exception.kind, .tagCheck)
  }

  func testKernelAccessOutsideCopyPanicsBeforeLookup() {
    let plan = planVirtFault(
      request(access: .read, origin: .kernel), lookup: .unmapped)
    XCTAssertEqual(plan, .terminal(.kernelPanic(.userAddressOutsideCopy)))
  }

  func testGuardHitNamesTheGuardingMapping() {
    let plan = planVirtFault(
      request(access: .read, address: 0xfff), lookup: .guardBelow(mappingBase: 0x1000))
    guard case .terminal(.exception(let exception)) = plan else {
      return XCTFail("expected exception")
    }
    XCTAssertEqual(exception.kind, .guardBelow)
    XCTAssertEqual(exception.guardedMappingBase, 0x1000)
  }

  func testExecuteOfDataIsPermissionFailureEvenWhenMappingIsWritable() {
    let plan = planVirtFault(
      request(access: .execute), lookup: mapping(kind: .resident, exclusive: true, execute: true))
    guard case .terminal(.exception(let exception)) = plan else {
      return XCTFail("expected exception")
    }
    XCTAssertEqual(exception.kind, .permission)
  }

  func testLargePageEvidenceMustBeAnArchitectureSize() {
    func lookup(size: UInt64) -> VirtMappingLookup {
      .mapping(
        VirtMappingSnapshot(
          base: 0x20_0000, size: 0x20_0000, readable: true, writable: true,
          executable: false,
          backing: VirtBackingSnapshot(identity: backingID, kind: .resident, exclusive: true),
          largePage: VirtLargePageEvidence(size: size, aligned: true, fullyPopulated: true), mappingEpoch: 1))
    }
    func plan(
      architecture: MemoryArchitecture, userBits: UInt8, pageSize: UInt64, size: UInt64
    ) -> VirtFaultPlan {
      planVirtFault(
        VirtFaultRequest(
          consumer: consumer, address: 0x20_1000, access: .read, origin: .user,
          cause: .translation, userBits: userBits, pageSize: pageSize,
          architecture: architecture),
        lookup: lookup(size: size))
    }
    guard case .resolve(let rv64) = plan(
      architecture: .rv64, userBits: 47, pageSize: 4096, size: 64 * 1024)
    else { return XCTFail("rv64 Svnapot span expected") }
    XCTAssertEqual(rv64.publication.largePageSize, 64 * 1024)
    guard case .resolve(let aarch64) = plan(
      architecture: .aarch64, userBits: 47, pageSize: 16384, size: 64 * 1024)
    else { return XCTFail("aarch64 resolution expected") }
    XCTAssertNil(aarch64.publication.largePageSize)
  }

  func testDeviceRequestMustNameItsExactPageTableBinding() {
    let device = VirtConsumer.devicePageRequest(device: 4, pasid: 8, addressSpace: 9)
    func deviceRequest(binding: VirtDeviceBindingSnapshot?) -> VirtFaultRequest {
      VirtFaultRequest(
        consumer: device, address: 0x1000, access: .read, origin: .device,
        cause: .translation, userBits: 47, pageSize: 4096, architecture: .x64, deviceBinding: binding)
    }
    XCTAssertFalse(deviceRequest(binding: nil).valid)
    XCTAssertFalse(
      deviceRequest(binding: VirtDeviceBindingSnapshot(consumer: device, pageTableEpoch: 0)).valid)
    let other = VirtConsumer.devicePageRequest(device: 5, pasid: 8, addressSpace: 9)
    XCTAssertFalse(
      deviceRequest(binding: VirtDeviceBindingSnapshot(consumer: other, pageTableEpoch: 3)).valid)
    XCTAssertTrue(
      deviceRequest(binding: VirtDeviceBindingSnapshot(consumer: device, pageTableEpoch: 3)).valid)
  }

  func testDeviceRequestUsesTheSameBackingPlanAsCpu() {
    let device = VirtConsumer.devicePageRequest(device: 4, pasid: 8, addressSpace: 9)
    let deviceRequest = VirtFaultRequest(
      consumer: device, address: 0x1000, access: .read, origin: .device,
      cause: .translation, userBits: 47, pageSize: 4096, architecture: .x64,
      deviceBinding: VirtDeviceBindingSnapshot(consumer: device, pageTableEpoch: 3))
    let cpuPlan = planVirtFault(request(access: .read), lookup: mapping(kind: .compressed))
    let devicePlan = planVirtFault(deviceRequest, lookup: mapping(kind: .compressed))
    XCTAssertEqual(devicePlan, cpuPlan)
  }
}

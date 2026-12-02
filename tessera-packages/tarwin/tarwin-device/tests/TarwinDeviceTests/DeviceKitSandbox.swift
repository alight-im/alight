import TarwinDeviceKit
import XCTest

final class DriverSandboxTests: XCTestCase {
  private func sandbox(
    slots: [DriverSlotGrant] = [DriverSlotGrant(node: 7, group: 3, epoch: 11)],
    endpoints: [DriverFamilyEndpointGrant] = [DriverFamilyEndpointGrant(node: 2, family: "I2C")],
    restartStateCount: Int = 1,
    restartStateBytes: UInt64 = 1024 * 1024,
    resources: [String] = ["firmware/device.bin", "tables/energy.bin"],
    memory: UInt64 = 64 * 1024 * 1024,
    threads: UInt32 = 32,
    cpuHasMTE: Bool = false,
    mteEnabled: Bool = false
  ) -> DriverSandbox? {
    DriverSandbox(
      process: 99, slots: slots, familyEndpoints: endpoints,
      restartStateCount: restartStateCount, restartStateBytes: restartStateBytes,
      packageResources: resources, memoryLimitBytes: memory, threadLimit: threads,
      cpuHasMTE: cpuHasMTE, synchronousMTEEnabled: mteEnabled)
  }

  func testExactLaunchInventoryIsAllTheDriverCanReach() {
    let sandbox = sandbox()
    XCTAssertNotNil(sandbox)
    guard let sandbox else { return }
    let slot = DriverSlotGrant(node: 7, group: 3, epoch: 11)
    let endpoint = DriverFamilyEndpointGrant(node: 2, family: "I2C")
    XCTAssertEqual(sandbox.evaluate(.slot(slot)), .permit)
    XCTAssertEqual(sandbox.evaluate(.familyEndpoint(endpoint)), .permit)
    XCTAssertEqual(sandbox.evaluate(.restartState), .permit)
    XCTAssertEqual(sandbox.evaluate(.packageResource("firmware/device.bin")), .permit)
    XCTAssertEqual(sandbox.evaluate(.process(99)), .permit)
  }

  func testUngrantedStaleAndAmbientAuthorityAreDenied() {
    guard let sandbox = sandbox() else { return XCTFail("sandbox") }
    XCTAssertEqual(
      sandbox.evaluate(.slot(DriverSlotGrant(node: 7, group: 3, epoch: 12))),
      .deny(.slotNotGranted))
    XCTAssertEqual(
      sandbox.evaluate(.familyEndpoint(DriverFamilyEndpointGrant(node: 2, family: "SPI"))),
      .deny(.familyEndpointNotGranted))
    XCTAssertEqual(
      sandbox.evaluate(.packageResource("firmware/other.bin")),
      .deny(.packageResourceNotGranted))
    XCTAssertEqual(
      sandbox.evaluate(.fileSystem("firmware/device.bin")),
      .deny(.fileSystemOutsidePackage))
    XCTAssertEqual(sandbox.evaluate(.networkEndpoint), .deny(.networkEndpoint))
    XCTAssertEqual(sandbox.evaluate(.presence), .deny(.presence))
    XCTAssertEqual(sandbox.evaluate(.process(100)), .deny(.otherProcess))
  }

  func testValidationRequiresRestartStateLimitsAndSynchronousMTE() {
    XCTAssertNil(sandbox(restartStateCount: 0))
    XCTAssertNil(sandbox(restartStateCount: -1))
    XCTAssertNil(sandbox(restartStateCount: 2))
    XCTAssertNil(sandbox(restartStateBytes: 1024 * 1024 + 1))
    XCTAssertNotNil(sandbox(restartStateBytes: 1024 * 1024))
    XCTAssertNil(sandbox(memory: 0))
    XCTAssertNil(sandbox(threads: 0))
    XCTAssertNil(sandbox(cpuHasMTE: true, mteEnabled: false))
    XCTAssertNotNil(sandbox(cpuHasMTE: true, mteEnabled: true))

    let rejections = DriverSandbox.validate(
      process: 0,
      slots: [DriverSlotGrant(node: 0, group: 1, epoch: 1)],
      familyEndpoints: [DriverFamilyEndpointGrant(node: 0, family: "")],
      restartStateCount: 0,
      restartStateBytes: 1024 * 1024,
      packageResources: ["", String(repeating: "x", count: 1025)],
      memoryLimitBytes: 0,
      threadLimit: 0,
      cpuHasMTE: true,
      synchronousMTEEnabled: false)
    XCTAssertTrue(rejections.contains(.zeroProcessIdentity))
    XCTAssertTrue(rejections.contains(.missingRestartState))
    XCTAssertTrue(rejections.contains(.zeroMemoryLimit))
    XCTAssertTrue(rejections.contains(.zeroThreadLimit))
    XCTAssertTrue(rejections.contains(.synchronousMemoryTaggingRequired))
    XCTAssertTrue(rejections.contains(.invalidSlotGrant))
    XCTAssertTrue(rejections.contains(.invalidFamilyEndpointGrant))
    XCTAssertTrue(rejections.contains(.emptyPackageResourcePath))
    XCTAssertTrue(rejections.contains(.packageResourcePathTooLong))

    let oversized = DriverSandbox.validate(
      process: 99, slots: [], familyEndpoints: [], restartStateCount: 1,
      restartStateBytes: DriverSandbox.restartStateMaximumBytes + 1,
      packageResources: [], memoryLimitBytes: 1, threadLimit: 1,
      cpuHasMTE: false, synchronousMTEEnabled: false)
    XCTAssertEqual(oversized, [.restartStateTooLarge])
  }

  func testValidationRejectsDuplicateGrantsAndResources() {
    let slot = DriverSlotGrant(node: 7, group: 3, epoch: 11)
    let endpoint = DriverFamilyEndpointGrant(node: 2, family: "I2C")
    let rejections = DriverSandbox.validate(
      process: 99,
      slots: [slot, slot],
      familyEndpoints: [endpoint, endpoint],
      restartStateCount: 1,
      restartStateBytes: 1024 * 1024,
      packageResources: ["firmware/a.bin", "firmware/a.bin"],
      memoryLimitBytes: 1,
      threadLimit: 1,
      cpuHasMTE: false,
      synchronousMTEEnabled: false)
    XCTAssertEqual(
      rejections,
      [.duplicateSlotGrant, .duplicateFamilyEndpointGrant, .duplicatePackageResourcePath])
  }

  func testSharedModelGrantAndRevokeAreExactPerNodeAndEpoch() {
    guard var sandbox = sandbox() else { return XCTFail("sandbox") }
    let addedSlot = DriverSlotGrant(node: 8, group: 4, epoch: 20)
    let addedEndpoint = DriverFamilyEndpointGrant(node: 8, family: "UsbDevice")
    guard let granted = sandbox.granting(slot: addedSlot, familyEndpoints: [addedEndpoint])
    else { return XCTFail("grant") }
    sandbox = granted
    XCTAssertEqual(sandbox.evaluate(.slot(addedSlot)), .permit)
    XCTAssertEqual(sandbox.evaluate(.familyEndpoint(addedEndpoint)), .permit)

    XCTAssertNil(sandbox.granting(slot: addedSlot, familyEndpoints: []))
    XCTAssertNil(
      sandbox.granting(
        slot: DriverSlotGrant(node: 8, group: 4, epoch: 21), familyEndpoints: []))
    XCTAssertNil(sandbox.granting(slot: nil, familyEndpoints: [addedEndpoint]))

    XCTAssertNil(sandbox.revokingNode(8, epoch: 21))
    guard let revoked = sandbox.revokingNode(8, epoch: 20) else { return XCTFail("revoke") }
    XCTAssertEqual(revoked.evaluate(.slot(addedSlot)), .deny(.slotNotGranted))
    XCTAssertEqual(
      revoked.evaluate(.familyEndpoint(addedEndpoint)), .deny(.familyEndpointNotGranted))
    XCTAssertEqual(
      revoked.evaluate(.slot(DriverSlotGrant(node: 7, group: 3, epoch: 11))), .permit)
  }

  func testJobLimitEqualityIsAllowedAndExceedingRestarts() {
    XCTAssertEqual(
      evaluateDriverJobLimits(memoryBytes: 10, memoryLimitBytes: 10, threads: 4, threadLimit: 4),
      .withinLimits)
    XCTAssertEqual(
      evaluateDriverJobLimits(memoryBytes: 11, memoryLimitBytes: 10, threads: 4, threadLimit: 4),
      .restartMemory)
    XCTAssertEqual(
      evaluateDriverJobLimits(memoryBytes: 10, memoryLimitBytes: 10, threads: 5, threadLimit: 4),
      .restartThreads)
    XCTAssertEqual(
      evaluateDriverJobLimits(memoryBytes: 11, memoryLimitBytes: 10, threads: 5, threadLimit: 4),
      .restartMemoryAndThreads)
    XCTAssertEqual(
      evaluateDriverJobLimits(memoryBytes: 0, memoryLimitBytes: 0, threads: 0, threadLimit: 0),
      .restartMemoryAndThreads)
  }
}

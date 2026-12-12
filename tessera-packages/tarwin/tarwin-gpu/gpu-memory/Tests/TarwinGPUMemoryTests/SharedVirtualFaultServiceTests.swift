import TarwinDevice
import TarwinMM
import XCTest

@testable import TarwinGPUMemory

/// Behavior of the gpu-memory composition around a directed memory-owner
/// implementation: namespace translation, epoch copying, exact resolution
/// acceptance and fail-closed pressure/error results.
final class SharedVirtualFaultServiceTests: XCTestCase {
  private final class Recorder {
    var requests: [DevicePageRequest] = []
    var waitingRequests: [DevicePageRequest] = []
    var invalidations = 0
    var readAhead: [FileReadAheadContext?] = []
    var resolution: ObjectFaultResolution = .mapWritable
    var waitForMemory = false
    var refuse = false
  }

  private struct Machine: GpuSharedVirtualFaultServiceMachine {
    let gpuSharedVirtualInvalidation: GpuSharedVirtualInvalidation
    let recorder: Recorder
    let objectProcess: UInt64
    let memorySpace: UInt64
    let epoch: UInt64

    func gpuSharedMemorySpace(ofObjectProcess process: UInt64) -> UInt64? {
      process == objectProcess ? memorySpace : nil
    }

    func gpuSharedVirtualDeviceEpoch(device: UInt64, pasid: UInt32, process: UInt64) -> UInt64? {
      process == memorySpace ? epoch : nil
    }

    func serviceSharedVirtualDeviceFault(
      _ request: DevicePageRequest,
      publishDevice: @escaping GpuSharedVirtualDevicePublish,
      fileReadAhead: FileReadAheadContext?,
      invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
    ) -> GpuSharedVirtualFaultAttempt? {
      recorder.requests.append(request)
      recorder.readAhead.append(fileReadAhead)
      _ = invalidateDevice(request.device, request.pasid, request.address, 4096)
      recorder.invalidations += 1
      guard !recorder.refuse else { return nil }
      return GpuSharedVirtualFaultAttempt(
        resolution: recorder.resolution, waitForMemory: recorder.waitForMemory)
    }

    func serviceSharedVirtualDeviceFaultWaitingForMemory(
      _ request: DevicePageRequest,
      publishDevice: @escaping GpuSharedVirtualDevicePublish,
      fileReadAhead: FileReadAheadContext?,
      invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
    ) -> ObjectFaultResolution? {
      recorder.waitingRequests.append(request)
      recorder.readAhead.append(fileReadAhead)
      _ = invalidateDevice(request.device, request.pasid, request.address, 4096)
      recorder.invalidations += 1
      return recorder.refuse ? nil : recorder.resolution
    }
  }

  private func machine(_ recorder: Recorder, process: UInt64, memorySpace: UInt64) -> Machine {
    let entries = UnsafeMutableBufferPointer<GpuSharedVirtualInvalidationEntry>.allocate(
      capacity: 0)
    return Machine(
      gpuSharedVirtualInvalidation: GpuSharedVirtualInvalidation(entries: entries),
      recorder: recorder, objectProcess: process, memorySpace: memorySpace, epoch: 77)
  }

  private func publish(
    _ publication: GpuSharedVirtualDevicePublication, _ shared: () -> Bool
  ) -> GpuSharedVirtualDevicePublicationProof? {
    guard shared() else { return nil }
    return GpuSharedVirtualDevicePublicationProof(
      consumer: publication.consumer, pageBase: publication.pageBase,
      permission: publication.permission)
  }

  func testNonwaitingServiceBuildsTheExactDirectedRequestAndAcceptsWriteEvidence() {
    let host = SharedHost(bindings: 4)
    let process: UInt64 = 9
    XCTAssertTrue(host.occupyDomain(process: process))
    guard let binding = host.domain.pointee.binding(forProcess: process) else {
      XCTFail("the test binding did not publish")
      return
    }
    let recorder = Recorder()
    let memorySpace = host.memorySpace(forObjectProcess: process)
    let machine = machine(recorder, process: process, memorySpace: memorySpace)

    XCTAssertTrue(
      machine.serviceSharedVirtualDevicePage(
        domain: host.domain.pointee, objectProcess: process,
        address: sharedBase + 8192, access: [.read, .write],
        kind: .pageRequestInterface, publishDevice: publish,
        fileReadAhead: FileReadAheadContext(qos: .userInitiated, reservePages: 2)))
    XCTAssertEqual(recorder.requests.count, 1)
    XCTAssertEqual(recorder.requests[0].device, sharedGroup)
    XCTAssertEqual(recorder.requests[0].pasid, binding.pasid)
    XCTAssertEqual(recorder.requests[0].process, memorySpace)
    XCTAssertEqual(recorder.requests[0].pageTableEpoch, 77)
    XCTAssertEqual(recorder.requests[0].address, sharedBase + 8192)
    XCTAssertTrue(recorder.requests[0].write)
    XCTAssertFalse(recorder.requests[0].execute)
    XCTAssertEqual(recorder.invalidations, 1)
    XCTAssertEqual(recorder.readAhead, [FileReadAheadContext(qos: .userInitiated, reservePages: 2)])
  }

  func testWaitingServiceRequiresExactPermissionAndRejectsIncompleteEvidence() {
    let host = SharedHost(bindings: 4)
    let process: UInt64 = 10
    XCTAssertTrue(host.occupyDomain(process: process))
    let recorder = Recorder()
    recorder.resolution = .mapExecutable
    let memorySpace = host.memorySpace(forObjectProcess: process)
    let machine = machine(recorder, process: process, memorySpace: memorySpace)

    XCTAssertTrue(
      machine.serviceSharedVirtualDevicePageWaitingForMemory(
        domain: host.domain.pointee, objectProcess: process,
        address: sharedBase, access: [.read, .execute],
        kind: .addressTranslationServices, publishDevice: publish))
    XCTAssertEqual(recorder.waitingRequests.count, 1)
    XCTAssertEqual(recorder.waitingRequests[0].kind, .addressTranslationServices)

    recorder.resolution = .mapReadOnly
    XCTAssertFalse(
      machine.serviceSharedVirtualDevicePageWaitingForMemory(
        domain: host.domain.pointee, objectProcess: process,
        address: sharedBase, access: [.execute], publishDevice: publish))
    recorder.refuse = true
    XCTAssertFalse(
      machine.serviceSharedVirtualDevicePageWaitingForMemory(
        domain: host.domain.pointee, objectProcess: process,
        address: sharedBase, access: [.read], publishDevice: publish))
  }

  func testPressureMalformedIdentityAndForeignProcessNeverReachTheMemoryOwner() {
    let host = SharedHost(bindings: 4)
    let process: UInt64 = 11
    XCTAssertTrue(host.occupyDomain(process: process))
    let recorder = Recorder()
    let memorySpace = host.memorySpace(forObjectProcess: process)
    let machine = machine(recorder, process: process, memorySpace: memorySpace)

    recorder.waitForMemory = true
    XCTAssertFalse(
      machine.serviceSharedVirtualDevicePage(
        domain: host.domain.pointee, objectProcess: process,
        address: sharedBase, access: [.read], publishDevice: publish))
    XCTAssertEqual(recorder.requests.count, 1)
    recorder.waitForMemory = false

    XCTAssertFalse(
      machine.serviceSharedVirtualDevicePage(
        domain: host.domain.pointee, objectProcess: process,
        address: sharedBase, access: [.write, .execute], publishDevice: publish))
    XCTAssertFalse(
      machine.serviceSharedVirtualDevicePage(
        domain: host.domain.pointee, objectProcess: process + 1,
        address: sharedBase, access: [.read], publishDevice: publish))
    XCTAssertEqual(recorder.requests.count, 1)
  }
}

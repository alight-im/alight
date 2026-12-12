import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class DeviceKitWireEdgeTests: XCTestCase {
  private let user: Range<UInt64> = 0x1000..<0x3000

  func testConfigReadWriteGeometryAndWidthValues() {
    XCTAssertEqual(
      assessDeviceConfigReadWire(offset: 0, width: 1),
      .valid(offset: 0, width: 1, value: nil))
    XCTAssertEqual(
      assessDeviceConfigReadWire(offset: 0xffe, width: 2),
      .valid(offset: 0xffe, width: 2, value: nil))
    XCTAssertEqual(
      assessDeviceConfigReadWire(offset: 0xffc, width: 4),
      .valid(offset: 0xffc, width: 4, value: nil))
    XCTAssertEqual(
      assessDeviceConfigReadWire(offset: 0x40, width: 0),
      .refused(.unknownWidth(0)))
    XCTAssertEqual(
      assessDeviceConfigReadWire(offset: 0x40, width: 3),
      .refused(.unknownWidth(3)))
    XCTAssertEqual(
      assessDeviceConfigReadWire(offset: 4096, width: 4),
      .refused(.offsetOutsideConfigurationSpace(4096)))
    XCTAssertEqual(
      assessDeviceConfigReadWire(offset: 0x41, width: 2),
      .refused(.misalignedOffset(offset: 0x41, width: 2)))

    XCTAssertEqual(
      assessDeviceConfigWriteWire(offset: 0x80, width: 1, value: 0xff),
      .valid(offset: 0x80, width: 1, value: 0xff))
    XCTAssertEqual(
      assessDeviceConfigWriteWire(offset: 0x80, width: 2, value: 0xffff),
      .valid(offset: 0x80, width: 2, value: 0xffff))
    XCTAssertEqual(
      assessDeviceConfigWriteWire(offset: 0x80, width: 4, value: 0xffff_ffff),
      .valid(offset: 0x80, width: 4, value: 0xffff_ffff))
    XCTAssertEqual(
      assessDeviceConfigWriteWire(offset: 0x80, width: 1, value: 0x100),
      .refused(.valueExceedsWidth(value: 0x100, width: 1)))
    XCTAssertEqual(
      assessDeviceConfigWriteWire(offset: 0x80, width: 2, value: 0x1_0000),
      .refused(.valueExceedsWidth(value: 0x1_0000, width: 2)))
    XCTAssertEqual(
      assessDeviceConfigWriteWire(offset: 0x80, width: 4, value: 0x1_0000_0000),
      .refused(.valueExceedsWidth(value: 0x1_0000_0000, width: 4)))
  }

  func testPowerResetAndBooleanScalarsAreClosed() {
    XCTAssertEqual(assessDevicePowerStateWire(0), .valid(0))
    XCTAssertEqual(assessDevicePowerStateWire(4), .valid(4))
    XCTAssertEqual(assessDevicePowerStateWire(5), .unknownValue(5))
    XCTAssertEqual(assessDeviceResetKindWire(1), .valid(1))
    XCTAssertEqual(assessDeviceResetKindWire(3), .valid(3))
    XCTAssertEqual(assessDeviceResetKindWire(0), .unknownValue(0))
    XCTAssertEqual(assessDeviceResetKindWire(4), .unknownValue(4))
    XCTAssertEqual(assessDeviceBooleanWire(0), .valid(0))
    XCTAssertEqual(assessDeviceBooleanWire(1), .valid(1))
    XCTAssertEqual(assessDeviceBooleanWire(2), .unknownValue(2))
  }

  func testHandleListQueryCapacityAndOutputSpan() {
    XCTAssertEqual(
      assessDeviceHandleListWire(.mmioRanges, output: 0, capacity: 0, userRange: user),
      .countQuery)
    XCTAssertEqual(
      assessDeviceHandleListWire(.mmioRanges, output: 0x1000, capacity: 0, userRange: user),
      .refused(.zeroCapacityRequiresZeroOutput))
    XCTAssertEqual(
      assessDeviceHandleListWire(.mmioRanges, output: 0x1000, capacity: 2, userRange: user),
      .valid(byteCount: 16))
    XCTAssertEqual(
      assessDeviceHandleListWire(.mmioRanges, output: 0x1000, capacity: 17, userRange: user),
      .refused(.tooManyEntries(17)))
    XCTAssertEqual(
      assessDeviceHandleListWire(.wiredInterrupts, output: 0x1000, capacity: 2048, userRange: user),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessDeviceHandleListWire(.wiredInterrupts, output: 0x1000, capacity: 2049, userRange: user),
      .refused(.tooManyEntries(2049)))
    XCTAssertEqual(
      assessDeviceHandleListWire(.mmioRanges, output: 0, capacity: 1, userRange: user),
      .refused(.missingOutput))
    XCTAssertEqual(
      assessDeviceHandleListWire(.mmioRanges, output: 0x1004, capacity: 1, userRange: user),
      .refused(.invalidOutputSpan(.misaligned)))
    XCTAssertEqual(
      assessDeviceHandleListWire(.mmioRanges, output: 0x2ff8, capacity: 2, userRange: user),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
  }

  func testVectorAllocationWireDimensionsAndOutput() {
    XCTAssertEqual(
      assessDeviceVectorAllocationWire(
        count: 1, output: 0x1000, capacity: 1, userRange: user),
      .valid(count: 1, byteCount: 8))
    XCTAssertEqual(
      assessDeviceVectorAllocationWire(
        count: 2, output: 0x1000, capacity: 4, userRange: user),
      .valid(count: 2, byteCount: 32))
    XCTAssertEqual(
      assessDeviceVectorAllocationWire(
        count: 0, output: 0x1000, capacity: 1, userRange: user),
      .refused(.zeroCount))
    XCTAssertEqual(
      assessDeviceVectorAllocationWire(
        count: 2049, output: 0x1000, capacity: 2049, userRange: user),
      .refused(.tooManyEntries(2049)))
    XCTAssertEqual(
      assessDeviceVectorAllocationWire(
        count: 2, output: 0x1000, capacity: 1, userRange: user),
      .refused(.capacityBelowCount(count: 2, capacity: 1)))
    XCTAssertEqual(
      assessDeviceVectorAllocationWire(
        count: 1, output: 0, capacity: 1, userRange: user),
      .refused(.missingOutput))
    XCTAssertEqual(
      assessDeviceVectorAllocationWire(
        count: 1, output: 0x1004, capacity: 1, userRange: user),
      .refused(.invalidOutputSpan(.misaligned)))
  }

  func testFirmwareArrayWireShapeAndIndependentDirections() {
    XCTAssertEqual(
      assessDeviceFirmwareCallWire(
        service: 0, input: 0, inputCount: 0,
        output: 0, outputCapacity: 0, userRange: user),
      .valid(inputWords: 0, outputWords: 0))
    XCTAssertEqual(
      assessDeviceFirmwareCallWire(
        service: 255, input: 0x1000, inputCount: 2,
        output: 0x1000, outputCapacity: 1, userRange: user),
      .valid(inputWords: 2, outputWords: 1),
      "input is copied before output is written, so overlap is valid wire shape")
    XCTAssertEqual(
      assessDeviceFirmwareCallWire(
        service: 256, input: 0, inputCount: 0,
        output: 0, outputCapacity: 0, userRange: user),
      .refused(.serviceOutOfRange(256)))
    XCTAssertEqual(
      assessDeviceFirmwareCallWire(
        service: 1, input: 0x1000, inputCount: 17,
        output: 0, outputCapacity: 0, userRange: user),
      .refused(.tooManyInputWords(17)))
    XCTAssertEqual(
      assessDeviceFirmwareCallWire(
        service: 1, input: 0, inputCount: 0,
        output: 0x1000, outputCapacity: 17, userRange: user),
      .refused(.tooManyOutputWords(17)))
    XCTAssertEqual(
      assessDeviceFirmwareCallWire(
        service: 1, input: 0x1000, inputCount: 0,
        output: 0, outputCapacity: 0, userRange: user),
      .refused(.zeroCountRequiresZeroInput))
    XCTAssertEqual(
      assessDeviceFirmwareCallWire(
        service: 1, input: 0, inputCount: 0,
        output: 0x1000, outputCapacity: 0, userRange: user),
      .refused(.zeroCountRequiresZeroOutput))
    XCTAssertEqual(
      assessDeviceFirmwareCallWire(
        service: 1, input: 0, inputCount: 1,
        output: 0, outputCapacity: 0, userRange: user),
      .refused(.missingInput))
    XCTAssertEqual(
      assessDeviceFirmwareCallWire(
        service: 1, input: 0, inputCount: 0,
        output: 0, outputCapacity: 1, userRange: user),
      .refused(.missingOutput))
    XCTAssertEqual(
      assessDeviceFirmwareCallWire(
        service: 1, input: 0x1004, inputCount: 1,
        output: 0, outputCapacity: 0, userRange: user),
      .refused(.invalidInputSpan(.misaligned)))
    XCTAssertEqual(
      assessDeviceFirmwareCallWire(
        service: 1, input: 0, inputCount: 0,
        output: 0x2ff8, outputCapacity: 2, userRange: user),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
  }

  func testMmioMapAndDoorbellWireGeometry() {
    XCTAssertEqual(
      assessMmioRangeMapWire(offset: 0, bytes: 4096, cache: 0, pageBytes: 4096),
      .valid(frameBuffer: false))
    XCTAssertEqual(
      assessMmioRangeMapWire(offset: 4096, bytes: 8192, cache: 1, pageBytes: 4096),
      .valid(frameBuffer: true))
    XCTAssertEqual(
      assessMmioRangeMapWire(offset: 0, bytes: 0, cache: 0, pageBytes: 4096),
      .refused(.zeroBytes))
    XCTAssertEqual(
      assessMmioRangeMapWire(offset: 0, bytes: 4096, cache: 2, pageBytes: 4096),
      .refused(.unknownCacheMode(2)))
    XCTAssertEqual(
      assessMmioRangeMapWire(offset: 1, bytes: 4096, cache: 0, pageBytes: 4096),
      .refused(.misalignedOffset(offset: 1, pageBytes: 4096)))
    XCTAssertEqual(
      assessMmioRangeMapWire(offset: 0, bytes: 4097, cache: 0, pageBytes: 4096),
      .refused(.misalignedLength(bytes: 4097, pageBytes: 4096)))
    XCTAssertEqual(
      assessMmioRangeMapWire(
        offset: UInt64.max - 4095, bytes: 4096, cache: 0, pageBytes: 4096),
      .refused(.extentOverflow))

    XCTAssertEqual(assessMmioDoorbellWire(offset: 0, pageBytes: 4096), .valid)
    XCTAssertEqual(assessMmioDoorbellWire(offset: 8192, pageBytes: 4096), .valid)
    XCTAssertEqual(
      assessMmioDoorbellWire(offset: 2048, pageBytes: 4096),
      .misalignedOffset(offset: 2048, pageBytes: 4096))
    XCTAssertEqual(
      assessMmioDoorbellWire(offset: UInt64.max - 4095, pageBytes: 4096),
      .extentOverflow)
  }

  func testDmaCreateScalarShape() {
    XCTAssertEqual(
      assessDmaBufferCreateWire(bytes: 1, access: 1),
      .valid(deviceRead: true, deviceWrite: false))
    XCTAssertEqual(
      assessDmaBufferCreateWire(bytes: 1, access: 2),
      .valid(deviceRead: false, deviceWrite: true))
    XCTAssertEqual(
      assessDmaBufferCreateWire(bytes: .max, access: 3),
      .valid(deviceRead: true, deviceWrite: true))
    XCTAssertEqual(
      assessDmaBufferCreateWire(bytes: 0, access: 1), .refused(.zeroBytes))
    XCTAssertEqual(
      assessDmaBufferCreateWire(bytes: 1, access: 0), .refused(.unknownAccess(0)))
    XCTAssertEqual(
      assessDmaBufferCreateWire(bytes: 1, access: 4), .refused(.unknownAccess(4)))
  }

  func testDeviceRootFixedRecordOutputSpans() {
    XCTAssertEqual(
      assessDeviceRootRecordOutputWire(.snapshotNode, output: 0x1000, userRange: user),
      .valid(byteCount: 512))
    XCTAssertEqual(
      assessDeviceRootRecordOutputWire(.changeEvent, output: 0x1000, userRange: user),
      .valid(byteCount: 528))
    XCTAssertEqual(
      assessDeviceRootRecordOutputWire(.snapshotNode, output: 0x1004, userRange: user),
      .invalidOutputSpan(.misaligned))
    XCTAssertEqual(
      assessDeviceRootRecordOutputWire(.changeEvent, output: 0x2e00, userRange: user),
      .invalidOutputSpan(.extendsBeyondUserEnd))
    XCTAssertEqual(
      assessDeviceRootRecordOutputWire(.snapshotNode, output: 0, userRange: user),
      .invalidOutputSpan(.belowUserRange))
  }

  func testDeviceRootCreateSlotEvidenceOrderRetryAndOwnership() {
    let rootFailure = assessDeviceRootCreateSlotWire(
      resource: .invalidHandle, driver: .invalidHandle,
      firstCreation: .missingNode, retryCreation: .created,
      handleCapacityAvailable: false)
    XCTAssertEqual(rootFailure.outcome, .refused(.invalidHandle))
    XCTAssertEqual(rootFailure.steps, [.proveDeviceRoot])
    XCTAssertEqual(rootFailure.ownership, .noMutation)
    XCTAssertEqual(rootFailure.diagnostic, .none)

    let driverFailure = assessDeviceRootCreateSlotWire(
      resource: .proven, driver: .accessDenied,
      firstCreation: .missingNode, retryCreation: .created,
      handleCapacityAvailable: true)
    XCTAssertEqual(driverFailure.outcome, .refused(.accessDenied))
    XCTAssertEqual(driverFailure.steps, [.proveDeviceRoot, .proveDriverProcess])
    XCTAssertEqual(driverFailure.ownership, .noMutation)

    // A non-exhausted first attempt never consults the retry evidence.
    let missing = assessDeviceRootCreateSlotWire(
      resource: .proven, driver: .proven,
      firstCreation: .missingNode, retryCreation: .created,
      handleCapacityAvailable: true)
    XCTAssertEqual(missing.outcome, .refused(.notFound))
    XCTAssertEqual(
      missing.steps, [.proveDeviceRoot, .proveDriverProcess, .createSlot])
    XCTAssertEqual(missing.ownership, .noMutation)
    XCTAssertEqual(missing.diagnostic, .none)

    let unassignable = assessDeviceRootCreateSlotWire(
      resource: .proven, driver: .proven,
      firstCreation: .unassignableWithoutIommuCoverage, retryCreation: .created,
      handleCapacityAvailable: true)
    XCTAssertEqual(unassignable.outcome, .refused(.unsupported))
    XCTAssertEqual(unassignable.diagnostic, .deviceWithoutIommuCoverage)
    XCTAssertEqual(unassignable.ownership, .noMutation)

    let busy = assessDeviceRootCreateSlotWire(
      resource: .proven, driver: .proven,
      firstCreation: .refusedBusy, retryCreation: .created,
      handleCapacityAvailable: true)
    XCTAssertEqual(busy.outcome, .refused(.busy))

    let stillExhausted = assessDeviceRootCreateSlotWire(
      resource: .proven, driver: .proven,
      firstCreation: .exhausted, retryCreation: .exhausted,
      handleCapacityAvailable: true)
    XCTAssertEqual(stillExhausted.outcome, .refused(.outOfMemory))
    XCTAssertEqual(
      stillExhausted.steps,
      [.proveDeviceRoot, .proveDriverProcess, .createSlot, .reclaimAndRetryCreation])
    XCTAssertEqual(stillExhausted.ownership, .noMutation)

    let retried = assessDeviceRootCreateSlotWire(
      resource: .proven, driver: .proven,
      firstCreation: .exhausted, retryCreation: .created,
      handleCapacityAvailable: true)
    XCTAssertEqual(retried.outcome, .created)
    XCTAssertEqual(
      retried.steps,
      [.proveDeviceRoot, .proveDriverProcess, .createSlot, .reclaimAndRetryCreation,
       .installSlotHandle])
    XCTAssertEqual(retried.ownership, .installedSlotHandle)

    let noHandleCapacity = assessDeviceRootCreateSlotWire(
      resource: .proven, driver: .proven,
      firstCreation: .created, retryCreation: .unassignableWithoutIommuCoverage,
      handleCapacityAvailable: false)
    XCTAssertEqual(noHandleCapacity.outcome, .refused(.outOfMemory))
    XCTAssertEqual(noHandleCapacity.ownership, .creationRevokedAfterInstallFailure)
    XCTAssertEqual(noHandleCapacity.diagnostic, .none)
  }

  func testDeviceRootChangeRequestCursorAndRegistryOutcome() {
    let snapshot = assessDeviceRootChangeWire(
      after: .max, resource: .proven,
      registry: .snapshot(revision: 9, count: 3))
    XCTAssertEqual(snapshot.request, .snapshot)
    XCTAssertEqual(snapshot.outcome, .snapshot(revision: 9, count: 3))
    XCTAssertEqual(snapshot.steps, [.proveDeviceRoot, .readRegistry])

    let delta = assessDeviceRootChangeWire(
      after: 8, resource: .proven,
      registry: .changes(revision: 9, count: 2))
    XCTAssertEqual(delta.request, .delta(after: 8))
    XCTAssertEqual(delta.outcome, .changes(revision: 9, count: 2))

    let unchanged = assessDeviceRootChangeWire(
      after: 9, resource: .proven,
      registry: .unchanged(revision: 9))
    XCTAssertEqual(unchanged.outcome, .unchanged(revision: 9))

    let transitioning = assessDeviceRootChangeWire(
      after: 1, resource: .proven,
      registry: .transitioning)
    XCTAssertEqual(transitioning.outcome, .refused(.busy))

    let unproven = assessDeviceRootChangeWire(
      after: .max, resource: .notProven,
      registry: .snapshot(revision: 9, count: 3))
    XCTAssertEqual(unproven.outcome, .refused(.accessDenied))
    XCTAssertEqual(unproven.steps, [.proveDeviceRoot])
  }

  func testDeviceRootRecordQueryEvidenceOrderAndExactOutputShape() {
    let resourceFailure = assessDeviceRootRecordQueryWire(
      .snapshotNode, resource: .wrongType,
      revisionMatches: false, indexAvailable: false,
      output: 0, userRange: 0..<0)
    XCTAssertEqual(resourceFailure.outcome, .refused(.wrongResourceType))
    XCTAssertEqual(resourceFailure.steps, [.proveDeviceRoot])
    XCTAssertEqual(DeviceRootRecordQueryWireRefusal.wrongResourceType.errorCode, .wrongType)

    let missingOutput = assessDeviceRootRecordQueryWire(
      .snapshotNode, resource: .proven,
      revisionMatches: false, indexAvailable: false,
      output: 0, userRange: user)
    XCTAssertEqual(missingOutput.outcome, .refused(.missingOutput))
    XCTAssertEqual(missingOutput.steps, [.proveDeviceRoot, .validateOutputAddress])
    XCTAssertEqual(DeviceRootRecordQueryWireRefusal.missingOutput.errorCode, .invalidArgument)

    let misaligned = assessDeviceRootRecordQueryWire(
      .changeEvent, resource: .proven,
      revisionMatches: false, indexAvailable: false,
      output: 0x1004, userRange: user)
    XCTAssertEqual(misaligned.outcome, .refused(.misalignedOutput(0x1004)))
    XCTAssertEqual(misaligned.steps, [.proveDeviceRoot, .validateOutputAddress])

    let stale = assessDeviceRootRecordQueryWire(
      .snapshotNode, resource: .proven,
      revisionMatches: false, indexAvailable: false,
      output: 0x1000, userRange: user)
    XCTAssertEqual(stale.outcome, .refused(.staleRevision))
    XCTAssertEqual(
      stale.steps, [.proveDeviceRoot, .validateOutputAddress, .compareRevision])
    XCTAssertEqual(DeviceRootRecordQueryWireRefusal.staleRevision.errorCode, .badState)

    // Index existence is registry evidence before the output write. Even an
    // output span that will be invalid is not examined for a missing record.
    let missingIndex = assessDeviceRootRecordQueryWire(
      .changeEvent, resource: .proven,
      revisionMatches: true, indexAvailable: false,
      output: 0x2e00, userRange: user)
    XCTAssertEqual(missingIndex.outcome, .refused(.recordIndexUnavailable))
    XCTAssertEqual(
      missingIndex.steps,
      [.proveDeviceRoot, .validateOutputAddress, .compareRevision, .resolveRecordIndex])
    XCTAssertEqual(
      DeviceRootRecordQueryWireRefusal.recordIndexUnavailable.errorCode, .outOfRange)

    let node = assessDeviceRootRecordQueryWire(
      .snapshotNode, resource: .proven,
      revisionMatches: true, indexAvailable: true,
      output: 0x1000, userRange: user)
    XCTAssertEqual(node.outcome, .admitted(byteCount: 512))
    XCTAssertEqual(
      node.steps,
      [.proveDeviceRoot, .validateOutputAddress, .compareRevision, .resolveRecordIndex,
       .writeFixedRecord])

    let event = assessDeviceRootRecordQueryWire(
      .changeEvent, resource: .proven,
      revisionMatches: true, indexAvailable: true,
      output: 0x1000, userRange: user)
    XCTAssertEqual(event.outcome, .admitted(byteCount: 528))

    let shortSpan = assessDeviceRootRecordQueryWire(
      .changeEvent, resource: .proven,
      revisionMatches: true, indexAvailable: true,
      output: 0x2e00, userRange: user)
    XCTAssertEqual(
      shortSpan.outcome, .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      shortSpan.steps,
      [.proveDeviceRoot, .validateOutputAddress, .compareRevision, .resolveRecordIndex,
       .writeFixedRecord])
    XCTAssertEqual(
      DeviceRootRecordQueryWireRefusal.invalidOutputSpan(.extendsBeyondUserEnd).errorCode,
      .invalidArgument)
  }

  func testFenceAndDeviceMemoryGeometry() {
    XCTAssertEqual(assessFenceCreateWire(offset: 0), .valid)
    XCTAssertEqual(assessFenceCreateWire(offset: 8), .valid)
    XCTAssertEqual(assessFenceCreateWire(offset: 4), .misalignedWordOffset(4))

    XCTAssertEqual(
      assessDeviceMemoryDescribeWire(offset: 0, bytes: 4096, pageBytes: 4096), .valid)
    XCTAssertEqual(
      assessDeviceMemoryDescribeWire(offset: 4096, bytes: 8192, pageBytes: 4096), .valid)
    XCTAssertEqual(
      assessDeviceMemoryDescribeWire(offset: 0, bytes: 0, pageBytes: 4096),
      .refused(.zeroBytes))
    XCTAssertEqual(
      assessDeviceMemoryDescribeWire(offset: 1, bytes: 4096, pageBytes: 4096),
      .refused(.misalignedOffset(offset: 1, pageBytes: 4096)))
    XCTAssertEqual(
      assessDeviceMemoryDescribeWire(offset: 0, bytes: 1, pageBytes: 4096),
      .refused(.misalignedLength(bytes: 1, pageBytes: 4096)))
    XCTAssertEqual(
      assessDeviceMemoryDescribeWire(
        offset: UInt64.max - 4095, bytes: 4096, pageBytes: 4096),
      .refused(.extentOverflow))
  }

  func testGpuAddressReservationSizeAndEntropyGeometry() {
    let granule = UInt64(1) << 21
    XCTAssertEqual(assessDeviceAddressReservationWire(bytes: granule, granuleBytes: granule), .valid)
    XCTAssertEqual(
      assessDeviceAddressReservationWire(bytes: granule * 16, granuleBytes: granule), .valid)
    XCTAssertEqual(
      assessDeviceAddressReservationWire(bytes: 0, granuleBytes: granule),
      .refused(.zeroBytes))
    XCTAssertEqual(
      assessDeviceAddressReservationWire(bytes: granule + 4096, granuleBytes: granule),
      .refused(.notGranuleMultiple(bytes: granule + 4096, granuleBytes: granule)))

    let regionBytes = ((UInt64(1) << 47) - (UInt64(1) << 36)) - (UInt64(1) << 46)
    XCTAssertEqual(
      assessDeviceAddressReservationWire(bytes: regionBytes, granuleBytes: granule),
      .refused(.tooLargeForFullEntropy(bytes: regionBytes)))

    // The exact largest two-megabyte-granule reservation that still leaves
    // 2^24 positions is valid; one granule more is not.
    let largest = UInt64(0x1ff0_0020_0000)
    XCTAssertEqual(
      assessDeviceAddressReservationWire(bytes: largest, granuleBytes: granule), .valid)
    XCTAssertEqual(
      assessDeviceAddressReservationWire(bytes: largest + granule, granuleBytes: granule),
      .refused(.tooLargeForFullEntropy(bytes: largest + granule)))
  }
}

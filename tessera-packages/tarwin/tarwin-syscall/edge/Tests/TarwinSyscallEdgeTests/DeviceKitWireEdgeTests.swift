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

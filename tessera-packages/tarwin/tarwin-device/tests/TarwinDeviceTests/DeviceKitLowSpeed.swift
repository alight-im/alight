import TarwinDeviceKit
import XCTest

/// Test-only comparison helper: Result<Void, E> has no Equatable conformance
/// because Void has none, so success/failure expectations compare through
/// this switch instead.
private func expectVoid<E: Error & Equatable>(
  _ result: Result<Void, E>, _ expected: Result<Void, E>,
  file: StaticString = #filePath, line: UInt = #line
) {
  switch (result, expected) {
  case (.success, .success):
    break
  case (.failure(let actual), .failure(let wanted)):
    XCTAssertEqual(actual, wanted, file: file, line: line)
  default:
    XCTFail("result \(result) does not match \(expected)", file: file, line: line)
  }
}

final class DeviceKitLowSpeedTests: XCTestCase {
  private func capabilities(
    input: Bool = true, output: Bool = true, openDrain: Bool = true,
    interrupts: Set<GpioInterruptTrigger> = Set(GpioInterruptTrigger.allCases)
  ) -> GpioLineCapabilities {
    GpioLineCapabilities(input: input, output: output, openDrain: openDrain, interrupts: interrupts)
  }

  // MARK: GPIO

  func testGpioConstructionRefusesUnusableLines() {
    XCTAssertNil(GpioLineBroker(capabilities: []))
    XCTAssertNil(GpioLineBroker(capabilities: [capabilities(input: false, output: false)]))
    XCTAssertNotNil(GpioLineBroker(capabilities: [capabilities()]))
  }

  func testGpioExclusiveOwnership() {
    var broker = GpioLineBroker(capabilities: [capabilities(), capabilities()])!
    let first = GpioLineBroker.Consumer(node: 1, epoch: 1)
    let second = GpioLineBroker.Consumer(node: 2, epoch: 1)
    expectVoid(broker.acquire(line: 0, consumer: first), .success(()))
    expectVoid(broker.acquire(line: 0, consumer: second), .failure(.alreadyOwned))
    expectVoid(broker.acquire(line: 0, consumer: first), .failure(.alreadyOwned))
    expectVoid(broker.acquire(line: 5, consumer: first), .failure(.outOfRange))
    expectVoid(broker.acquire(line: 1, consumer: second), .success(()))
  }

  func testGpioConfigurationValidation() {
    var broker = GpioLineBroker(capabilities: [
      capabilities(openDrain: false),
      capabilities(output: false, interrupts: [.risingEdge]),
    ])!
    let consumer = GpioLineBroker.Consumer(node: 1, epoch: 1)
    expectVoid(broker.acquire(line: 0, consumer: consumer), .success(()))
    expectVoid(
      broker.configure(line: 0, consumer: consumer, direction: .outputOpenDrain),
      .failure(.directionUnsupported))
    expectVoid(
      broker.configure(line: 0, consumer: consumer, direction: .outputPushPull), .success(()))
    // An interrupt cannot arm on an output.
    expectVoid(
      broker.armInterrupt(line: 0, consumer: consumer, trigger: .risingEdge),
      .failure(.interruptOnOutput))
    // Direction switch disarms any previous trigger.
    expectVoid(broker.acquire(line: 1, consumer: consumer), .success(()))
    expectVoid(broker.configure(line: 1, consumer: consumer, direction: .input), .success(()))
    expectVoid(
      broker.armInterrupt(line: 1, consumer: consumer, trigger: .risingEdge), .success(()))
    expectVoid(
      broker.armInterrupt(line: 1, consumer: consumer, trigger: .levelLow),
      .failure(.interruptUnsupported))
    expectVoid(broker.configure(line: 1, consumer: consumer, direction: .input), .success(()))
    let grant = try? broker.grant(line: 1, consumer: consumer).get()
    XCTAssertEqual(grant?.trigger, nil)
  }

  func testGpioEpochExactOwnershipAndRevocation() {
    var broker = GpioLineBroker(capabilities: [capabilities(), capabilities(), capabilities()])!
    let old = GpioLineBroker.Consumer(node: 1, epoch: 1)
    let replacement = GpioLineBroker.Consumer(node: 1, epoch: 2)
    expectVoid(broker.acquire(line: 0, consumer: old), .success(()))
    expectVoid(broker.acquire(line: 2, consumer: old), .success(()))
    // The stale epoch of a replaced driver cannot release or reconfigure.
    expectVoid(broker.configure(line: 0, consumer: replacement, direction: .input), .failure(.notOwner))
    XCTAssertEqual(broker.revoke(consumer: old), [0, 2])
    // Lines are free again; the replacement can now own them.
    expectVoid(broker.acquire(line: 0, consumer: replacement), .success(()))
    XCTAssertEqual(broker.revoke(consumer: old), [])
    expectVoid(broker.release(line: 0, consumer: old), .failure(.notOwner))
    expectVoid(broker.release(line: 0, consumer: replacement), .success(()))
    expectVoid(broker.release(line: 0, consumer: replacement), .failure(.notOwner))
  }

  // MARK: I2C

  func testI2cAddressReservation() {
    XCTAssertNil(I2cAddress(sevenBit: 0x00))
    XCTAssertNil(I2cAddress(sevenBit: 0x07))
    XCTAssertNotNil(I2cAddress(sevenBit: 0x08))
    XCTAssertNotNil(I2cAddress(sevenBit: 0x77))
    XCTAssertNil(I2cAddress(sevenBit: 0x78))
    XCTAssertNil(I2cAddress(sevenBit: 0x7f))
    XCTAssertNil(I2cAddress(sevenBit: 0x80))
    XCTAssertNil(I2cAddress(tenBit: 0x400))
    XCTAssertNotNil(I2cAddress(tenBit: 0x3ff))
  }

  func testI2cTransferValidation() {
    let target = I2cAddress(sevenBit: 0x50)!
    let modes: Set<I2cSpeedMode> = [.standard, .fast]
    let write = I2cSegment(kind: .write, byteCount: 2)!
    let read = I2cSegment(kind: .read, byteCount: 16)!
    // Write-then-read repeated start composition is ordinary.
    guard case .success(let plan) = I2cTransferPlan.validate(
      target: target, mode: .fast, segments: [write, read],
      controllerModes: modes, segmentByteLimit: 1024)
    else { return XCTFail("valid transfer refused") }
    XCTAssertEqual(plan.segments.count, 2)
    XCTAssertEqual(
      I2cTransferPlan.validate(
        target: target, mode: .highSpeed, segments: [write],
        controllerModes: modes, segmentByteLimit: 1024),
      .failure(.modeUnsupported))
    XCTAssertEqual(
      I2cTransferPlan.validate(
        target: target, mode: .fast, segments: [],
        controllerModes: modes, segmentByteLimit: 1024),
      .failure(.empty))
    XCTAssertEqual(
      I2cTransferPlan.validate(
        target: target, mode: .fast, segments: [I2cSegment(kind: .read, byteCount: 2048)!],
        controllerModes: modes, segmentByteLimit: 1024),
      .failure(.segmentTooLong))
    // A zero-length write is a probe only as the whole transfer.
    let probe = I2cSegment(kind: .write, byteCount: 0)!
    XCTAssertEqual(
      I2cTransferPlan.validate(
        target: target, mode: .fast, segments: [probe],
        controllerModes: modes, segmentByteLimit: 1024),
      .success(I2cTransferPlan(
        target: target, mode: .fast, segments: [probe],
        controllerModes: modes, segmentByteLimit: 1024)!))
    XCTAssertEqual(
      I2cTransferPlan.validate(
        target: target, mode: .fast, segments: [probe, read],
        controllerModes: modes, segmentByteLimit: 1024),
      .failure(.misplacedProbe))
    // Zero-length reads cannot even be constructed.
    XCTAssertNil(I2cSegment(kind: .read, byteCount: 0))
  }

  // MARK: I3C

  func testI3cAdmission() {
    XCTAssertNil(I3cAddress(dynamic: 0x07))
    XCTAssertNil(I3cAddress(dynamic: 0x80))
    // Broadcast and every one-bit-away collision address refuse private
    // transfers; other seven-bit addresses above the low reserved group are
    // valid dynamic targets.
    let collisionAddresses: [UInt8] = [0x3e, 0x5e, 0x6e, 0x76, 0x7a, 0x7c, 0x7e, 0x7f]
    for address in collisionAddresses {
      XCTAssertNil(I3cAddress(dynamic: address))
    }
    let validAddresses: [UInt8] = [0x08, 0x20, 0x77, 0x78, 0x79, 0x7b, 0x7d]
    for address in validAddresses {
      XCTAssertNotNil(I3cAddress(dynamic: address))
    }
    let target = I3cAddress(dynamic: 0x20)!
    XCTAssertEqual(
      I3cTransferPlan.validate(target: target, kind: .read, byteCount: 0, payloadByteLimit: 256),
      .failure(.empty))
    XCTAssertEqual(
      I3cTransferPlan.validate(target: target, kind: .read, byteCount: 257, payloadByteLimit: 256),
      .failure(.payloadTooLong))
    guard case .success(let plan) = I3cTransferPlan.validate(
      target: target, kind: .write, byteCount: 4, payloadByteLimit: 256)
    else { return XCTFail("valid transfer refused") }
    XCTAssertEqual(plan.byteCount, 4)
  }

  // MARK: SPI

  private func spiShape() -> SpiControllerShape {
    SpiControllerShape(
      chipSelects: 2, minimumBitsPerWord: 8, maximumBitsPerWord: 16,
      minimumClockHz: 1000, maximumClockHz: 50_000_000, transferByteLimit: 4096)!
  }

  func testSpiAdmission() {
    let shape = spiShape()
    XCTAssertNil(SpiControllerShape(
      chipSelects: 0, minimumBitsPerWord: 8, maximumBitsPerWord: 16,
      minimumClockHz: 1, maximumClockHz: 2, transferByteLimit: 4))
    guard case .success(let plan) = SpiTransferPlan.validate(
      chipSelect: 1, mode: .mode3, bitsPerWord: 8, clockHz: 1_000_000, byteCount: 64,
      shape: shape)
    else { return XCTFail("valid transfer refused") }
    XCTAssertEqual(plan.byteCount, 64)
    XCTAssertEqual(
      SpiTransferPlan.validate(
        chipSelect: 2, mode: .mode0, bitsPerWord: 8, clockHz: 1_000_000, byteCount: 8, shape: shape),
      .failure(.chipSelectOutOfRange))
    XCTAssertEqual(
      SpiTransferPlan.validate(
        chipSelect: 0, mode: .mode0, bitsPerWord: 4, clockHz: 1_000_000, byteCount: 8, shape: shape),
      .failure(.wordLengthOutOfRange))
    XCTAssertEqual(
      SpiTransferPlan.validate(
        chipSelect: 0, mode: .mode0, bitsPerWord: 8, clockHz: 999, byteCount: 8, shape: shape),
      .failure(.clockOutOfRange))
    XCTAssertEqual(
      SpiTransferPlan.validate(
        chipSelect: 0, mode: .mode0, bitsPerWord: 8, clockHz: 1_000_000, byteCount: 0, shape: shape),
      .failure(.empty))
    XCTAssertEqual(
      SpiTransferPlan.validate(
        chipSelect: 0, mode: .mode0, bitsPerWord: 8, clockHz: 1_000_000, byteCount: 4097, shape: shape),
      .failure(.transferTooLong))
    // Sixteen-bit words: an odd byte count cannot clock whole words.
    XCTAssertEqual(
      SpiTransferPlan.validate(
        chipSelect: 0, mode: .mode0, bitsPerWord: 16, clockHz: 1_000_000, byteCount: 3, shape: shape),
      .failure(.raggedWordBoundary))
    guard case .success(let words16) = SpiTransferPlan.validate(
      chipSelect: 0, mode: .mode0, bitsPerWord: 16, clockHz: 1_000_000, byteCount: 4, shape: shape)
    else { return XCTFail("word-aligned transfer refused") }
    XCTAssertEqual(words16.bitsPerWord, 16)
  }

  // MARK: UART

  func testUartLineValidation() {
    expectVoid(
      UartLineConfiguration.validate(
        baudRate: 115200, dataBits: 8, parity: .none, twoStopBits: false,
        minimumBaud: 300, maximumBaud: 4_000_000).map { _ in () },
      .success(()))
    expectVoid(
      UartLineConfiguration.validate(
        baudRate: 299, dataBits: 8, parity: .none, twoStopBits: false,
        minimumBaud: 300, maximumBaud: 4_000_000).map { _ in () },
      .failure(.baudOutOfRange))
    expectVoid(
      UartLineConfiguration.validate(
        baudRate: 115200, dataBits: 9, parity: .none, twoStopBits: false,
        minimumBaud: 300, maximumBaud: 4_000_000).map { _ in () },
      .failure(.dataBitsOutOfRange))
    expectVoid(
      UartLineConfiguration.validate(
        baudRate: 115200, dataBits: 5, parity: .even, twoStopBits: true,
        minimumBaud: 300, maximumBaud: 4_000_000).map { _ in () },
      .failure(.fiveBitsTwoStops))
  }

  // MARK: SDIO

  func testSdioAdmission() {
    let shape512 = SdioTransferShape(maximumByteCount: 512, maximumBlockSize: 512)!
    let shape2048 = SdioTransferShape(maximumByteCount: 512, maximumBlockSize: 2048)!
    XCTAssertNil(SdioTransferShape(maximumByteCount: 0, maximumBlockSize: 512))
    XCTAssertNil(SdioTransferShape(maximumByteCount: 513, maximumBlockSize: 512))
    XCTAssertNil(SdioTransferShape(maximumByteCount: 512, maximumBlockSize: 0))
    XCTAssertNil(SdioTransferShape(maximumByteCount: 512, maximumBlockSize: 2049))
    XCTAssertEqual(
      SdioTransferPlan.validateDirect(function: 0, register: 0, write: nil),
      .failure(.functionOutOfRange))
    XCTAssertEqual(
      SdioTransferPlan.validateDirect(function: 1, register: 1 << 17, write: nil),
      .failure(.registerOutOfRange))
    guard case .success(let direct) = SdioTransferPlan.validateDirect(
      function: 2, register: 0x1234, write: 0xff)
    else { return XCTFail("valid direct refused") }
    XCTAssertEqual(direct, .direct(function: 2, register: 0x1234, write: 0xff))
    XCTAssertEqual(
      SdioTransferPlan.validateExtendedBytes(
        function: 1, register: 0, byteCount: 0, incrementing: true, write: false, shape: shape512),
      .failure(.empty))
    guard case .success(let bytes512) = SdioTransferPlan.validateExtendedBytes(
      function: 1, register: 0, byteCount: 512, incrementing: true, write: false, shape: shape512)
    else { return XCTFail("maximum bounded byte transfer refused") }
    XCTAssertEqual(
      bytes512, .extendedBytes(
        function: 1, register: 0, byteCount: 512, incrementing: true, write: false))
    XCTAssertEqual(
      SdioTransferPlan.validateExtendedBytes(
        function: 1, register: 0, byteCount: 513, incrementing: true, write: false, shape: shape512),
      .failure(.byteCountOutOfRange))
    let narrowBytes = SdioTransferShape(maximumByteCount: 128, maximumBlockSize: 2048)!
    XCTAssertEqual(
      SdioTransferPlan.validateExtendedBytes(
        function: 1, register: 0, byteCount: 129, incrementing: true, write: false, shape: narrowBytes),
      .failure(.byteCountOutOfRange))
    XCTAssertEqual(
      SdioTransferPlan.validateExtendedBlocks(
        function: 1, register: 0, blockSize: 513, blockCount: 1,
        incrementing: false, write: false, shape: shape512),
      .failure(.blockSizeOutOfRange))
    guard case .success(let largeBlock) = SdioTransferPlan.validateExtendedBlocks(
      function: 1, register: 0, blockSize: 1024, blockCount: 1,
      incrementing: false, write: false, shape: shape2048)
    else { return XCTFail("hardware-shaped large block refused") }
    XCTAssertEqual(
      largeBlock, .extendedBlocks(
        function: 1, register: 0, blockSize: 1024, blockCount: 1,
        incrementing: false, write: false))
    XCTAssertEqual(
      SdioTransferPlan.validateExtendedBlocks(
        function: 1, register: 0, blockSize: 512, blockCount: 0,
        incrementing: false, write: false, shape: shape512),
      .failure(.unbounded))
    XCTAssertEqual(
      SdioTransferPlan.validateExtendedBlocks(
        function: 1, register: 0, blockSize: 512, blockCount: 512,
        incrementing: false, write: false, shape: shape512),
      .failure(.blockCountOutOfRange))
    guard case .success(let maximum) = SdioTransferPlan.validateExtendedBlocks(
      function: 1, register: 0, blockSize: 512, blockCount: 511,
      incrementing: false, write: false, shape: shape512)
    else { return XCTFail("maximum bounded block transfer refused") }
    XCTAssertEqual(
      maximum, .extendedBlocks(
        function: 1, register: 0, blockSize: 512, blockCount: 511, incrementing: false, write: false))
    guard case .success(let blocks) = SdioTransferPlan.validateExtendedBlocks(
      function: 1, register: 4, blockSize: 256, blockCount: 3,
      incrementing: true, write: true, shape: shape512)
    else { return XCTFail("valid block transfer refused") }
    XCTAssertEqual(
      blocks, .extendedBlocks(
        function: 1, register: 4, blockSize: 256, blockCount: 3, incrementing: true, write: true))
  }
}

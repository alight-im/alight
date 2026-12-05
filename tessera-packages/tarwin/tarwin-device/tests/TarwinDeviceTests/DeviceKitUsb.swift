import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitUsbTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func deviceBytes(
    bcdUSB: UInt16 = 0x0200, maxPacketZero: UInt8 = 64, configurations: UInt8 = 1
  ) -> [UInt8] {
    [
      18, 1, UInt8(bcdUSB & 0xff), UInt8(bcdUSB >> 8),
      0, 0, 0, maxPacketZero,
      0x34, 0x12, 0x78, 0x56,
      0x01, 0x00, 0, 0, 0, configurations,
    ]
  }

  private func device(speed: UsbSpeed = .high) -> UsbDeviceDescriptor {
    guard let device = UsbDeviceDescriptor(bytes: deviceBytes(), speed: speed)
    else { fatalError("malformed test device descriptor") }
    return device
  }

  /// One ordinary full/high-speed interrupt-interface configuration.
  private func interruptConfigBytes(
    configurationValue: UInt8 = 1, maxPower: UInt8 = 50,
    attributes: UInt8 = 0x80, endpointType: UInt8 = 3, endpointMaxPacket: UInt16 = 8,
    interfaceNumber: UInt8 = 0, alternate: UInt8 = 0
  ) -> [UInt8] {
    [
      9, 2, 25, 0, 1, configurationValue, 0, attributes, maxPower,
      9, 4, interfaceNumber, alternate, 1, 3, 1, 1, 0,
      7, 5, 0x81, endpointType, UInt8(endpointMaxPacket & 0xff),
      UInt8(endpointMaxPacket >> 8), 10,
    ]
  }

  private func parsedInterruptConfig(
    configurationValue: UInt8 = 1, maxPower: UInt8 = 50, attributes: UInt8 = 0x80,
    speed: UsbSpeed = .full
  ) -> UsbConfigurationDescription {
    let result = parseUsbConfiguration(
      bytes: interruptConfigBytes(
        configurationValue: configurationValue, maxPower: maxPower, attributes: attributes),
      speed: speed)
    guard case .success(let configuration) = result else {
      fatalError("malformed test configuration")
    }
    return configuration
  }

  func testDeviceDescriptorDecodesSpeedSpecificControlPacketEvidence() {
    let high = device(speed: .high)
    XCTAssertEqual(high.vendor, 0x1234)
    XCTAssertEqual(high.product, 0x5678)
    XCTAssertEqual(high.maxPacketZeroBytes, 64)
    XCTAssertEqual(high.configurationCount, 1)

    XCTAssertNil(UsbDeviceDescriptor(bytes: deviceBytes(maxPacketZero: 16), speed: .high))
    XCTAssertNil(UsbDeviceDescriptor(bytes: deviceBytes(maxPacketZero: 16), speed: .low))
    XCTAssertNotNil(UsbDeviceDescriptor(bytes: deviceBytes(maxPacketZero: 8), speed: .low))

    var superBytes = deviceBytes(bcdUSB: 0x0300, maxPacketZero: 9)
    XCTAssertEqual(
      UsbDeviceDescriptor(bytes: superBytes, speed: .superSpeed)?.maxPacketZeroBytes, 512)
    superBytes[2] = 0x00
    superBytes[3] = 0x02
    XCTAssertNil(UsbDeviceDescriptor(bytes: superBytes, speed: .superSpeed))
  }

  func testInterruptConfigurationParsesHierarchyAndEndpoint() {
    let result = parseUsbConfiguration(bytes: interruptConfigBytes(), speed: .full)
    guard case .success(let configuration) = result else {
      return XCTFail("valid configuration rejected: \(result)")
    }
    XCTAssertEqual(configuration.configurationValue, 1)
    XCTAssertEqual(configuration.interfaces.count, 1)
    let interface = configuration.interfaces[0]
    XCTAssertEqual(interface.number, 0)
    XCTAssertEqual(interface.endpoints.count, 1)
    let endpoint = interface.endpoints[0]
    XCTAssertEqual(endpoint.number, 1)
    XCTAssertTrue(endpoint.isInput)
    XCTAssertEqual(endpoint.transferType, .interrupt)
    XCTAssertEqual(endpoint.maxPacketBytes, 8)
    XCTAssertEqual(endpoint.interval, 10)
    XCTAssertNil(endpoint.companion)
  }

  func testAlternateSettingsAreOneInterfaceAndDuplicatesAreMalformed() {
    var bytes: [UInt8] = [9, 2, 41, 0, 1, 1, 0, 0x80, 25]
    bytes += [9, 4, 0, 0, 1, 3, 0, 0, 0]
    bytes += [7, 5, 0x81, 3, 8, 0, 10]
    bytes += [9, 4, 0, 1, 1, 3, 0, 0, 0]
    bytes += [7, 5, 0x81, 3, 16, 0, 10]

    guard case .success(let parsed) = parseUsbConfiguration(bytes: bytes, speed: .full)
    else { return XCTFail("alternate-setting configuration rejected") }
    XCTAssertEqual(parsed.interfaces.count, 2)
    XCTAssertEqual(parsed.interfaces.map(\.alternateSetting), [0, 1])

    var duplicate = bytes
    duplicate[25 + 3] = 0
    XCTAssertEqual(
      parseUsbConfiguration(bytes: duplicate, speed: .full),
      .failure(.duplicateInterface(number: 0, alternateSetting: 0)))

    var noDefault = bytes
    noDefault[9 + 3] = 1
    noDefault[25 + 3] = 2
    XCTAssertEqual(
      parseUsbConfiguration(bytes: noDefault, speed: .full),
      .failure(.interfaceWithoutDefaultAlternate(0)))
  }

  func testEndpointAddressesAreConfigurationGlobalAcrossInterfaces() {
    var bytes: [UInt8] = [9, 2, 41, 0, 2, 1, 0, 0x80, 25]
    bytes += [9, 4, 0, 0, 1, 3, 0, 0, 0]
    bytes += [7, 5, 0x81, 3, 8, 0, 10]
    bytes += [9, 4, 1, 0, 1, 3, 0, 0, 0]
    bytes += [7, 5, 0x81, 3, 8, 0, 10]

    XCTAssertEqual(
      parseUsbConfiguration(bytes: bytes, speed: .full),
      .failure(.duplicateEndpoint(interface: 1, alternateSetting: 0, address: 0x81)))

    bytes[36] = 0x82
    guard case .success(let parsed) = parseUsbConfiguration(bytes: bytes, speed: .full)
    else { return XCTFail("distinct endpoint addresses across interfaces rejected") }
    XCTAssertEqual(parsed.interfaces.count, 2)
  }

  func testMalformedLengthsAndEndpointEvidenceFailClosed() {
    XCTAssertEqual(
      parseUsbConfiguration(bytes: Array(interruptConfigBytes().dropLast()), speed: .full),
      .failure(.configurationLengthMismatch))

    var zeroLength = interruptConfigBytes()
    zeroLength[18] = 0
    XCTAssertEqual(
      parseUsbConfiguration(bytes: zeroLength, speed: .full),
      .failure(.invalidDescriptorLength(offset: 18)))

    XCTAssertEqual(
      parseUsbConfiguration(bytes: interruptConfigBytes(endpointType: 2), speed: .low),
      .failure(.malformedEndpointDescriptor(offset: 18)))

    var endpointZero = interruptConfigBytes()
    endpointZero[20] = 0x80
    XCTAssertEqual(
      parseUsbConfiguration(bytes: endpointZero, speed: .full),
      .failure(.malformedEndpointDescriptor(offset: 18)))
  }

  func testSuperSpeedEndpointCompanionIsRequiredAndDecoded() {
    var bytes: [UInt8] = [9, 2, 31, 0, 1, 1, 0, 0x80, 18]
    bytes += [9, 4, 0, 0, 1, 8, 6, 80, 0]
    bytes += [7, 5, 0x01, 2, 0, 4, 0]
    bytes += [6, 48, 0, 0, 0, 0]

    guard case .success(let parsed) = parseUsbConfiguration(bytes: bytes, speed: .superSpeed)
    else { return XCTFail("SuperSpeed companion configuration rejected") }
    XCTAssertEqual(parsed.interfaces[0].endpoints[0].companion, .bulk(maximumStreams: 0))

    var missing = bytes
    missing[2] = 25
    missing.removeLast(6)
    XCTAssertEqual(
      parseUsbConfiguration(bytes: missing, speed: .superSpeed),
      .failure(.missingEndpointCompanion(interface: 0, alternateSetting: 0, address: 0x01)))

    var interrupted = bytes
    interrupted.insert(contentsOf: [2, 99], at: 25)
    interrupted[2] = 33
    XCTAssertEqual(
      parseUsbConfiguration(bytes: interrupted, speed: .superSpeed),
      .failure(.missingEndpointCompanion(interface: 0, alternateSetting: 0, address: 0x01)))
  }

  func testPeriodicSuperSpeedCompanionsEnforceAttributesAndCapacity() {
    func config(transferType: UInt8, maxPacket: UInt16, burst: UInt8, attributes: UInt8, bytesPerInterval: UInt16) -> [UInt8] {
      var bytes: [UInt8] = [9, 2, 31, 0, 1, 1, 0, 0x80, 18]
      bytes += [9, 4, 0, 0, 1, 8, 6, 80, 0]
      bytes += [7, 5, 0x01, transferType, UInt8(maxPacket & 0xff), UInt8(maxPacket >> 8), 1]
      bytes += [6, 48, burst, attributes, UInt8(bytesPerInterval & 0xff), UInt8(bytesPerInterval >> 8)]
      return bytes
    }

    XCTAssertEqual(
      parseUsbConfiguration(bytes: config(transferType: 3, maxPacket: 64, burst: 0, attributes: 1, bytesPerInterval: 64), speed: .superSpeed),
      .failure(.malformedEndpointCompanion(offset: 25)))
    guard case .success(let interrupt) = parseUsbConfiguration(
      bytes: config(transferType: 3, maxPacket: 64, burst: 1, attributes: 0, bytesPerInterval: 128),
      speed: .superSpeed)
    else { return XCTFail("valid interrupt companion rejected") }
    XCTAssertEqual(
      interrupt.interfaces[0].endpoints[0].companion,
      .periodic(maximumBurst: 2, opportunitiesPerBurst: 1, bytesPerServiceInterval: 128))
    XCTAssertEqual(
      parseUsbConfiguration(bytes: config(transferType: 3, maxPacket: 64, burst: 1, attributes: 0, bytesPerInterval: 129), speed: .superSpeed),
      .failure(.malformedEndpointCompanion(offset: 25)))

    guard case .success(let isochronous) = parseUsbConfiguration(
      bytes: config(transferType: 1, maxPacket: 1_024, burst: 0, attributes: 1, bytesPerInterval: 2_048),
      speed: .superSpeed)
    else { return XCTFail("valid isochronous companion rejected") }
    XCTAssertEqual(
      isochronous.interfaces[0].endpoints[0].companion,
      .periodic(maximumBurst: 1, opportunitiesPerBurst: 2, bytesPerServiceInterval: 2_048))
    XCTAssertEqual(
      parseUsbConfiguration(bytes: config(transferType: 1, maxPacket: 1_024, burst: 0, attributes: 1, bytesPerInterval: 2_049), speed: .superSpeed),
      .failure(.malformedEndpointCompanion(offset: 25)))
    guard case .success(let threeOpportunities) = parseUsbConfiguration(
      bytes: config(transferType: 1, maxPacket: 1_024, burst: 0, attributes: 2, bytesPerInterval: 3_072),
      speed: .superSpeed)
    else { return XCTFail("three-opportunity isochronous companion rejected") }
    XCTAssertEqual(threeOpportunities.interfaces[0].endpoints[0].companion,
      .periodic(maximumBurst: 1, opportunitiesPerBurst: 3, bytesPerServiceInterval: 3_072))
  }

  func testEndpointReservedEvidenceAndSuperSpeedBulkPacketFailClosed() {
    XCTAssertEqual(
      parseUsbConfiguration(bytes: interruptConfigBytes(endpointType: 3), speed: .full),
      .success(parsedInterruptConfig()))

    var reservedUsage = interruptConfigBytes()
    reservedUsage[21] |= 0x04
    XCTAssertEqual(
      parseUsbConfiguration(bytes: reservedUsage, speed: .full),
      .failure(.malformedEndpointDescriptor(offset: 18)))

    func superBulk(maxPacket: UInt16) -> [UInt8] {
      var bytes: [UInt8] = [9, 2, 31, 0, 1, 1, 0, 0x80, 18]
      bytes += [9, 4, 0, 0, 1, 8, 6, 80, 0]
      bytes += [7, 5, 0x01, 2, UInt8(maxPacket & 0xff), UInt8(maxPacket >> 8), 0]
      bytes += [6, 48, 0, 0, 0, 0]
      return bytes
    }
    XCTAssertEqual(
      parseUsbConfiguration(bytes: superBulk(maxPacket: 512), speed: .superSpeed),
      .failure(.malformedEndpointDescriptor(offset: 18)))
    guard case .success = parseUsbConfiguration(bytes: superBulk(maxPacket: 1_024), speed: .superSpeed)
    else { return XCTFail("exact SuperSpeed bulk maximum packet rejected") }

    XCTAssertNil(UsbPortPath(bytes: [32]))
    XCTAssertNotNil(UsbPortPath(bytes: [31]))

    guard case .success(let idleIsochronous) = parseUsbConfiguration(
      bytes: interruptConfigBytes(endpointType: 1, endpointMaxPacket: 0), speed: .full)
    else { return XCTFail("zero-bandwidth alternate-zero isochronous endpoint rejected") }
    XCTAssertEqual(idleIsochronous.interfaces[0].endpoints[0].maxPacketBytes, 0)
    XCTAssertEqual(
      parseUsbConfiguration(
        bytes: interruptConfigBytes(endpointType: 1, endpointMaxPacket: 0, alternate: 1), speed: .full),
      .failure(.malformedEndpointDescriptor(offset: 18)))
  }

  func testPowerAdmissionAndDeterministicConfigurationSelection() {
    XCTAssertEqual(usbConfigurationRequiredMilliamps(encodedMaxPower: 50, speed: .full), 100)
    XCTAssertEqual(usbConfigurationRequiredMilliamps(encodedMaxPower: 13, speed: .superSpeed), 104)
    XCTAssertEqual(
      admitUsbConfigurationPower(encodedMaxPower: 50, speed: .full, availableMilliamps: 100),
      .admit)
    XCTAssertEqual(
      admitUsbConfigurationPower(encodedMaxPower: 50, speed: .full, availableMilliamps: 99),
      .insufficientPortPower(requiredMilliamps: 100, availableMilliamps: 99))

    let expensive = parsedInterruptConfig(configurationValue: 1, maxPower: 100)
    let affordable = parsedInterruptConfig(configurationValue: 2, maxPower: 25)
    guard let set = UsbConfigurationSet([expensive, affordable], expectedCount: 2)
    else { return XCTFail("valid configuration set rejected") }
    XCTAssertEqual(set.select(speed: .full, availableMilliamps: 50)?.configurationValue, 2)
    XCTAssertEqual(set.select(speed: .full, availableMilliamps: 200)?.configurationValue, 1)
    XCTAssertNil(set.select(speed: .full, availableMilliamps: 40))
    XCTAssertNil(UsbConfigurationSet([expensive, expensive], expectedCount: 2))
  }

  func testDeviceAndInterfacePublicationPropertiesUseRegisteredUsbKeys() {
    let device = device()
    let configuration = parsedInterruptConfig(attributes: 0xa0)
    let properties = usbInterfaceProperties(
      device: device, speed: .high, configuration: configuration,
      interface: configuration.interfaces[0])
    XCTAssertEqual(properties["usb.vendor"], .u64(0x1234))
    XCTAssertEqual(properties["usb.product"], .u64(0x5678))
    XCTAssertEqual(properties["usb.interfaceClass"], .u64(3))
    XCTAssertEqual(properties["usb.interfaceNumber"], .u64(0))
    XCTAssertEqual(properties["usb.speed"], .u64(UInt64(UsbSpeed.high.rawValue)))
    XCTAssertEqual(properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(properties["power.selfPowered"], .bool(false))

    guard let path = UsbPortPath(bytes: [2, 1]) else { return XCTFail("valid port path rejected") }
    let input = usbDeviceNodeDescription(
      device: device, speed: .high, portPath: path, serial: Array("serial".utf8))
    XCTAssertEqual(input?.busLocalAddress, [2, 1])
    XCTAssertEqual(input?.serial, Array("serial".utf8))
    XCTAssertEqual(input?.properties["usb.vendor"], .u64(0x1234))

    let interfaces = usbInterfaceNodeDescriptions(
      device: device, speed: .high, configuration: configuration)
    XCTAssertEqual(interfaces.count, 1)
    XCTAssertEqual(interfaces[0].busLocalAddress, [0])
    XCTAssertEqual(interfaces[0].properties["usb.interfaceProtocol"], .u64(1))

    XCTAssertNil(UsbPortPath(bytes: []))
    XCTAssertNil(UsbPortPath(bytes: [1, 0]))
    XCTAssertNil(UsbPortPath(bytes: [1, 2, 3, 4, 5, 6, 7]))
  }

  func testSuperSpeedPlusIsochronousCompanionIsRequiredAndDecoded() {
    // Endpoint: isochronous, 1,024-byte packets. Primary companion: burst
    // encoding 15 (sixteen bursts), bit 7 set with Mult 3 (four opportunities),
    // superseded zero byte count. Capacity is exactly 1,024 * 16 * 4 = 65,536
    // bytes per service interval, which the primary 16-bit field cannot carry.
    func config(
      attributes: UInt8 = 0x83, primaryBytesPerInterval: UInt16 = 0,
      secondaryBytesPerInterval: UInt32 = 65_536, secondaryReserved: UInt8 = 0
    ) -> [UInt8] {
      var bytes: [UInt8] = [9, 2, 39, 0, 1, 1, 0, 0x80, 18]
      bytes += [9, 4, 0, 0, 1, 8, 6, 80, 0]
      bytes += [7, 5, 0x01, 1, 0, 4, 1]
      bytes += [
        6, 48, 15, attributes, UInt8(primaryBytesPerInterval & 0xff),
        UInt8(primaryBytesPerInterval >> 8),
      ]
      bytes += [
        8, 49, secondaryReserved, 0,
        UInt8(secondaryBytesPerInterval & 0xff), UInt8((secondaryBytesPerInterval >> 8) & 0xff),
        UInt8((secondaryBytesPerInterval >> 16) & 0xff), UInt8(secondaryBytesPerInterval >> 24),
      ]
      return bytes
    }

    guard case .success(let parsed) = parseUsbConfiguration(
      bytes: config(), speed: .superSpeedPlus)
    else { return XCTFail("SuperSpeedPlus isochronous companion configuration rejected") }
    XCTAssertEqual(
      parsed.interfaces[0].endpoints[0].companion,
      .periodic(maximumBurst: 16, opportunitiesPerBurst: 4, bytesPerServiceInterval: 65_536))

    // Exact capacity is admitted; one byte over the packet/burst/opportunity
    // product and a zero count are both malformed evidence.
    XCTAssertEqual(
      parseUsbConfiguration(
        bytes: config(secondaryBytesPerInterval: 65_537), speed: .superSpeedPlus),
      .failure(.malformedSuperSpeedPlusCompanion(offset: 31)))
    XCTAssertEqual(
      parseUsbConfiguration(
        bytes: config(secondaryBytesPerInterval: 0), speed: .superSpeedPlus),
      .failure(.malformedSuperSpeedPlusCompanion(offset: 31)))
    XCTAssertEqual(
      parseUsbConfiguration(bytes: config(secondaryReserved: 1), speed: .superSpeedPlus),
      .failure(.malformedSuperSpeedPlusCompanion(offset: 31)))

    // The declaration bit is SuperSpeedPlus-only, supersedes the primary byte
    // count and is the only admission of the four-opportunity Mult encoding.
    XCTAssertEqual(
      parseUsbConfiguration(bytes: config(), speed: .superSpeed),
      .failure(.malformedEndpointCompanion(offset: 25)))
    XCTAssertEqual(
      parseUsbConfiguration(
        bytes: config(primaryBytesPerInterval: 1), speed: .superSpeedPlus),
      .failure(.malformedEndpointCompanion(offset: 25)))
    XCTAssertEqual(
      parseUsbConfiguration(bytes: config(attributes: 0x03), speed: .superSpeedPlus),
      .failure(.malformedEndpointCompanion(offset: 25)))

    // The secondary companion is architecturally next: truncation, an
    // interposed class descriptor or an interface in its position all mean
    // the endpoint never received the evidence it declared.
    var missing = config()
    missing[2] = 31
    missing.removeLast(8)
    XCTAssertEqual(
      parseUsbConfiguration(bytes: missing, speed: .superSpeedPlus),
      .failure(.missingSuperSpeedPlusCompanion(interface: 0, alternateSetting: 0, address: 0x01)))
    var interposed = config()
    interposed.insert(contentsOf: [2, 99], at: 31)
    interposed[2] = 41
    XCTAssertEqual(
      parseUsbConfiguration(bytes: interposed, speed: .superSpeedPlus),
      .failure(.missingSuperSpeedPlusCompanion(interface: 0, alternateSetting: 0, address: 0x01)))

    // Without the declaration bit the descriptor has no position in any
    // hierarchy, and a wrong length is malformed even in position.
    let undeclared = config(attributes: 0x01, primaryBytesPerInterval: 1_024)
    XCTAssertEqual(
      parseUsbConfiguration(bytes: undeclared, speed: .superSpeedPlus),
      .failure(.misplacedSuperSpeedPlusCompanion(offset: 31)))
    var short = config()
    short[31] = 7
    short.remove(at: 38)
    short[2] = 38
    XCTAssertEqual(
      parseUsbConfiguration(bytes: short, speed: .superSpeedPlus),
      .failure(.malformedSuperSpeedPlusCompanion(offset: 31)))
  }

  /// Descriptor parsing is one pass over the maximum representable 64 KiB
  /// configuration window. The generous wall-clock bound is for a shared host;
  /// quadratic behavior at this size is orders of magnitude beyond it.
  func testConfigurationParseBenchmarkAtMaximumDescriptorWindow() {
    var bytes = interruptConfigBytes()
    let fillerCount = (65_535 - bytes.count) / 2
    for _ in 0..<fillerCount { bytes.append(contentsOf: [2, 99]) }
    bytes[2] = UInt8(bytes.count & 0xff)
    bytes[3] = UInt8(bytes.count >> 8)
    XCTAssertEqual(bytes.count, 65_535)

    let iterations = 32
    var accepted = 0
    let start = Self.nanoseconds()
    for _ in 0..<iterations {
      if case .success = parseUsbConfiguration(bytes: bytes, speed: .full) { accepted += 1 }
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(accepted, iterations)
    print("usb descriptor parse benchmark: \(elapsed) ns for \(iterations) maximum-window parses")
    XCTAssertLessThan(elapsed, 500_000_000)
  }
}

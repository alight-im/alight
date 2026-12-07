import TarwinPanicRecovery
import Testing

// Tarwin §30.3: the recovery kernel's end of a USB cable. These tests use a
// controller model whose observable behavior is the USB function's wire
// contract: setup requests arrive one at a time, control responses are
// complete transfers, bulk OUT packets arrive with packet boundaries, and
// bulk IN is limited to the advertised packet size. What is asserted is the
// host-visible behavior — enumeration, control acceptance or stall, byte
// order and loss behavior — not register sequences of one controller IP.

/// Pinned scratch memory for the value-type USB function.
private final class PinnedMemory {
  let buffer: UnsafeMutableRawBufferPointer
  init(bytes: Int, alignment: Int = 8) {
    buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: alignment)
  }
  deinit { buffer.deallocate() }
}

private final class ModelUsbController: UsbDeviceController {
  var events: [UsbDeviceBusEvent] = []
  var setups: [UsbSetupPacket] = []
  var controlOutPayloads: [[UInt8]] = []
  var controlResponses: [[UInt8]] = []
  var controlStatuses = 0
  var stalls = 0
  var address: UInt8 = 0
  var endpointConfiguration: (
    bulkOut: UInt8, bulkIn: UInt8, notification: UInt8,
    bulkPacket: UInt16, notificationPacket: UInt16
  )?
  var endpointsEnabled = false
  var interruptInPackets: [[UInt8]] = []
  var interruptReady = true
  var haltedEndpoints: Set<UInt8> = []
  var haltTransitions: [(UInt8, Bool)] = []
  var refuseHaltTransitions = false
  var refuseEndpointConfiguration = false
  var outPackets: [[UInt8]] = []
  var inPackets: [[UInt8]] = []
  var inReady = true
  var controlOutDamage = false
  var writeThenBulkError = false
  var lieOversizedPacket = false
  var lieNegativePacket = false
  var controlOutCountOverride: Int?
  private(set) var lastBulkOutWritableCount = 0
  private(set) var lastControlWritableCount = 0

  func pollBus() -> UsbDeviceBusEvent {
    events.isEmpty ? .none : events.removeFirst()
  }

  func takeSetup() -> UsbSetupPacket? {
    setups.isEmpty ? nil : setups.removeFirst()
  }

  func controlSend(_ bytes: UnsafeRawBufferPointer) -> Bool {
    controlResponses.append(Array(bytes))
    return true
  }

  func receiveControlData(into bytes: UnsafeMutableRawBufferPointer) -> UsbControlReception {
    guard !controlOutPayloads.isEmpty else { return .nothing }
    lastControlWritableCount = bytes.count
    let payload = controlOutPayloads.removeFirst()
    guard !controlOutDamage, payload.count <= bytes.count else { return .error }
    payload.withUnsafeBytes { bytes.copyMemory(from: $0) }
    return .bytes(controlOutCountOverride ?? payload.count)
  }

  func controlStatus() -> Bool {
    controlStatuses += 1
    return true
  }

  func controlStall() {
    stalls += 1
  }

  func setAddress(_ address: UInt8) {
    self.address = address
  }

  func configureEndpoints(
    bulkOut: UInt8, bulkIn: UInt8, notification: UInt8,
    bulkMaxPacketBytes: UInt16, notificationMaxPacketBytes: UInt16
  ) -> Bool {
    endpointConfiguration = (
      bulkOut, bulkIn, notification, bulkMaxPacketBytes, notificationMaxPacketBytes)
    endpointsEnabled = true
    haltedEndpoints.removeAll()
    return !refuseEndpointConfiguration
  }

  func interruptInReady() -> Bool { interruptReady }

  func sendInterruptIn(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard interruptReady, endpointsEnabled else { return false }
    interruptInPackets.append(Array(bytes))
    return true
  }

  func disableEndpoints() {
    endpointsEnabled = false
    haltedEndpoints.removeAll()
  }

  func endpointHalted(_ endpoint: UInt8) -> Bool {
    endpointsEnabled && haltedEndpoints.contains(endpoint)
  }

  func setEndpointHalt(_ endpoint: UInt8, halted: Bool) -> Bool {
    haltTransitions.append((endpoint, halted))
    guard endpointsEnabled, !refuseHaltTransitions else { return false }
    if halted {
      haltedEndpoints.insert(endpoint)
    } else {
      haltedEndpoints.remove(endpoint)
    }
    return true
  }

  func bulkInReady() -> Bool { inReady }

  func sendBulkIn(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard inReady, endpointsEnabled else { return false }
    inPackets.append(Array(bytes))
    return true
  }

  func receiveBulkOut(into bytes: UnsafeMutableRawBufferPointer) -> UsbBulkOutReception {
    guard endpointsEnabled else { return .nothing }
    lastBulkOutWritableCount = bytes.count
    if writeThenBulkError {
      for index in 0..<bytes.count { bytes[index] = 0xa5 }
      return .error
    }
    guard !outPackets.isEmpty else { return .nothing }
    let packet = outPackets.removeFirst()
    if !lieOversizedPacket, packet.count > bytes.count { return .error }
    let copied = min(packet.count, bytes.count)
    Array(packet.prefix(copied)).withUnsafeBytes { bytes.copyMemory(from: $0) }
    if lieNegativePacket { return .packet(-1) }
    return .packet(lieOversizedPacket ? packet.count : copied)
  }
}

private struct LimitedWait: SerialLinkWait {
  var polls = 0
  var limit = 3
  mutating func idle() -> Bool {
    polls += 1
    return polls < limit
  }
}

private func setup(
  _ type: UInt8, _ request: UInt8, value: UInt16 = 0, index: UInt16 = 0, length: UInt16 = 0
) -> UsbSetupPacket {
  UsbSetupPacket(requestType: type, request: request, value: value, index: index, length: length)
}

private func usbWorld(
  speed: UsbDeviceSpeed = .fullSpeed, highSpeedCapable: Bool = true
) -> (ModelUsbController, PinnedMemory, PinnedMemory, UsbCdcAcmFunction<ModelUsbController>)? {
  let controller = ModelUsbController()
  guard let identity = UsbCdcAcmIdentity(
    vendorID: 0x1209, productID: 0x5452, deviceRelease: 0x0100, speed: speed,
    highSpeedCapable: highSpeedCapable)
  else { return nil }
  let control = PinnedMemory(bytes: usbCdcAcmControlMemoryBytes)
  let packet = PinnedMemory(bytes: Int(speed.maximumBulkPacketBytes))
  guard let function = UsbCdcAcmFunction(
    controller: controller, identity: identity, control: control.buffer,
    receivePacket: packet.buffer)
  else { return nil }
  return (controller, control, packet, function)
}

private func configure(_ function: inout UsbCdcAcmFunction<ModelUsbController>, _ controller: ModelUsbController) {
  if controller.address == 0 {
    controller.setups.append(setup(0, 5, value: 37))
    function.poll()
  }
  controller.setups.append(setup(0, 9, value: 1))
  function.poll()
}

private func pattern(_ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 41 &+ 17) }
}

private func receive<L: RecoveryLink>(_ link: inout L, _ count: Int) -> [UInt8]? {
  var bytes = [UInt8](repeating: 0, count: count)
  let got = bytes.withUnsafeMutableBytes { link.receive(into: $0) }
  return got ? bytes : nil
}

@Suite struct UsbLinkTests {
  @Test func enumerationDescribesOneAcmFunctionAndConfiguresItsEndpoints() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3

    controller.setups.append(setup(0x80, 6, value: 1 << 8, length: 18))
    function.poll()
    let device = try #require(controller.controlResponses.last)
    #expect(device.count == 18)
    #expect(device[0] == 18 && device[1] == 1)
    #expect(device[4] == 2, "the device is a communications-class device")
    #expect(device[7] == 64)
    #expect(device[17] == 1)
    #expect(Int(device[8]) | Int(device[9]) << 8 == 0x1209)
    #expect(Int(device[10]) | Int(device[11]) << 8 == 0x5452)

    controller.setups.append(setup(0x80, 6, value: 2 << 8, length: 9))
    function.poll()
    let header = try #require(controller.controlResponses.last)
    #expect(header.count == 9)
    #expect(header[1] == 2)
    #expect(header[4] == 2, "the configuration has communication and data interfaces")
    #expect(Int(header[2]) | Int(header[3]) << 8 == usbCdcAcmConfigurationDescriptorBytes)

    controller.setups.append(setup(0x80, 6, value: 2 << 8, length: 67))
    function.poll()
    let configuration = try #require(controller.controlResponses.last)
    #expect(configuration.count == usbCdcAcmConfigurationDescriptorBytes)
    #expect(configuration[9] == 9 && configuration[10] == 4)
    #expect(configuration[11] == 0 && configuration[14] == 2 && configuration[15] == 2)
    #expect(configuration[18] == 5 && configuration[19] == 0x24 && configuration[20] == 0)
    #expect(configuration[32] == 5 && configuration[33] == 0x24 && configuration[34] == 6)
    #expect(configuration[44] == 9 && configuration[46] == 1 && configuration[49] == 10)
    #expect(configuration[55] == 1 && configuration[56] == 2)
    #expect(configuration[62] == 0x81 && configuration[63] == 2)
    #expect(Int(configuration[57]) | Int(configuration[58]) << 8 == 64)
    #expect(Int(configuration[64]) | Int(configuration[65]) << 8 == 64)

    controller.setups.append(setup(0x80, 6, value: 2 << 8, length: 20))
    function.poll()
    let partial = try #require(controller.controlResponses.last)
    #expect(partial == Array(configuration[0..<20]))

    controller.setups.append(setup(0x80, 6, value: 3 << 8, length: 4))
    function.poll()
    let languages = try #require(controller.controlResponses.last)
    #expect(languages.count == 4 && languages[1] == 3)
    #expect(languages[2] == 0x09 && languages[3] == 0x04)

    // A real host then asks for text in one advertised language through
    // `wIndex`; that field is zero only for the language table itself.
    controller.setups.append(setup(0x80, 6, value: (3 << 8) | 1, index: 0x0409, length: 255))
    function.poll()
    let manufacturer = try #require(controller.controlResponses.last)
    #expect(manufacturer.count == Int(manufacturer[0]))
    #expect(manufacturer[1] == 3)
    #expect(Array(manufacturer[2...].filter { $0 != 0 }) == Array("Tarwin".utf8))

    controller.setups.append(setup(0x80, 6, value: (3 << 8) | 1, index: 0x0411, length: 255))
    function.poll()
    #expect(controller.stalls == 1)

    controller.setups.append(setup(0, 5, value: 37))
    function.poll()
    #expect(controller.address == 37)
    #expect(controller.controlStatuses == 1)

    configure(&function, controller)
    #expect(function.configured)
    #expect(controller.endpointsEnabled)
    #expect(controller.endpointConfiguration?.bulkOut == 1)
    #expect(controller.endpointConfiguration?.bulkIn == 0x81)
    #expect(controller.endpointConfiguration?.notification == 0x83)
    #expect(controller.endpointConfiguration?.bulkPacket == 64)
    #expect(controller.endpointConfiguration?.notificationPacket == usbCdcAcmNotificationPacketBytes)
  }

  @Test func configurationRequiresTheAddressedUsbStateAndAddressingStopsAtConfiguration() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3

    controller.setups.append(setup(0, 9, value: 1))
    function.poll()
    #expect(controller.stalls == 1)
    #expect(!function.configured)
    #expect(!controller.endpointsEnabled)

    controller.setups.append(setup(0, 5, value: 37))
    function.poll()
    #expect(controller.address == 37)
    controller.setups.append(setup(0, 9, value: 1))
    function.poll()
    #expect(function.configured)

    controller.setups.append(setup(0, 5, value: 42))
    function.poll()
    #expect(controller.stalls == 2)
    #expect(controller.address == 37)
  }

  @Test func resetRestoresTheDefaultUsbStateEvenWhenNoAttachEventPrecedesIt() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3

    controller.events.append(.reset)
    function.poll()
    controller.setups.append(setup(0, 9, value: 1))
    function.poll()
    #expect(controller.stalls == 1)
    #expect(!function.configured)
    #expect(!controller.endpointsEnabled)
  }

  @Test func disconnectionRetiresTheConfiguredEndpoints() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)
    #expect(controller.endpointsEnabled)

    controller.events.append(.disconnected)
    function.poll()
    #expect(!function.configured)
    #expect(function.failed)
    #expect(!controller.endpointsEnabled)
  }

  @Test func aRefusedEndpointConfigurationLeavesNoPartialEndpointsBehind() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3

    controller.setups.append(setup(0, 5, value: 37))
    function.poll()
    controller.refuseEndpointConfiguration = true
    controller.setups.append(setup(0, 9, value: 1))
    function.poll()
    #expect(controller.stalls == 1)
    #expect(!function.configured)
    #expect(!controller.endpointsEnabled)
  }

  @Test func configurationPublishesTheCurrentSerialStateOnceOnTheNotificationEndpoint() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3

    configure(&function, controller)
    #expect(function.serialState == 3)
    let notification = try #require(controller.interruptInPackets.first)
    #expect(notification == [0xa1, 0x20, 0, 0, 0, 0, 2, 0, 3, 0])
    #expect(controller.interruptInPackets.count == 1)

    function.poll()
    function.poll()
    #expect(controller.interruptInPackets.count == 1, "steady state is not a stream of duplicate notifications")
  }

  @Test func serialStateWaitsForTheInterruptEndpointRatherThanBeingDropped() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3

    controller.interruptReady = false
    configure(&function, controller)
    #expect(function.serialState == 3)
    #expect(controller.interruptInPackets.isEmpty)

    controller.interruptReady = true
    function.poll()
    #expect(controller.interruptInPackets.count == 1)
    let notification = try #require(controller.interruptInPackets.first)
    #expect(notification == [0xa1, 0x20, 0, 0, 0, 0, 2, 0, 3, 0])
  }

  @Test func aZeroLengthControlReadHasNoDataStage() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3

    controller.setups.append(setup(0x80, 6, value: 1 << 8, length: 0))
    function.poll()
    #expect(controller.controlResponses.isEmpty)
    #expect(controller.controlStatuses == 1)
    #expect(controller.stalls == 0)

    // The next ordinary descriptor read remains unaffected.
    controller.setups.append(setup(0x80, 6, value: 1 << 8, length: 18))
    function.poll()
    #expect(controller.controlResponses.last?.count == 18)
  }

  @Test func highSpeedAdvertisingAndOtherSpeedDescriptorUseTheirOwnPacketSizes() throws {
    let world = try #require(usbWorld(speed: .highSpeed))
    let controller = world.0
    var function = world.3

    controller.setups.append(setup(0x80, 6, value: 2 << 8, length: 67))
    function.poll()
    let high = try #require(controller.controlResponses.last)
    #expect(Int(high[57]) | Int(high[58]) << 8 == 512)
    #expect(Int(high[64]) | Int(high[65]) << 8 == 512)

    controller.setups.append(setup(0x80, 6, value: 7 << 8, length: 67))
    function.poll()
    let other = try #require(controller.controlResponses.last)
    #expect(other[1] == 7)
    #expect(Int(other[57]) | Int(other[58]) << 8 == 64)
    #expect(Int(other[64]) | Int(other[65]) << 8 == 64)

    controller.setups.append(setup(0x80, 6, value: 6 << 8, length: 10))
    function.poll()
    let qualifier = try #require(controller.controlResponses.last)
    #expect(qualifier.count == 10 && qualifier[1] == 6 && qualifier[8] == 1)

    let fullOnlyWorld = try #require(usbWorld(highSpeedCapable: false))
    let fullOnlyController = fullOnlyWorld.0
    var fullOnlyFunction = fullOnlyWorld.3
    fullOnlyController.setups.append(setup(0x80, 6, value: 6 << 8, length: 10))
    fullOnlyFunction.poll()
    #expect(fullOnlyController.controlResponses.isEmpty)
    #expect(fullOnlyController.stalls == 1)
  }

  @Test func identityRefusesReservedEndpointAddressBitsAndInEndpointNumberCollisions() {
    #expect(UsbCdcAcmIdentity(
      vendorID: 0x1209, productID: 0x5452, deviceRelease: 0x0100, speed: .fullSpeed,
      bulkOutEndpoint: 0x71) == nil)
    #expect(UsbCdcAcmIdentity(
      vendorID: 0x1209, productID: 0x5452, deviceRelease: 0x0100, speed: .fullSpeed,
      bulkInEndpoint: 0xf1) == nil)
    #expect(UsbCdcAcmIdentity(
      vendorID: 0x1209, productID: 0x5452, deviceRelease: 0x0100, speed: .fullSpeed,
      notificationEndpoint: 0xf3) == nil)
    #expect(UsbCdcAcmIdentity(
      vendorID: 0x1209, productID: 0x5452, deviceRelease: 0x0100, speed: .fullSpeed,
      notificationEndpoint: 0x81) == nil)
    // The same endpoint number in opposite directions is the normal USB bulk
    // pair; only the two IN functions must not share one number.
    #expect(UsbCdcAcmIdentity(
      vendorID: 0x1209, productID: 0x5452, deviceRelease: 0x0100, speed: .fullSpeed,
      bulkOutEndpoint: 1, bulkInEndpoint: 0x81, notificationEndpoint: 0x83) != nil)
  }

  @Test func lineCodingAndControlLineStateBehaveAsAcmControls() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)
    let statusesBefore = controller.controlStatuses

    controller.setups.append(setup(0x21, 0x20, length: 7))
    function.poll()
    #expect(controller.controlStatuses == statusesBefore, "the data stage has not completed")
    controller.controlOutPayloads.append([0x80, 0x25, 0, 0, 0, 0, 8])
    function.poll()
    #expect(controller.controlStatuses == statusesBefore + 1)
    #expect(function.lineCoding.bitsPerSecond == 9_600)
    #expect(function.lineCoding.dataBits == 8)

    controller.setups.append(setup(0xa1, 0x21, length: 7))
    function.poll()
    let coding = try #require(controller.controlResponses.last)
    #expect(coding == [0x80, 0x25, 0, 0, 0, 0, 8])

    controller.setups.append(setup(0x21, 0x22, value: 3))
    function.poll()
    #expect(function.controlLines == 3)
    controller.setups.append(setup(0x21, 0x23, value: 12))
    function.poll()
    #expect(controller.stalls == 0)
  }

  @Test func acmControlsAreNotOperationalBeforeConfiguration() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3

    controller.setups.append(setup(0x21, 0x22, value: 3))
    function.poll()
    #expect(controller.stalls == 1)
    #expect(function.controlLines == 0)
  }

  @Test func malformedControlDataAndUnknownRequestsStallWithoutChangingState() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)
    let original = function.lineCoding

    controller.setups.append(setup(0x21, 0x20, length: 7))
    function.poll()
    controller.controlOutPayloads.append([0x80, 0x25, 0, 0, 9, 0, 2])
    function.poll()
    #expect(controller.stalls == 1)
    #expect(function.lineCoding == original)

    controller.setups.append(setup(0x41, 0x99))
    function.poll()
    #expect(controller.stalls == 2)
    controller.setups.append(setup(0, 1, value: 1))
    function.poll()
    #expect(controller.stalls == 3)
    #expect(function.configured)
  }

  @Test func bulkOutPacketsBecomeOneOrderedByteStreamAcrossPacketBoundariesAndZeroLengthPackets() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)
    var link = UsbCdcRecoveryLink(function: function, wait: LimitedWait())

    let bytes = pattern(1000)
    // Every packet is within the full-speed endpoint maximum; the pattern
    // still crosses one-byte, maximum-size and zero-length boundaries.
    controller.outPackets = []
    var offset = 0
    var boundary = 0
    let boundarySizes = [1, 63, 0, 64, 1, 64]
    while offset < bytes.count {
      let size = boundarySizes[boundary % boundarySizes.count]
      boundary += 1
      if size == 0 {
        controller.outPackets.append([])
      } else {
        let end = min(bytes.count, offset + size)
        controller.outPackets.append(Array(bytes[offset..<end]))
        offset = end
      }
    }
    #expect(receive(&link, 600) == Array(bytes[0..<600]))
    #expect(receive(&link, 400) == Array(bytes[600...]))
    #expect(!link.function.failed)
  }

  @Test func consumedBulkPacketMemoryDoesNotRetainAFramedCredentialCopy() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    let packetMemory = world.2
    var function = world.3
    configure(&function, controller)
    var link = UsbCdcRecoveryLink(function: function, wait: LimitedWait())

    // A frame payload can be an erase credential. The program scrubs its
    // frame memory, but USB reception first copied the same bytes into this
    // packet scratch; the transport has to erase its own copy as bytes are
    // consumed, across a partial copy as well as at the packet's end.
    let secret: [UInt8] = [0xde, 0xad, 0xbe, 0xef, 0x42]
    controller.outPackets = [secret]
    #expect(receive(&link, 2) == Array(secret[0..<2]))
    #expect(packetMemory.buffer[0] == 0 && packetMemory.buffer[1] == 0)
    #expect(packetMemory.buffer[2] == secret[2])
    #expect(receive(&link, 3) == Array(secret[2...]))
    #expect(packetMemory.buffer[0] == 0 && packetMemory.buffer[4] == 0)
  }

  @Test func resetErasesUnconsumedBulkPacketMemory() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    let packetMemory = world.2
    var function = world.3
    configure(&function, controller)

    controller.outPackets = [[0x55, 0xaa, 0x01]]
    // Move the packet from controller storage into the function's pinned
    // packet memory without consuming it as a byte stream yet.
    #expect(function.takeBulkByte() == 0x55)
    controller.events.append(.reset)
    function.poll()
    #expect(packetMemory.buffer[0] == 0 && packetMemory.buffer[1] == 0)
    #expect(packetMemory.buffer[2] == 0)
  }

  @Test func bulkInNeverExceedsTheAdvertisedPacketAndPreservesByteOrder() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)
    var link = UsbCdcRecoveryLink(function: function, wait: LimitedWait())

    let bytes = pattern(1000)
    #expect(bytes.withUnsafeBytes { link.send($0) })
    #expect(!controller.inPackets.isEmpty)
    for packet in controller.inPackets.dropLast() {
      #expect(packet.count == 64)
    }
    #expect(controller.inPackets.last?.count == 1000 % 64)
    #expect(controller.inPackets.flatMap { $0 } == bytes)
    let drained = link.drain()
    #expect(drained)
  }

  @Test func anExactlyFullBulkWriteEndsInAZeroLengthPacketWithoutAStreamByte() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)
    var link = UsbCdcRecoveryLink(function: function, wait: LimitedWait())

    let bytes = pattern(128)
    #expect(bytes.withUnsafeBytes { link.send($0) })
    #expect(controller.inPackets.map(\.count) == [64, 64, 0])
    #expect(controller.inPackets.flatMap { $0 } == bytes)
  }

  @Test func highSpeedUsesLargerPacketsWithoutChangingTheByteStream() throws {
    let world = try #require(usbWorld(speed: .highSpeed))
    let controller = world.0
    var function = world.3
    configure(&function, controller)
    var link = UsbCdcRecoveryLink(function: function, wait: LimitedWait())
    let bytes = pattern(1500)
    #expect(bytes.withUnsafeBytes { link.send($0) })
    #expect(controller.inPackets.map(\.count) == [512, 512, 476])
    #expect(controller.inPackets.flatMap { $0 } == bytes)
  }

  @Test func anOversizedPacketIsWireDamageRatherThanTruncatedStreamBytes() throws {
    // The model lies like a broken controller: it has only the legal
    // 64-byte window, yet reports a 65-byte packet. The function, not only a
    // conveniently small scratch buffer, must refuse the impossible count:
    // truncating it would invent byte order the host never sent. Spare pinned
    // memory after the packet window stays unused and is not part of the
    // transport's erasure cost.
    let controller = ModelUsbController()
    let identity = try #require(UsbCdcAcmIdentity(
      vendorID: 0x1209, productID: 0x5452, deviceRelease: 0x0100,
      speed: .fullSpeed))
    let control = PinnedMemory(bytes: usbCdcAcmControlMemoryBytes)
    let packetMemory = PinnedMemory(bytes: 128)
    var function = try #require(UsbCdcAcmFunction(
      controller: controller, identity: identity, control: control.buffer,
      receivePacket: packetMemory.buffer))
    configure(&function, controller)
    var link = UsbCdcRecoveryLink(function: function, wait: LimitedWait())

    packetMemory.buffer[Int(UsbDeviceSpeed.fullSpeed.maximumBulkPacketBytes)] = 0x5a
    controller.lieOversizedPacket = true
    controller.outPackets = [Array(repeating: 0, count: 65)]
    #expect(receive(&link, 1) == nil)
    #expect(link.function.failed)
    #expect(controller.lastBulkOutWritableCount == Int(UsbDeviceSpeed.fullSpeed.maximumBulkPacketBytes))
    #expect(packetMemory.buffer[Int(UsbDeviceSpeed.fullSpeed.maximumBulkPacketBytes)] == 0x5a)
  }

  @Test func aNegativePacketCountIsControllerDamageRatherThanAStreamStall() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)

    controller.lieNegativePacket = true
    controller.outPackets = [[0x42]]
    #expect(function.takeBulkByte() == nil)
    #expect(function.failed)
  }

  @Test func anImpossibleControlDataCountStallsWithoutTouchingASliceOutsideTheStage() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)
    let stalls = controller.stalls

    controller.setups.append(setup(0x21, 0x20, length: 7))
    function.poll()
    world.1.buffer[7] = 0x5a
    controller.controlOutPayloads = [[0, 0, 0, 0, 8, 0, 0]]
    controller.controlOutCountOverride = -1
    function.poll()
    #expect(controller.stalls == stalls + 1)
    #expect(controller.lastControlWritableCount == 7)
    #expect(world.1.buffer[7] == 0x5a)
    #expect(!function.failed)

    controller.controlOutPayloads = [[0, 0, 0, 0, 8, 0, 0]]
    controller.controlOutCountOverride = 8
    controller.setups.append(setup(0x21, 0x20, length: 7))
    function.poll()
    function.poll()
    #expect(controller.stalls == stalls + 2)
    #expect(!function.failed)
  }

  @Test func bulkWireDamageErasesEvenPartiallyWrittenPacketMemory() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    let packetMemory = world.2
    var function = world.3
    configure(&function, controller)
    var link = UsbCdcRecoveryLink(function: function, wait: LimitedWait())

    controller.writeThenBulkError = true
    #expect(receive(&link, 1) == nil)
    #expect(link.function.failed)
    #expect(packetMemory.buffer[0] == 0)
    #expect(packetMemory.buffer[packetMemory.buffer.count - 1] == 0)
  }


  @Test func endpointHaltIsRealStandardFeatureStateVisibleInEndpointStatus() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)
    let statuses = controller.controlStatuses

    controller.setups.append(setup(0x82, 0, index: 1, length: 2))
    function.poll()
    #expect(controller.controlResponses.last == [0, 0])

    controller.setups.append(setup(0x02, 3, index: 1))
    function.poll()
    #expect(controller.haltTransitions.last?.0 == 1)
    #expect(controller.haltTransitions.last?.1 == true)
    #expect(controller.controlStatuses == statuses + 1)
    #expect(controller.endpointHalted(1))

    controller.setups.append(setup(0x82, 0, index: 1, length: 2))
    function.poll()
    #expect(controller.controlResponses.last == [1, 0])

    controller.setups.append(setup(0x02, 1, index: 1))
    function.poll()
    #expect(controller.haltTransitions.last?.0 == 1)
    #expect(controller.haltTransitions.last?.1 == false)
    #expect(!controller.endpointHalted(1))
    controller.setups.append(setup(0x82, 0, index: 1, length: 2))
    function.poll()
    #expect(controller.controlResponses.last == [0, 0])
  }

  @Test func unsupportedOrFailedEndpointFeatureTransitionsStallWithoutFalseSuccess() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)
    let statuses = controller.controlStatuses

    controller.setups.append(setup(0x02, 3, index: 1))
    function.poll()
    #expect(controller.endpointHalted(1))
    let stalls = controller.stalls

    // A device feature selector at the endpoint recipient is not endpoint
    // halt, an interface recipient cannot name endpoint state, and a status
    // stage failure means the host is never told an untrue transition ran.
    controller.setups.append(setup(0x02, 3, value: 1, index: 1))
    controller.setups.append(setup(0x01, 1, index: 0))
    controller.setups.append(setup(0x02, 1, index: 0x0101))
    // Control polling is bounded to one host-controlled setup request per
    // poll; three queued refusals therefore take exactly three polls.
    function.poll()
    function.poll()
    function.poll()
    #expect(controller.stalls == stalls + 3)
    #expect(controller.endpointHalted(1))

    controller.refuseHaltTransitions = true
    controller.setups.append(setup(0x02, 1, index: 1))
    function.poll()
    #expect(controller.stalls == stalls + 4)
    #expect(controller.endpointHalted(1))
    #expect(controller.controlStatuses == statuses + 1)
  }

  @Test func controlLineStateReservedBitsAreNotAccepted() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)

    controller.setups.append(setup(0x21, 0x22, value: 3))
    function.poll()
    #expect(function.controlLines == 3)
    let statuses = controller.controlStatuses

    controller.setups.append(setup(0x21, 0x22, value: 4))
    function.poll()
    #expect(controller.stalls == 1)
    #expect(function.controlLines == 3)
    controller.setups.append(setup(0x21, 0x22, value: 0x8003))
    function.poll()
    #expect(controller.stalls == 2)
    #expect(function.controlLines == 3)
    #expect(controller.controlStatuses == statuses)
  }

  @Test func deconfigurationAndReconfigurationEndAnEstablishedByteStream() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3

    // Deconfiguring a never-configured function is a legal no-op: no stream
    // existed, so there is nothing to fail.
    controller.setups.append(setup(0, 9, value: 0))
    function.poll()
    #expect(!function.failed)

    configure(&function, controller)
    controller.setups.append(setup(0, 9, value: 0))
    function.poll()
    #expect(function.failed)
    #expect(!function.operational)

    configure(&function, controller)
    #expect(function.configured)
    #expect(!function.operational, "a reconfigured endpoint pair does not resurrect the lost stream")
    var link = UsbCdcRecoveryLink(function: function, wait: LimitedWait())
    controller.outPackets = [[1]]
    #expect(receive(&link, 1) == nil)

    let again = try #require(usbWorld())
    let secondController = again.0
    var second = again.3
    configure(&second, secondController)
    secondController.setups.append(setup(0, 9, value: 1))
    second.poll()
    #expect(second.failed, "a repeated valid configuration retires endpoints and loses stream bytes")
    #expect(!second.operational)
  }

  @Test func aHostCannotMakeOnePollDrainAnUnboundedSetupQueue() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3

    // Enumeration traffic remains one control operation per poll even when
    // the controller has more host requests ready. The queue still drains at
    // one request per bounded poll rather than letting host-controlled input
    // determine the cost of one recovery-link step.
    for _ in 0..<32 {
      controller.setups.append(setup(0x80, 6, value: 1 << 8, length: 18))
    }
    function.poll()
    #expect(controller.setups.count == 31)
    #expect(controller.controlResponses.count == 1)
    function.poll()
    #expect(controller.setups.count == 30)
    #expect(controller.controlResponses.count == 2)
  }

  @Test func silentOrBusyEndpointsEndTheWaitAndResetAfterConfigurationFailsTheStream() throws {
    let world = try #require(usbWorld())
    let controller = world.0
    var function = world.3
    configure(&function, controller)
    var wait = LimitedWait()
    var link = UsbCdcRecoveryLink(function: function, wait: wait)
    #expect(receive(&link, 1) == nil)

    controller.inReady = false
    let one = [UInt8(1)]
    #expect(!one.withUnsafeBytes { link.send($0) })
    controller.inReady = true

    controller.events.append(.reset)
    #expect(receive(&link, 1) == nil)
    #expect(link.function.failed)
    wait = link.wait
    #expect(wait.polls > 0)
  }
}

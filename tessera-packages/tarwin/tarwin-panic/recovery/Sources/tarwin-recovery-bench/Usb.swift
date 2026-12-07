// What the USB CDC ACM recovery link costs per byte moved. The controller
// model copies packets the way the device-controller contract requires and
// counts one endpoint transaction plus one byte copy for each byte moved;
// the benchmark proves the packet-to-stream conversion stays linear at
// sixteen times the transfer size on both advertised USB speeds.

import TarwinPanicRecovery

private final class ReadyUsbController: UsbDeviceController {
  var setups: [UsbSetupPacket] = []
  var endpointsEnabled = false
  var haltedEndpoints: Set<UInt8> = []
  var next: UInt8 = 0
  var sum: UInt64 = 0
  var accesses = 0
  var inPackets = 0
  var outPackets = 0

  func pollBus() -> UsbDeviceBusEvent { .none }
  func takeSetup() -> UsbSetupPacket? { setups.isEmpty ? nil : setups.removeFirst() }
  func controlSend(_ bytes: UnsafeRawBufferPointer) -> Bool { true }
  func receiveControlData(into bytes: UnsafeMutableRawBufferPointer) -> UsbControlReception { .nothing }
  func controlStatus() -> Bool { true }
  func controlStall() {}
  func setAddress(_ address: UInt8) {}
  func configureEndpoints(
    bulkOut: UInt8, bulkIn: UInt8, notification: UInt8,
    bulkMaxPacketBytes: UInt16, notificationMaxPacketBytes: UInt16
  ) -> Bool {
    endpointsEnabled = true
    return true
  }
  func interruptInReady() -> Bool { true }
  func sendInterruptIn(_ bytes: UnsafeRawBufferPointer) -> Bool { endpointsEnabled }
  func disableEndpoints() {
    endpointsEnabled = false
    haltedEndpoints.removeAll()
  }
  func endpointHalted(_ endpoint: UInt8) -> Bool {
    endpointsEnabled && haltedEndpoints.contains(endpoint)
  }
  func setEndpointHalt(_ endpoint: UInt8, halted: Bool) -> Bool {
    guard endpointsEnabled else { return false }
    if halted { haltedEndpoints.insert(endpoint) } else { haltedEndpoints.remove(endpoint) }
    return true
  }
  func bulkInReady() -> Bool { true }

  func sendBulkIn(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard endpointsEnabled else { return false }
    accesses += 1
    inPackets += 1
    for index in 0..<bytes.count {
      accesses += 1
      sum &+= UInt64(unsafe bytes[index])
    }
    return true
  }

  func receiveBulkOut(into bytes: UnsafeMutableRawBufferPointer) -> UsbBulkOutReception {
    guard endpointsEnabled else { return .nothing }
    accesses += 1
    outPackets += 1
    for index in 0..<bytes.count {
      accesses += 1
      next &+= 1
      unsafe bytes[index] = next
    }
    return .packet(bytes.count)
  }
}

private struct UsbCost {
  var receivePerByte: Double
  var sendPerByte: Double
  var receiveRate: Double
  var sendRate: Double
  var receivePackets: Int
  var sendPackets: Int
}

private func usbMegabytesPerSecond(_ bytes: Int, _ elapsed: Duration) -> Double {
  let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
  return Double(bytes) / Double(1 << 20) / seconds
}

private func measureUsb(speed: UsbDeviceSpeed, bytes: Int) -> UsbCost {
  let controller = ReadyUsbController()
  guard let identity = UsbCdcAcmIdentity(
    vendorID: 0x1209, productID: 0x5452, deviceRelease: 0x0100, speed: speed)
  else { fail("no USB identity") }
  let control = UnsafeMutableRawBufferPointer.allocate(
    byteCount: usbCdcAcmControlMemoryBytes, alignment: 8)
  defer { control.deallocate() }
  let packet = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(speed.maximumBulkPacketBytes), alignment: 8)
  defer { packet.deallocate() }
  guard var function = UsbCdcAcmFunction(
    controller: controller, identity: identity, control: control, receivePacket: packet)
  else { fail("no USB function") }
  controller.setups.append(
    UsbSetupPacket(requestType: 0, request: 5, value: 37, index: 0, length: 0))
  function.poll()
  controller.setups.append(
    UsbSetupPacket(requestType: 0, request: 9, value: 1, index: 0, length: 0))
  function.poll()
  guard function.operational else { fail("the USB function did not configure") }
  var link = UsbCdcRecoveryLink(function: function, wait: SerialWaitForever())
  let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
  defer { buffer.deallocate() }
  let clock = ContinuousClock()

  var before = controller.accesses
  var start = clock.now
  guard link.receive(into: buffer) else { fail("the USB link lost a ready function") }
  let receiveTime = clock.now - start
  let received = controller.accesses - before
  for index in stride(from: 0, to: bytes, by: 4093)
  where buffer[index] != UInt8(truncatingIfNeeded: index + 1) {
    fail("the USB link delivered byte \(index) wrongly")
  }
  let receivePackets = controller.outPackets
  var expectedSum: UInt64 = 0
  for index in 0..<bytes { expectedSum &+= UInt64(buffer[index]) }

  before = controller.accesses
  start = clock.now
  guard link.send(UnsafeRawBufferPointer(buffer)), link.drain() else {
    fail("the USB link could not send on a ready function")
  }
  let sendTime = clock.now - start
  let sent = controller.accesses - before
  let sendPackets = controller.inPackets
  // The bytes sent are exactly the bytes the receive half put in the buffer:
  // the controller's checksum of what it accepted is the checksum of that buffer.
  guard controller.sum == expectedSum else { fail("the USB byte stream changed bytes") }
  return UsbCost(
    receivePerByte: Double(received) / Double(bytes),
    sendPerByte: Double(sent) / Double(bytes),
    receiveRate: usbMegabytesPerSecond(bytes, receiveTime),
    sendRate: usbMegabytesPerSecond(bytes, sendTime),
    receivePackets: receivePackets, sendPackets: sendPackets)
}

func runUsb() {
  let sizes = [1 << 20, 16 << 20]
  for speed in [UsbDeviceSpeed.fullSpeed, .highSpeed] {
    var costs: [UsbCost] = []
    for bytes in sizes { costs.append(measureUsb(speed: speed, bytes: bytes)) }
    for (bytes, cost) in zip(sizes, costs) {
      print(
        "USB CDC ACM link, \(speed == .fullSpeed ? "full" : "high") speed, "
          + "\(bytes >> 20) MiB each way: \(cost.receivePerByte) accesses per byte received "
          + "in \(cost.receivePackets) packets (\(Int(cost.receiveRate)) MiB/s), "
          + "\(cost.sendPerByte) per byte sent in \(cost.sendPackets) packets "
          + "(\(Int(cost.sendRate)) MiB/s)")
    }
    guard costs[1].receivePerByte <= costs[0].receivePerByte * 1.5,
      costs[1].sendPerByte <= costs[0].sendPerByte * 1.5
    else { fail("the USB link's cost per byte grew with the transfer") }
  }
}

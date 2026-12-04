import HIDInput
import HIDSensors
import TarwinDeviceKit
import TarwinIPC
import UsbHost

// HID over USB (Device Class Definition for HID 1.11, section 7): the
// `HIDTransport` of one USB interface of class 3, and the pump that moves its
// interrupt-IN reports to the Input ring with the controller's frame counter
// as the timestamp. An interface whose report descriptor is a sensor hub's
// (the Sensors usage page) is served by `UsbHIDSensorDriver` instead, which
// moves its reports to the sensor service's ring as samples.

/// What the configuration descriptor says about one HID interface.
public struct UsbHIDInterface: Equatable, Sendable {
  public let number: UInt8
  public let hasBootProtocol: Bool
  public let reportDescriptorLength: Int
  public let input: UsbEndpointDescription
  public let output: UsbEndpointDescription?

  /// Finds interface `number`'s HID class descriptor in the raw
  /// configuration bytes. Nil when the interface is not a usable HID
  /// interface: not class 3, no interrupt-IN endpoint, or no well-formed
  /// HID descriptor naming exactly one report descriptor.
  public init?(configuration: UsbConfigurationDescription, bytes: [UInt8], number: UInt8) {
    guard
      let interface = configuration.interfaces.first(where: {
        $0.number == number && $0.alternateSetting == 0
      }), interface.interfaceClass == 3,
      let input = interface.endpoints.first(where: { $0.isInput && $0.transferType == .interrupt })
    else { return nil }
    var offset = 0
    var inside = false
    var length: Int?
    while offset + 2 <= bytes.count {
      let size = Int(bytes[offset])
      guard size >= 2, offset + size <= bytes.count else { return nil }
      switch bytes[offset + 1] {
      case 4:
        guard size >= 9 else { return nil }
        inside = bytes[offset + 2] == number && bytes[offset + 3] == 0
      case 0x21 where inside:
        guard size >= 9, length == nil, Int(bytes[offset + 5]) >= 1,
          size >= 6 + 3 * Int(bytes[offset + 5])
        else { return nil }
        for entry in 0..<Int(bytes[offset + 5]) {
          let at = offset + 6 + 3 * entry
          guard bytes[at] == 0x22 else { continue }
          guard length == nil else { return nil }
          length = Int(bytes[at + 1]) | Int(bytes[at + 2]) << 8
        }
      default: break
      }
      offset += size
    }
    guard let length else { return nil }
    self.number = number
    hasBootProtocol = interface.interfaceSubclass == 1
    reportDescriptorLength = length
    self.input = input
    output = interface.endpoints.first { !$0.isInput && $0.transferType == .interrupt }
  }
}

public struct UsbHIDTransport: HIDTransport {
  public let controller: XHCIController
  public let slot: UInt8
  public let interface: UsbHIDInterface
  public let vendor: UInt16
  public let product: UInt16
  public var reportDescriptorLength: Int { interface.reportDescriptorLength }

  public init(controller: XHCIController, device: UsbDeviceInfo, interface: UsbHIDInterface) {
    self.controller = controller
    slot = device.slot
    self.interface = interface
    vendor = device.descriptor.vendor
    product = device.descriptor.product
  }

  private func request(_ setup: UsbSetup, _ data: UsbTransferData) -> Result<[UInt8], DriverError> {
    switch controller.control(slot: slot, setup, data) {
    case .failure(let error): return .failure(error)
    case .success(let done):
      switch done.status {
      case .completed: return .success(done.data)
      case .deviceRemoved: return .failure(.deviceRemoved)
      case .timedOut: return .failure(.deviceNotResponding)
      case .stalled: return .failure(.unsupported("device does not support the request"))
      default: return .failure(.hardware(UInt32(setup.request), "HID request failed"))
      }
    }
  }
  private func type(_ kind: HIDReportKind) -> UInt16 {
    switch kind {
    case .input: return 1
    case .output: return 2
    case .feature: return 3
    }
  }

  public mutating func readReportDescriptor() -> Result<[UInt8], DriverError> {
    request(
      UsbSetup(requestType: 0x81, request: 6, value: 0x2200, index: UInt16(interface.number)),
      .input(length: interface.reportDescriptorLength))
  }
  public mutating func getReport(_ kind: HIDReportKind, reportID: UInt8, length: Int)
    -> Result<[UInt8], DriverError>
  {
    request(
      UsbSetup(
        requestType: 0xa1, request: 1, value: type(kind) << 8 | UInt16(reportID),
        index: UInt16(interface.number)), .input(length: length))
  }
  public mutating func setReport(_ kind: HIDReportKind, reportID: UInt8, _ bytes: [UInt8])
    -> Result<Void, DriverError>
  {
    if kind == .output, let pipe = interface.output {
      switch controller.transfer(slot: slot, endpoint: pipe.address, .output(bytes)) {
      case .failure(let error): return .failure(error)
      case .success(let done):
        return done.status == .completed
          ? .success(()) : .failure(.hardware(0, "output report was not accepted"))
      }
    }
    return request(
      UsbSetup(
        requestType: 0x21, request: 9, value: type(kind) << 8 | UInt16(reportID),
        index: UInt16(interface.number)), .output(bytes)
    ).map { _ in }
  }
  public mutating func setIdleIndefinite() -> Result<Void, DriverError> {
    request(
      UsbSetup(requestType: 0x21, request: 0x0a, value: 0, index: UInt16(interface.number)),
      .output([])
    ).map { _ in }
  }
  public mutating func selectReportProtocol() -> Result<Void, DriverError> {
    guard interface.hasBootProtocol else {
      return .failure(.unsupported("interface has no boot protocol"))
    }
    return request(
      UsbSetup(requestType: 0x21, request: 0x0b, value: 1, index: UInt16(interface.number)),
      .output([])
    ).map { _ in }
  }
}

/// The interrupt-IN endpoint of a HID interface: one transfer is always
/// waiting on it for the next report.
struct UsbHIDPipe {
  let controller: XHCIController
  let slot: UInt8
  let endpoint: UInt8
  let reportBytes: Int
  let tag: UInt64

  /// Starts listening. Asks for the largest input report of `descriptor`,
  /// rounded up to whole packets so a device that pads never babbles.
  init(
    controller: XHCIController, device info: UsbDeviceInfo, interface: UsbHIDInterface,
    descriptor: HIDReportDescriptor, tag: UInt64
  ) throws(DriverError) {
    let largest = descriptor.reports.filter { $0.kind == .input }.map(\.byteLength).max() ?? 0
    let packet = max(1, Int(interface.input.maxPacketBytes))
    let wanted = largest + (descriptor.usesReportIDs ? 1 : 0)
    self.controller = controller
    slot = info.slot
    endpoint = interface.input.address
    self.tag = tag
    reportBytes = max(packet, (wanted + packet - 1) / packet * packet)
    try listen().get()
  }

  func listen() -> Result<Void, DriverError> {
    controller.submit(slot: slot, endpoint: endpoint, .input(length: reportBytes), tag: tag)
  }

  /// Handles one completion carrying this pipe's tag and asks for the next
  /// report. `deliver` gets a report that arrived and says whether the
  /// service at the other end of the ring should be signalled.
  func completed(_ completion: UsbCompletion, deliver: (_ report: [UInt8]) -> Bool)
    -> Result<Bool, DriverError>
  {
    var notify = false
    switch completion.status {
    case .completed: if !completion.data.isEmpty { notify = deliver(completion.data) }
    case .deviceRemoved: return .failure(.deviceRemoved)
    case .cancelled: return .success(false)
    case .stalled, .transactionError, .babble, .controller, .timedOut, .missed:
      if case .failure(let error) = controller.clearHalt(slot: slot, endpoint: endpoint) {
        return .failure(error)
      }
    }
    if case .failure(let error) = listen() { return .failure(error) }
    return .success(notify)
  }
}

/// One USB HID interface bound to an Input ring.
public struct UsbHIDDriver: ~Copyable {
  public var device: HIDInputDevice<UsbHIDTransport>
  private let pipe: UsbHIDPipe
  /// The interrupt-IN endpoint the reports come from.
  public var endpoint: UInt8 { pipe.endpoint }
  /// Tag of this driver's interrupt-IN transfers, chosen by the owner so it
  /// can route completions.
  public var tag: UInt64 { pipe.tag }

  public init(
    controller: XHCIController, device info: UsbDeviceInfo, interface: UsbHIDInterface,
    writer: consuming InputReportWriter, tag: UInt64
  ) throws(DriverError) {
    var transport = UsbHIDTransport(controller: controller, device: info, interface: interface)
    let bytes = try HIDInputDevice<UsbHIDTransport>.readDescriptor(&transport)
    try self.init(
      controller: controller, device: info, interface: interface, reportDescriptor: bytes,
      writer: writer, tag: tag)
  }

  /// For an owner that has read the report descriptor already, to find out
  /// what the interface is.
  public init(
    controller: XHCIController, device info: UsbDeviceInfo, interface: UsbHIDInterface,
    reportDescriptor: [UInt8], writer: consuming InputReportWriter, tag: UInt64
  ) throws(DriverError) {
    let built = try HIDInputDevice(
      transport: UsbHIDTransport(controller: controller, device: info, interface: interface),
      descriptorBytes: reportDescriptor, writer: writer)
    pipe = try UsbHIDPipe(
      controller: controller, device: info, interface: interface, descriptor: built.descriptor,
      tag: tag)
    device = built
  }

  /// Asks for reports again after the device was suspended and resumed:
  /// suspending cancelled the transfer that was waiting.
  public mutating func resumed() -> Result<Void, DriverError> { pipe.listen() }

  /// Handles one completion carrying this driver's tag: delivers the report
  /// and asks for the next. `timestampNanoseconds` is the monotonic time at
  /// which the interrupt handler observed the completion; the Input ring's
  /// records are on that clock, not on the controller's frame counter.
  /// Returns whether the input service should be signalled; `deviceRemoved`
  /// when the device is gone.
  public mutating func completed(
    _ completion: UsbCompletion, timestampNanoseconds: UInt64
  ) -> Result<Bool, DriverError> {
    var notify = false
    return pipe.completed(completion) { report in
      if case .success(let signal) = device.received(
        report, timestampNanoseconds: timestampNanoseconds)
      {
        notify = signal
      }
      return notify
    }
  }
}

/// One USB HID interface that is a sensor hub, bound to a ring to the
/// sensor service (DeviceKit.md 13.3).
public struct UsbHIDSensorDriver: ~Copyable {
  public var hub: HIDSensorHub<UsbHIDTransport>
  private let pipe: UsbHIDPipe
  public var endpoint: UInt8 { pipe.endpoint }
  public var tag: UInt64 { pipe.tag }

  /// Brings the hub up from a report descriptor already read: every sensor
  /// is switched off until the sensor service asks for it.
  public init(
    controller: XHCIController, device info: UsbDeviceInfo, interface: UsbHIDInterface,
    reportDescriptor: [UInt8], writer: consuming SensorSampleWriter, tag: UInt64
  ) throws(DriverError) {
    let built = try HIDSensorHub(
      transport: UsbHIDTransport(controller: controller, device: info, interface: interface),
      descriptorBytes: reportDescriptor, writer: writer)
    pipe = try UsbHIDPipe(
      controller: controller, device: info, interface: interface, descriptor: built.descriptor,
      tag: tag)
    hub = built
  }

  /// Asks for reports again after the device was suspended and resumed.
  public mutating func resumed() -> Result<Void, DriverError> { pipe.listen() }

  /// Handles one completion carrying this driver's tag: one report is one
  /// sample. `timestampNanoseconds` is the monotonic time at which the
  /// interrupt handler observed the completion; the sensor ring's records are
  /// on that clock, not on the controller's frame counter. Returns whether
  /// the sensor service should be signalled. A report that is no sample of a
  /// sensor that was asked for is counted by the hub and left out.
  public mutating func completed(
    _ completion: UsbCompletion, timestampNanoseconds: UInt64
  ) -> Result<Bool, DriverError> {
    return pipe.completed(completion) { report in
      if case .success(let signal) = hub.received(
        report, timestampNanoseconds: timestampNanoseconds)
      {
        return signal
      }
      return false
    }
  }
}

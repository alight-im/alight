import TarwinDeviceKit
import TarwinIPC

// The bus-independent HID driver. A bus binding (USB, I2C, a translating
// driver for non-HID hardware) supplies a `HIDTransport`; this type owns
// everything above it: fetching and validating the report descriptor,
// publishing the node's `hid.*` properties, checking every report against
// the descriptor before it reaches the input service, and sending output
// reports.

/// What a bus binding provides. Calls are synchronous requests on the
/// device's control path; input reports arrive through `HIDInputDevice
/// .received`, called by the binding from its interrupt path.
public protocol HIDTransport {
  /// Identity as the bus reports it.
  var vendor: UInt16 { get }
  var product: UInt16 { get }
  /// The report descriptor's length as the bus's HID descriptor declares it.
  var reportDescriptorLength: Int { get }
  mutating func readReportDescriptor() -> Result<[UInt8], DriverError>
  /// GET_REPORT: the current contents of one report, with its ID prefix when
  /// the device uses report IDs.
  mutating func getReport(_ kind: HIDReportKind, reportID: UInt8, length: Int)
    -> Result<[UInt8], DriverError>
  /// SET_REPORT, or the output pipe when the bus has one.
  mutating func setReport(_ kind: HIDReportKind, reportID: UInt8, _ bytes: [UInt8])
    -> Result<Void, DriverError>
  /// Asks the device to report only on change (SET_IDLE with duration 0).
  /// Buses without the notion succeed without doing anything.
  mutating func setIdleIndefinite() -> Result<Void, DriverError>
  /// Selects the report protocol on devices that also speak a boot protocol.
  mutating func selectReportProtocol() -> Result<Void, DriverError>
}

/// Why a received report did not reach the input service.
public enum InputRefusal: Error, Equatable, Sendable {
  case malformed(HIDReportError)
  case dropped
  case ringFailed
}

public struct HIDInputDevice<Transport: HIDTransport>: ~Copyable {
  public private(set) var transport: Transport
  public let descriptor: HIDReportDescriptor
  /// The descriptor exactly as the device sent it, for the input service.
  public let descriptorBytes: [UInt8]
  private var writer: InputReportWriter
  /// Whether a touchpad or touch screen reports as what it is.
  public private(set) var nativeMode: HIDNativeMode = .notNeeded
  /// The feature controls that select it, found once from the descriptor.
  private let modeControls: [HIDModeControl]

  /// Reads the report descriptor the way every HID binding has to: at the
  /// size the bus declared, refused when it is another size.
  public static func readDescriptor(_ transport: inout Transport) throws(DriverError) -> [UInt8] {
    let declared = transport.reportDescriptorLength
    guard declared > 0, declared <= HIDLimits.descriptorBytes else {
      throw .unsupported("report descriptor size is outside what the driver accepts")
    }
    let bytes = try transport.readReportDescriptor().get()
    guard bytes.count == declared else {
      throw .hardware(0, "device returned a report descriptor of a different size than declared")
    }
    return bytes
  }

  /// Brings the device up. Fails closed: a device whose descriptor cannot be
  /// read whole or does not parse is not published at all.
  public init(
    transport: consuming Transport, writer: consuming InputReportWriter
  ) throws(DriverError) {
    var transport = transport
    let bytes = try Self.readDescriptor(&transport)
    try self.init(transport: transport, descriptorBytes: bytes, writer: writer)
  }

  /// Brings the device up with a report descriptor the binding has already
  /// read with `readDescriptor` (to find out what kind of HID device it
  /// has: a sensor hub is not an input device).
  public init(
    transport: consuming Transport, descriptorBytes bytes: [UInt8],
    writer: consuming InputReportWriter
  ) throws(DriverError) {
    var transport = transport
    let descriptor: HIDReportDescriptor
    do {
      descriptor = try HIDReportDescriptor(bytes: bytes)
    } catch {
      throw .unsupported("report descriptor is not valid HID")
    }
    // Report protocol first, so reports match the descriptor; a device with
    // no boot protocol may stall the request, which changes nothing.
    switch transport.selectReportProtocol() {
    case .success, .failure(.unsupported): break
    case .failure(.deviceRemoved): throw .deviceRemoved
    case .failure: break
    }
    switch transport.setIdleIndefinite() {
    case .failure(.deviceRemoved): throw .deviceRemoved
    default: break  // SET_IDLE is optional for every device but boot keyboards.
    }
    let controls = descriptor.nativeModeControls
    nativeMode = try Self.selectNativeMode(&transport, descriptor, controls).get()
    modeControls = controls
    self.transport = transport
    self.descriptor = descriptor
    self.descriptorBytes = bytes
    self.writer = writer
  }

  /// Asks a precision touchpad or multi-touch screen to report contacts
  /// instead of imitating a mouse. Done at bring-up; a bus binding calls it
  /// again when the device may have lost the setting (a reset, or power
  /// removed during sleep). Each feature report is read, changed only in the
  /// controls the driver owns, and written back. Fails only when the device
  /// is gone: one that refuses keeps working as the mouse it also declares.
  public mutating func selectNativeMode() -> Result<Void, DriverError> {
    switch Self.selectNativeMode(&transport, descriptor, modeControls) {
    case .success(let mode):
      nativeMode = mode
      return .success(())
    case .failure(let error): return .failure(error)
    }
  }

  private static func selectNativeMode(
    _ transport: inout Transport, _ descriptor: borrowing HIDReportDescriptor,
    _ controls: [HIDModeControl]
  ) -> Result<HIDNativeMode, DriverError> {
    let hasMode = controls.contains { $0.usage == HIDDigitizerUsage.inputMode }
    var selected = hasMode
    var index = 0
    while index < controls.count {
      let reportID = controls[index].reportID
      var end = index
      while end < controls.count, controls[end].reportID == reportID { end += 1 }
      defer { index = end }
      let ownsMode = controls[index..<end].contains { $0.usage == HIDDigitizerUsage.inputMode }
      var builder: HIDReportBuilder?
      switch read(.feature, reportID: reportID, &transport, descriptor) {
      case .success(let current):
        builder = HIDReportBuilder(modifying: current, kind: .feature, descriptor: descriptor)
      case .failure(.deviceRemoved): return .failure(.deviceRemoved)
      case .failure:
        // Write-only on some devices: start from a report of zeroes.
        builder = HIDReportBuilder(.feature, reportID: reportID, descriptor: descriptor)
      }
      guard var report = builder else {
        if ownsMode { selected = false }
        continue
      }
      for control in controls[index..<end] {
        if (try? report.set(control.usage, to: control.value, descriptor: descriptor)) == nil,
          control.usage == HIDDigitizerUsage.inputMode
        {
          selected = false
        }
      }
      switch transport.setReport(.feature, reportID: reportID, report.bytes) {
      case .success: break
      case .failure(.deviceRemoved): return .failure(.deviceRemoved)
      case .failure: if ownsMode { selected = false }
      }
    }
    return .success(!hasMode ? .notNeeded : selected ? .selected : .refused)
  }

  /// The properties the device's node carries (DeviceKit.md Appendix A.3).
  public var nodeProperties: [(key: String, value: PropertyValue)] {
    let application = descriptor.primaryApplication
    return [
      ("hid.usagePage", .u64(UInt64(application.page))),
      ("hid.usage", .u64(UInt64(application.id))),
      ("hid.vendor", .u64(UInt64(transport.vendor))),
      ("hid.product", .u64(UInt64(transport.product))),
    ]
  }

  /// An input report arrived. It is checked against the descriptor and, when
  /// sound, passed to the input service unchanged with `timestamp`.
  public mutating func received(
    _ bytes: borrowing [UInt8], timestampNanoseconds: UInt64
  ) -> Result<Bool, InputRefusal> {
    if case .failure(let error) = descriptor.check(bytes, kind: .input) {
      return .failure(.malformed(error))
    }
    switch writer.deliver(bytes, kind: .input, timestampNanoseconds: timestampNanoseconds) {
    case .delivered(let notifyPeer): return .success(notifyPeer)
    case .dropped: return .failure(.dropped)
    case .failed: return .failure(.ringFailed)
    }
  }

  /// Sends an output report (keyboard lights, rumble, pen haptics). The
  /// report must be one the descriptor declares, at its declared size: the
  /// input service's bytes are not trusted to be well-formed either.
  public mutating func send(_ bytes: [UInt8], kind: HIDReportKind = .output)
    -> Result<Void, DriverError>
  {
    guard kind != .input else { return .failure(.invalidRequest("input reports are not sent")) }
    guard let first = bytes.first else { return .failure(.invalidRequest("empty report")) }
    let id = descriptor.usesReportIDs ? first : 0
    guard let shape = descriptor.shape(kind, reportID: id),
      bytes.count == shape.byteLength + (descriptor.usesReportIDs ? 1 : 0)
    else { return .failure(.invalidRequest("report is not one the device declares")) }
    return transport.setReport(kind, reportID: id, bytes)
  }

  /// Reads a feature or input report on request, checked like a received one.
  public mutating func read(_ kind: HIDReportKind, reportID: UInt8) -> Result<[UInt8], DriverError>
  {
    Self.read(kind, reportID: reportID, &transport, descriptor)
  }

  private static func read(
    _ kind: HIDReportKind, reportID: UInt8, _ transport: inout Transport,
    _ descriptor: borrowing HIDReportDescriptor
  ) -> Result<[UInt8], DriverError> {
    guard let shape = descriptor.shape(kind, reportID: reportID) else {
      return .failure(.invalidRequest("report is not one the device declares"))
    }
    let length = shape.byteLength + (descriptor.usesReportIDs ? 1 : 0)
    switch transport.getReport(kind, reportID: reportID, length: length) {
    case .failure(let error): return .failure(error)
    case .success(let bytes):
      guard let report = try? HIDReport(bytes, kind: kind, descriptor: descriptor),
        report.reportID == reportID
      else { return .failure(.hardware(0, "device answered with a different report")) }
      return .success(bytes)
    }
  }
}

// Tarwin §30.3: the recovery kernel's end of the cable when the cable is a
// USB CDC ACM serial function. `SerialRecoveryLink` (PN-056) is the polled
// UART transport; this is the same closed byte stream over the USB device
// controller a recovery machine already carries for maintenance. The USB
// function is polled too: enumeration, control requests and bulk data all
// run inside the recovery program's receive and send waits, never behind an
// interrupt the recovery kernel cannot rely on.
//
// The split is deliberate. This module owns the USB device-side protocol:
// descriptors, standard enumeration, ACM line-coding requests, bus-reset
// state and the conversion between USB bulk packets and an ordered byte
// stream. A composition owns the controller hardware behind
// `UsbDeviceController`; the controller driver copies every accepted packet
// synchronously into controller-owned storage, so no DMA lifetime crosses
// this boundary.

/// One USB control setup packet exactly as the host addressed it.
public struct UsbSetupPacket: Equatable, Sendable {
  public var requestType: UInt8
  public var request: UInt8
  public var value: UInt16
  public var index: UInt16
  public var length: UInt16

  public init(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, length: UInt16) {
    self.requestType = requestType
    self.request = request
    self.value = value
    self.index = index
    self.length = length
  }

  /// Decode the eight-byte setup stage. Nil for any other count.
  // Invariant: `bytes` is valid readable memory for its count.
  public init?(bytes: UnsafeRawBufferPointer) {
    guard bytes.count == 8 else { return nil }
    requestType = unsafe bytes[0]
    request = unsafe bytes[1]
    var value: UInt16 = 0
    var index: UInt16 = 0
    var length: UInt16 = 0
    for byte in 0..<2 {
      value |= UInt16(unsafe bytes[2 + byte]) << (byte * 8)
      index |= UInt16(unsafe bytes[4 + byte]) << (byte * 8)
      length |= UInt16(unsafe bytes[6 + byte]) << (byte * 8)
    }
    self.value = value
    self.index = index
    self.length = length
  }
}

/// What one poll of the device controller's bus state reports. Events are
/// edge-triggered: the controller returns each bus event once.
public enum UsbDeviceBusEvent: Equatable, Sendable {
  case none
  /// The host attached or reattached the cable/port.
  case attached
  /// The host signalled a USB bus reset. The controller has already returned
  /// to address zero and unconfigured endpoint zero state.
  case reset
  case disconnected
  case suspended
  case resumed
}

/// Receiving the data stage of a control write.
public enum UsbControlReception: Equatable, Sendable {
  /// No data stage has completed yet.
  case nothing
  /// A complete control-write data stage of this many bytes was copied into
  /// the caller's buffer.
  case bytes(Int)
  /// The host sent a malformed or oversized data stage, or the transfer
  /// failed on the wire.
  case error
}

/// Receiving one bulk OUT packet.
public enum UsbBulkOutReception: Equatable, Sendable {
  /// No whole packet has completed yet.
  case nothing
  /// A packet of this many bytes, including zero for a zero-length packet,
  /// was copied into the caller's buffer. A conforming controller never
  /// reports a negative count or one above the supplied buffer's count.
  case packet(Int)
  /// The packet was malformed, oversized or the endpoint failed.
  case error
}

/// The hardware boundary of a USB device controller. Implementations are
/// owned by the machine composition and are always polled by
/// `UsbCdcAcmFunction`; they must not require interrupts merely to make the
/// operations below complete.
///
/// Control operations use complete-transfer semantics rather than exposing
/// USB packetisation: `controlSend` copies an already truncated data-stage
/// response into controller-owned memory and queues its status stage,
/// `receiveControlData` copies one complete control-write data stage into
/// the supplied buffer, and `controlStatus` completes a no-data control
/// transfer or the status stage of a control write. `controlStall` stalls
/// the current control request. `setAddress` applies the address at the
/// architecturally correct end of its status stage. These operations may
/// wait for endpoint-zero hardware inside the controller driver, but not for
/// a host response.
///
/// `sendBulkIn` copies at most one maximum-size packet into
/// controller-owned storage and queues it, including a legal zero-length
/// packet; false means the endpoint is busy or not configured.
/// `bulkInReady` is false while a queued packet has not
/// been committed to the wire. `receiveBulkOut` copies the next complete
/// packet into the supplied buffer; the supplied bulk buffer is exactly one
/// advertised-maximum-sized packet window, never a larger spare allocation.
/// Thus packet memory never has an asynchronous lifetime in this module.
/// Controller storage is transfer
/// storage, not a message cache: once a packet has completed the driver must
/// not expose its bytes to a later transfer or another endpoint. Hardware
/// FIFO residue that only the next hardware write can overwrite is outside
/// software's reach, but driver-owned reusable memory is not.
public protocol UsbDeviceController {
  mutating func pollBus() -> UsbDeviceBusEvent
  mutating func takeSetup() -> UsbSetupPacket?
  // Invariant: `bytes` is valid readable memory for its count and the controller copies every byte before returning.
  mutating func controlSend(_ bytes: UnsafeRawBufferPointer) -> Bool
  // Invariant: `bytes` is valid writable memory for its count and at most `bytes.count` bytes are written; a conforming byte count is never negative or above `bytes.count`.
  mutating func receiveControlData(into bytes: UnsafeMutableRawBufferPointer) -> UsbControlReception
  mutating func controlStatus() -> Bool
  mutating func controlStall()
  mutating func setAddress(_ address: UInt8)
  /// Configure the two bulk endpoints and the notification endpoint at their
  /// advertised maximum packet sizes. Configuration is fresh endpoint state:
  /// no halt or data-toggle sequence may survive from the endpoint shape it
  /// replaces. False when the controller cannot run that shape.
  mutating func configureEndpoints(
    bulkOut: UInt8, bulkIn: UInt8, notification: UInt8,
    bulkMaxPacketBytes: UInt16, notificationMaxPacketBytes: UInt16
  ) -> Bool
  mutating func disableEndpoints()
  /// Whether the interrupt IN notification endpoint can accept one packet.
  /// Like `bulkInReady`, this is controller state, not a software queue the
  /// function maintains.
  mutating func interruptInReady() -> Bool
  /// Copy one interrupt IN packet into controller-owned storage and queue it.
  /// The CDC ACM notification packet is at most the endpoint's advertised 16
  /// bytes. False means the endpoint is busy, halted or not configured; no
  /// byte was accepted then.
  // Invariant: `bytes` is valid readable memory for its count and the controller copies every byte before returning.
  mutating func sendInterruptIn(_ bytes: UnsafeRawBufferPointer) -> Bool
  /// Whether `endpoint` is halted exactly as the endpoint's hardware state
  /// reports it. Called only for a configured endpoint this function
  /// advertises; the answer is the endpoint-status bit a host can read.
  mutating func endpointHalted(_ endpoint: UInt8) -> Bool
  /// Set or clear the endpoint halt state. Clearing halt must also reset the
  /// endpoint's data-toggle sequence exactly as USB requires; keeping an old
  /// toggle would make the host and controller disagree about the next packet
  /// even though the control request succeeded. False means the controller
  /// could not make that exact transition; control requests never report
  /// success for a state the hardware did not take.
  mutating func setEndpointHalt(_ endpoint: UInt8, halted: Bool) -> Bool
  mutating func bulkInReady() -> Bool
  // Invariant: `bytes` is valid readable memory for its count and the controller copies every byte before returning.
  mutating func sendBulkIn(_ bytes: UnsafeRawBufferPointer) -> Bool
  // Invariant: `bytes` is valid writable memory for its count and at most `bytes.count` bytes are written; a conforming packet count is never negative or above `bytes.count`.
  mutating func receiveBulkOut(into bytes: UnsafeMutableRawBufferPointer) -> UsbBulkOutReception
}

/// Which USB speed the function is enumerating at. The composition knows
/// this from the controller's port or IP integration; the function does not
/// guess it from traffic.
public enum UsbDeviceSpeed: UInt8, Equatable, Sendable {
  case fullSpeed = 1
  case highSpeed = 2

  /// The bulk maximum packet size the USB specification permits at this
  /// speed.
  public var maximumBulkPacketBytes: UInt16 {
    switch self {
    case .fullSpeed: return 64
    case .highSpeed: return 512
    }
  }
}

/// What the CDC ACM function advertises. Vendor and product identity belong
/// to the deploying platform because no unallocated USB identity is safe to
/// bake into recovery code. Endpoint numbers likewise belong to the device
/// controller's available endpoint map.
public struct UsbCdcAcmIdentity: Equatable, Sendable {
  public var vendorID: UInt16
  public var productID: UInt16
  public var deviceRelease: UInt16
  public var speed: UsbDeviceSpeed
  /// Whether the controller and port can enumerate at high speed. A
  /// full-speed-only function must not answer device-qualifier or
  /// other-speed-configuration requests.
  public var highSpeedCapable: Bool
  /// Endpoint zero is reserved; these are endpoint address bytes exactly as
  /// descriptors advertise them (`0x81` is bulk IN endpoint 1). Bits four
  /// through six are reserved by USB and make the identity invalid, as does
  /// giving the bulk and notification IN endpoints the same endpoint number.
  public var bulkOutEndpoint: UInt8
  public var bulkInEndpoint: UInt8
  public var notificationEndpoint: UInt8

  public init?(
    vendorID: UInt16, productID: UInt16, deviceRelease: UInt16, speed: UsbDeviceSpeed,
    bulkOutEndpoint: UInt8 = 1, bulkInEndpoint: UInt8 = 0x81,
    notificationEndpoint: UInt8 = 0x83, highSpeedCapable: Bool = true
  ) {
    guard vendorID != 0, productID != 0, highSpeedCapable || speed == .fullSpeed,
      bulkOutEndpoint & 0x80 == 0, bulkOutEndpoint & 0x70 == 0, bulkOutEndpoint & 0x0f != 0,
      bulkInEndpoint & 0x80 != 0, bulkInEndpoint & 0x70 == 0, bulkInEndpoint & 0x0f != 0,
      notificationEndpoint & 0x80 != 0, notificationEndpoint & 0x70 == 0,
      notificationEndpoint & 0x0f != 0,
      notificationEndpoint & 0x0f != bulkInEndpoint & 0x0f
    else { return nil }
    self.vendorID = vendorID
    self.productID = productID
    self.deviceRelease = deviceRelease
    self.speed = speed
    self.highSpeedCapable = highSpeedCapable
    self.bulkOutEndpoint = bulkOutEndpoint
    self.bulkInEndpoint = bulkInEndpoint
    self.notificationEndpoint = notificationEndpoint
  }
}

/// Bytes of control scratch the function needs for its longest descriptor.
public var usbCdcAcmControlMemoryBytes: Int { 67 }
/// Bytes the whole configuration descriptor occupies on the wire.
public var usbCdcAcmConfigurationDescriptorBytes: Int { 67 }
/// Maximum bytes of one interrupt IN packet on the notification endpoint.
/// The ACM serial-state notification itself is ten bytes; sixteen is the
/// smallest power-of-two packet that carries it.
public var usbCdcAcmNotificationPacketBytes: UInt16 { 16 }

/// A bounds-checked byte writer for one pinned descriptor buffer. It is a
/// safe interface because every write is confined to the memory whose exact
/// count construction captured; the memory itself remains caller-pinned.
@safe private struct UsbDescriptorWriter {
  let bytes: UnsafeMutableRawBufferPointer
  let count: Int
  private(set) var valid = true

  // Invariant: `bytes` is valid writable memory for its count for the life of the writer.
  @unsafe init(_ bytes: UnsafeMutableRawBufferPointer) {
    let count = bytes.count
    unsafe self.bytes = bytes
    self.count = count
  }

  mutating func put(_ offset: Int, _ value: UInt8) {
    guard offset >= 0, offset < count else {
      valid = false
      return
    }
    unsafe bytes[offset] = value
  }

  mutating func put16(_ offset: Int, _ value: UInt16) {
    guard offset >= 0, count >= 2, offset <= count - 2 else {
      valid = false
      return
    }
    put(offset, UInt8(truncatingIfNeeded: value))
    put(offset + 1, UInt8(truncatingIfNeeded: value >> 8))
  }
}

// Invariant: `bytes` is valid writable memory for its count.
private func usbWriteDeviceDescriptor(
  identity: UsbCdcAcmIdentity, into bytes: UnsafeMutableRawBufferPointer
) -> Bool {
  var writer = unsafe UsbDescriptorWriter(bytes)
  guard writer.count >= 18 else { return false }
  writer.put( 0, 18)
  writer.put( 1, 1)  // device
  writer.put16( 2, 0x0200)
  writer.put( 4, 2)  // communications device class
  writer.put( 5, 0)
  writer.put( 6, 0)
  writer.put( 7, 64)  // endpoint-zero maximum packet
  writer.put16( 8, identity.vendorID)
  writer.put16( 10, identity.productID)
  writer.put16( 12, identity.deviceRelease)
  writer.put( 14, 1)  // manufacturer string
  writer.put( 15, 2)  // product string
  writer.put( 16, 0)  // no serial-number string
  writer.put( 17, 1)
  return writer.valid
}

// Invariant: `bytes` is valid writable memory for its count.
private func usbWriteDeviceQualifier(
  into bytes: UnsafeMutableRawBufferPointer
) -> Bool {
  var writer = unsafe UsbDescriptorWriter(bytes)
  guard writer.count >= 10 else { return false }
  writer.put( 0, 10)
  writer.put( 1, 6)  // device qualifier
  writer.put16( 2, 0x0200)
  writer.put( 4, 2)
  writer.put( 5, 0)
  writer.put( 6, 0)
  writer.put( 7, 64)
  writer.put( 8, 1)
  writer.put( 9, 0)
  return writer.valid
}

// Invariant: `bytes` is valid writable memory for its count.
private func usbWriteConfigurationDescriptor(
  identity: UsbCdcAcmIdentity, maxPacketBytes: UInt16,
  type: UInt8, into bytes: UnsafeMutableRawBufferPointer
) -> Bool {
  var writer = unsafe UsbDescriptorWriter(bytes)
  guard writer.count >= usbCdcAcmConfigurationDescriptorBytes else { return false }
  for index in 0..<usbCdcAcmConfigurationDescriptorBytes { writer.put( index, 0) }

  // Configuration header.
  writer.put( 0, 9)
  writer.put( 1, type)
  writer.put16( 2, UInt16(usbCdcAcmConfigurationDescriptorBytes))
  writer.put( 4, 2)  // communication and data interfaces
  writer.put( 5, 1)
  writer.put( 6, 0)
  writer.put( 7, 0x80)  // bus-powered, no remote wake
  writer.put( 8, 50)  // 100 mA

  // Communication interface.
  writer.put( 9, 9)
  writer.put( 10, 4)
  writer.put( 11, 0)
  writer.put( 12, 0)
  writer.put( 13, 1)
  writer.put( 14, 2)  // communications class
  writer.put( 15, 2)  // Abstract Control Model
  writer.put( 16, 0)  // no AT-command protocol interpreted here
  writer.put( 17, 0)

  // CDC header functional descriptor, CDC 1.20.
  writer.put( 18, 5)
  writer.put( 19, 0x24)
  writer.put( 20, 0)
  writer.put( 21, 0x20)
  writer.put( 22, 0x01)

  // Call management: no calls are managed; the data interface is 1.
  writer.put( 23, 5)
  writer.put( 24, 0x24)
  writer.put( 25, 1)
  writer.put( 26, 0)
  writer.put( 27, 1)

  // ACM capabilities: line coding/serial state and SEND_BREAK.
  writer.put( 28, 4)
  writer.put( 29, 0x24)
  writer.put( 30, 2)
  writer.put( 31, 0x06)

  // Union: control interface 0 groups data interface 1.
  writer.put( 32, 5)
  writer.put( 33, 0x24)
  writer.put( 34, 6)
  writer.put( 35, 0)
  writer.put( 36, 1)

  // Notification endpoint. It carries the serial-state notification whose
  // capability the ACM functional descriptor advertises.
  writer.put( 37, 7)
  writer.put( 38, 5)
  writer.put( 39, identity.notificationEndpoint)
  writer.put( 40, 3)
  writer.put16( 41, usbCdcAcmNotificationPacketBytes)
  writer.put( 43, 10)

  // Data interface.
  writer.put( 44, 9)
  writer.put( 45, 4)
  writer.put( 46, 1)
  writer.put( 47, 0)
  writer.put( 48, 2)
  writer.put( 49, 10)  // communications data class
  writer.put( 50, 0)
  writer.put( 51, 0)
  writer.put( 52, 0)

  // Bulk OUT endpoint.
  writer.put( 53, 7)
  writer.put( 54, 5)
  writer.put( 55, identity.bulkOutEndpoint)
  writer.put( 56, 2)
  writer.put16( 57, maxPacketBytes)
  writer.put( 59, 0)

  // Bulk IN endpoint.
  writer.put( 60, 7)
  writer.put( 61, 5)
  writer.put( 62, identity.bulkInEndpoint)
  writer.put( 63, 2)
  writer.put16( 64, maxPacketBytes)
  writer.put( 66, 0)
  return writer.valid
}

// Invariant: `bytes` is valid writable memory for its count.
private func usbWriteStringDescriptor(
  _ text: StaticString, into bytes: UnsafeMutableRawBufferPointer
) -> Int? {
  let characters = text.utf8CodeUnitCount
  let total = 2 + characters * 2
  var writer = unsafe UsbDescriptorWriter(bytes)
  guard writer.count >= total, text.hasPointerRepresentation else { return nil }
  writer.put( 0, UInt8(total))
  writer.put( 1, 3)
  for index in 0..<characters {
    // Invariant: a StaticString with pointer representation keeps its UTF-8
    // storage alive for the process; the loop index is bounded by its count.
    let code = unsafe text.utf8Start[index]
    guard code < 0x80 else { return nil }
    writer.put( 2 + index * 2, code)
    writer.put( 3 + index * 2, 0)
  }
  return writer.valid ? total : nil
}

// Invariant: `bytes` is valid writable memory for its count.
private func usbWriteLanguageDescriptor(into bytes: UnsafeMutableRawBufferPointer) -> Int? {
  var writer = unsafe UsbDescriptorWriter(bytes)
  guard writer.count >= 4 else { return nil }
  writer.put( 0, 4)
  writer.put( 1, 3)
  writer.put16( 2, 0x0409)  // English (United States)
  return writer.valid ? 4 : nil
}

/// The CDC ACM line-coding state. The recovery byte stream itself is eight
/// data bits without parity; the host's coding is retained and reported
/// because ACM serial drivers expect the control request to behave, while
/// USB bulk packets carry bytes unchanged regardless of the emulated UART
/// framing.
public struct UsbCdcLineCoding: Equatable, Sendable {
  public var bitsPerSecond: UInt32
  /// 0 is one stop bit, 1 is 1.5 and 2 is two.
  public var stopBits: UInt8
  /// 0 none, 1 odd, 2 even, 3 mark, 4 space.
  public var parity: UInt8
  public var dataBits: UInt8

  public init?(bitsPerSecond: UInt32, stopBits: UInt8, parity: UInt8, dataBits: UInt8) {
    guard bitsPerSecond != 0, stopBits <= 2, parity <= 4, (5...8).contains(dataBits)
    else { return nil }
    self.bitsPerSecond = bitsPerSecond
    self.stopBits = stopBits
    self.parity = parity
    self.dataBits = dataBits
  }

  public static var standard: UsbCdcLineCoding {
    // The default ACM state is defined by this package, so constructing it
    // must not carry even an unreachable runtime trap into a kernel image.
    UsbCdcLineCoding(
      uncheckedBitsPerSecond: 115_200, stopBits: 0, parity: 0, dataBits: 8)
  }

  private init(
    uncheckedBitsPerSecond bitsPerSecond: UInt32, stopBits: UInt8, parity: UInt8, dataBits: UInt8
  ) {
    self.bitsPerSecond = bitsPerSecond
    self.stopBits = stopBits
    self.parity = parity
    self.dataBits = dataBits
  }

  // Invariant: `bytes` is valid writable memory for at least seven bytes.
  func write(into bytes: UnsafeMutableRawBufferPointer) {
    var writer = unsafe UsbDescriptorWriter(bytes)
    for index in 0..<4 {
      writer.put( index, UInt8(truncatingIfNeeded: bitsPerSecond >> (index * 8)))
    }
    writer.put( 4, stopBits)
    writer.put( 5, parity)
    writer.put( 6, dataBits)
  }

  // Invariant: `bytes` is valid readable memory for its count.
  init?(bytes: UnsafeRawBufferPointer) {
    guard bytes.count == 7 else { return nil }
    var rate: UInt32 = 0
    for index in 0..<4 {
      rate |= UInt32(unsafe bytes[index]) << (index * 8)
    }
    guard let decoded = UsbCdcLineCoding(
      bitsPerSecond: rate, stopBits: unsafe bytes[4], parity: unsafe bytes[5],
      dataBits: unsafe bytes[6])
    else { return nil }
    self = decoded
  }
}

/// A complete CDC ACM serial function over a USB device controller.
///
/// `control` must be at least `usbCdcAcmControlMemoryBytes` and
/// `receivePacket` at least the identity speed's maximum bulk packet size.
/// Both must be pinned, mutually non-overlapping and exclusively owned by
/// this value for its lifetime. The function copies no descriptor state out
/// of them after construction, so they may be ordinary pinned kernel memory.
///
/// The function performs one operation per poll or data call. It never
/// scans endpoints or history: control work is the host's next request,
/// bulk reception consumes packets in arrival order and transmission is one
/// bounded packet copy into controller storage. Received packet bytes are
/// erased from this function's pinned scratch as they are consumed, and the
/// bounded packet scratch is erased when a reset, disconnect or endpoint
/// reconfiguration ends the stream; the recovery program's erase-credential
/// scrub must never leave a second copy in transport memory (PN-089).
@safe public struct UsbCdcAcmFunction<Controller: UsbDeviceController> {
  public private(set) var controller: Controller
  public let identity: UsbCdcAcmIdentity
  let control: UnsafeMutableRawBufferPointer
  let receivePacket: UnsafeMutableRawBufferPointer
  let controlCapacity: Int
  public private(set) var configured = false
  public private(set) var attached = true
  public private(set) var suspended = false
  /// Whether enumeration has put the device in USB's addressed state. Bus
  /// reset and disconnect return it to the default state; deconfiguration
  /// does not, because USB keeps the assigned address until reset.
  private var addressed = false
  /// Hardware or wire damage that makes this byte stream untrustworthy.
  public private(set) var failed = false
  /// Whether the function has been configured at least once. A reset or
  /// disconnect after that point loses bytes already committed to a frame,
  /// so the recovery link reports failure instead of silently continuing
  /// inside a partially consumed stream.
  public private(set) var wasConfigured = false
  public private(set) var lineCoding = UsbCdcLineCoding.standard
  /// Bit 0 is DTR and bit 1 RTS as sent by `SET_CONTROL_LINE_STATE`.
  public private(set) var controlLines: UInt16 = 0
  /// The UART-state bitmap the interrupt endpoint reports in a CDC
  /// `SERIAL_STATE` notification. This emulated serial function has no modem,
  /// ring line or UART framing error source: while configured it reports
  /// receive carrier (DCD) and data-set-ready (DSR), and while unconfigured
  /// or detached it reports neither. Error bits remain zero because USB bulk
  /// transfer damage is not UART line damage.
  public private(set) var serialState: UInt16 = 0
  /// Whether the newest serial state still has to reach the interrupt IN
  /// endpoint. State, rather than a queue of edges, is retained: a host that
  /// was not yet polling receives the current state once, never stale history.
  private var serialStatePending = false
  var receiveOffset = 0
  var receiveCount = 0
  var awaitingLineCoding = false

  /// Construct the function over pinned scratch memory. Nil when the
  /// scratch cannot hold the descriptors or the packet memory is smaller
  /// than the advertised endpoint packet.
  // Invariant: control and receivePacket are pinned, exclusive, non-overlapping writable memory for the life of the returned value.
  @unsafe public init?(
    controller: consuming Controller, identity: UsbCdcAcmIdentity,
    control: UnsafeMutableRawBufferPointer,
    receivePacket: UnsafeMutableRawBufferPointer
  ) {
    guard control.count >= usbCdcAcmControlMemoryBytes,
      receivePacket.count >= Int(identity.speed.maximumBulkPacketBytes)
    else { return nil }
    self.controller = controller
    self.identity = identity
    unsafe self.control = control
    unsafe self.receivePacket = receivePacket
    controlCapacity = control.count
  }

  /// Whether the host has configured the function and it is not suspended.
  public var operational: Bool { attached && configured && !suspended && !failed }

  /// Erase every byte in the advertised OUT packet window. USB reception is
  /// a copy boundary: once bytes enter the recovery frame memory the transport
  /// must not keep a second copy, because an erase credential is required to
  /// leave no recoverable copy after the program scrubs that frame. Reception
  /// exposes only the maximum packet window (64 or 512 bytes), so erasure is
  /// bounded even when the caller pinned a larger allocation.
  private mutating func eraseReceivePacket() {
    for index in 0..<Int(identity.speed.maximumBulkPacketBytes) {
      // Invariant: construction proved this pinned buffer valid for at least
      // the advertised maximum packet size.
      unsafe receivePacket[index] = 0
    }
    receiveOffset = 0
    receiveCount = 0
  }

  /// The exact writable window a bulk OUT controller may fill. Spare pinned
  /// bytes after the advertised maximum are never offered to hardware:
  /// controller cost and erasure stay bounded by USB's packet size, not by
  /// however much memory a composition reserved.
  private var writableReceivePacket: UnsafeMutableRawBufferPointer {
    let packetBytes = Int(identity.speed.maximumBulkPacketBytes)
    // Invariant: construction proved `receivePacket.count >= packetBytes`;
    // the rebased prefix remains the same caller-pinned memory.
    return unsafe UnsafeMutableRawBufferPointer(
      rebasing: receivePacket[..<packetBytes])
  }

  /// Record the carrier state implied by the current configuration state.
  /// Only one state is kept: interrupt IN carries the newest bitmap, not a
  /// queue of transitions that could grow with host configuration traffic.
  private mutating func noteSerialState() {
    let state: UInt16 = configured && attached ? 0x3 : 0
    guard state != serialState else { return }
    serialState = state
    serialStatePending = true
  }

  /// Offer the newest CDC `SERIAL_STATE` notification to the interrupt IN
  /// endpoint. The packet is ten bytes: the class-request header (0xA1,
  /// notification code 0x20, value zero, interface zero, length two) followed
  /// by the little-endian UART-state bitmap. A busy endpoint leaves the state
  /// pending for a later poll; a failed queue attempt does not poison the
  /// independent bulk byte stream.
  private mutating func pumpSerialStateNotification() {
    guard serialStatePending, attached, configured, !suspended,
      controller.interruptInReady()
    else { return }
    var packet: (UInt64, UInt16) = (0, 0)
    let state = serialState
    let sent = withUnsafeMutableBytes(of: &packet) { raw -> Bool in
      // Invariant: `raw` is valid writable memory for its count inside this nonescaping closure.
      var writer = unsafe UsbDescriptorWriter(raw)
      writer.put( 0, 0xa1)
      writer.put( 1, 0x20)
      writer.put( 2, 0)
      writer.put( 3, 0)
      writer.put( 4, 0)
      writer.put( 5, 0)
      writer.put( 6, 2)
      writer.put( 7, 0)
      writer.put( 8, UInt8(truncatingIfNeeded: state))
      writer.put( 9, UInt8(truncatingIfNeeded: state >> 8))
      guard writer.valid else { return false }
      // Invariant: the tuple storage is valid readable memory for this nonescaping closure and the first ten bytes are the notification just written.
      let bytes = unsafe UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(raw)[0..<10])
      // Invariant: the controller copies the ten-byte prefix before returning.
      return unsafe controller.sendInterruptIn(bytes)
    }
    if sent { serialStatePending = false }
  }

  /// Poll bus state and endpoint-zero control work. Returns the bus event
  /// observed, so a composition can log or power-manage it; recovery data
  /// calls also poll internally and need no separate arrangement.
  @discardableResult
  public mutating func poll() -> UsbDeviceBusEvent {
    let event = controller.pollBus()
    switch event {
    case .none:
      break
    case .attached:
      attached = true
    case .reset:
      let loseStream = wasConfigured
      // A reset is itself proof of attachment and returns enumeration to
      // the default state at address zero.
      attached = true
      addressed = false
      configured = false
      suspended = false
      failed = failed || loseStream
      awaitingLineCoding = false
      eraseReceivePacket()
      controller.disableEndpoints()
    case .disconnected:
      attached = false
      addressed = false
      configured = false
      suspended = false
      failed = failed || wasConfigured
      awaitingLineCoding = false
      eraseReceivePacket()
      // Detachment retires endpoint state exactly as reset does. The cable
      // cannot carry the old stream, and a later attachment must enumerate
      // from endpoint zero rather than inheriting live bulk endpoints.
      controller.disableEndpoints()
    case .suspended:
      suspended = true
    case .resumed:
      suspended = false
    }
    if event != .none { noteSerialState() }

    // One control operation per poll. A host can always present another
    // setup packet, so draining a controller queue here would make the cost
    // of polling depend on the host and could starve the bounded recovery
    // byte-stream loop; leaving the next request queued still progresses it
    // on the next poll.
    if let setup = controller.takeSetup() {
      awaitingLineCoding = false
      handle(setup)
      noteSerialState()
    }
    if awaitingLineCoding {
      // The pending stage is exactly seven ACM bytes. Offer no more of the
      // descriptor-sized control scratch than that stage can occupy; spare
      // scratch is not input storage for a broken controller.
      let lineCodingWindow = unsafe UnsafeMutableRawBufferPointer(rebasing: control[..<7])
      switch unsafe controller.receiveControlData(into: lineCodingWindow) {
      case .nothing:
        break
      case .bytes(let count):
        awaitingLineCoding = false
        // Validate the controller's count before using it in a range. A
        // negative or over-capacity answer is integration damage, never a
        // slice trap on the recovery path; exactly seven bytes are the only
        // ACM line-coding data stage.
        guard count == 7 else {
          controller.controlStall()
          break
        }
        let bytes = unsafe UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(control)[0..<count])
        guard let coding = unsafe UsbCdcLineCoding(bytes: bytes), controller.controlStatus()
        else {
          controller.controlStall()
          break
        }
        lineCoding = coding
      case .error:
        awaitingLineCoding = false
        controller.controlStall()
      }
    }
    pumpSerialStateNotification()
    return event
  }

  /// Take one byte of the bulk OUT byte stream. Nil means no byte is
  /// currently available; hardware damage is reported separately as
  /// `failed`.
  public mutating func takeBulkByte() -> UInt8? {
    guard operational else { return nil }
    if receiveOffset >= receiveCount {
      receiveOffset = 0
      receiveCount = 0
      switch unsafe controller.receiveBulkOut(into: writableReceivePacket) {
      case .nothing:
        return nil
      case .packet(let count):
        guard count >= 0, count <= Int(identity.speed.maximumBulkPacketBytes) else {
          eraseReceivePacket()
          failed = true
          return nil
        }
        receiveCount = count
        guard count != 0 else { return nil }
      case .error:
        eraseReceivePacket()
        failed = true
        return nil
      }
    }
    guard receiveOffset < receiveCount else { return nil }
    let byte = unsafe receivePacket[receiveOffset]
    // Consumed transport bytes are erased immediately: the program's frame
    // scrub cannot reach this second copy, and erase credentials cross this
    // endpoint as ordinary framed bytes.
    // Invariant: `receiveOffset` is less than the controller-validated
    // `receiveCount`, which construction confined to the pinned packet buffer.
    unsafe receivePacket[receiveOffset] = 0
    receiveOffset += 1
    return byte
  }

  /// Copy as much of the bulk OUT byte stream as is already available into
  /// `buffer`, across packet boundaries. Zero means no byte is currently
  /// available. The copy is bounded by the caller's output count and never
  /// waits, so its cost is proportional to bytes copied plus at most one
  /// empty endpoint poll.
  // Invariant: `buffer` is valid writable memory for its count, non-overlapping with the pinned packet memory, and packet memory is valid for the count the controller returned.
  public mutating func readBulk(into buffer: UnsafeMutableRawBufferPointer) -> Int {
    guard operational else { return 0 }
    var copied = 0
    let outputCount = buffer.count
    while copied < outputCount {
      if receiveOffset >= receiveCount {
        receiveOffset = 0
        receiveCount = 0
        switch unsafe controller.receiveBulkOut(into: writableReceivePacket) {
        case .nothing:
          return copied
        case .packet(let count):
          guard count >= 0, count <= Int(identity.speed.maximumBulkPacketBytes) else {
            eraseReceivePacket()
            failed = true
            return copied
          }
          receiveCount = count
          // A zero-length packet carries no stream byte. Return now rather
          // than letting an endless ZLP sequence turn one non-waiting read
          // into unbounded endpoint polling; the outer recovery wait owns
          // the decision to poll again.
          if count == 0 { return copied }
        case .error:
          eraseReceivePacket()
          failed = true
          return copied
        }
      }
      let available = receiveCount - receiveOffset
      let amount = min(available, outputCount - copied)
      guard amount > 0 else { return copied }
      let source = unsafe UnsafeRawBufferPointer(
        rebasing: UnsafeRawBufferPointer(receivePacket)[receiveOffset..<(receiveOffset + amount)])
      let target = unsafe UnsafeMutableRawBufferPointer(rebasing: buffer[copied..<(copied + amount)])
      unsafe target.copyMemory(from: source)
      for index in receiveOffset..<(receiveOffset + amount) {
        // Invariant: the copied range lies inside the controller-validated
        // packet count, itself confined to the pinned packet buffer.
        unsafe receivePacket[index] = 0
      }
      receiveOffset += amount
      copied += amount
    }
    return copied
  }

  /// Queue one bulk IN packet of `bytes`. False means the endpoint is busy,
  /// the function is not operational or the packet exceeds the advertised
  /// maximum; no byte was accepted in those cases.
  // Invariant: `bytes` is valid readable memory for its count and the controller copies it before returning true.
  public mutating func sendBulk(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard operational, bytes.count <= Int(identity.speed.maximumBulkPacketBytes),
      unsafe controller.sendBulkIn(bytes)
    else { return false }
    return true
  }

  /// Whether every accepted bulk IN packet has been committed to the wire.
  public mutating func drained() -> Bool {
    controller.bulkInReady()
  }

  /// Whether `endpoint` is one of the endpoint addresses this function
  /// advertises. Endpoint numbers are compared with their direction bit:
  /// USB feature and status requests address that exact endpoint, not an
  /// endpoint number alone.
  private func validEndpoint(_ endpoint: UInt8) -> Bool {
    endpoint == identity.bulkOutEndpoint || endpoint == identity.bulkInEndpoint
      || endpoint == identity.notificationEndpoint
  }

  /// The endpoint byte named by a control request's `wIndex`, or nil when
  /// reserved high bits are nonzero or the byte is not an advertised
  /// endpoint. USB endpoint addresses are exactly one byte; truncating the
  /// sixteen-bit field would confuse distinct endpoints.
  private func endpointIndex(_ index: UInt16) -> UInt8? {
    guard index <= 0xff else { return nil }
    let endpoint = UInt8(index)
    return validEndpoint(endpoint) ? endpoint : nil
  }

  // MARK: Control requests

  // Invariant: `control` is pinned writable memory at least as large as the longest descriptor, as checked at construction.
  private mutating func sendControlBytes(_ count: Int) {
    guard count >= 0, count <= controlCapacity,
      unsafe controller.controlSend(UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(control)[0..<count]))
    else {
      controller.controlStall()
      return
    }
  }

  // Invariant: `control` is pinned writable memory at least as large as the longest descriptor, as checked at construction.
  private mutating func handle(_ setup: UsbSetupPacket) {
    let type = (setup.requestType >> 5) & 0x03
    if type == 0 {
      handleStandard(setup)
    } else if type == 1 {
      handleClass(setup)
    } else {
      controller.controlStall()
    }
  }

  // Invariant: `control` is pinned writable memory at least as large as the longest descriptor, as checked at construction.
  private mutating func handleStandard(_ setup: UsbSetupPacket) {
    switch setup.request {
    case 0:  // GET_STATUS
      guard setup.requestType & 0x80 != 0, setup.length == 2, setup.value == 0 else {
        controller.controlStall()
        return
      }
      let recipient = setup.requestType & 0x1f
      let valid =
        switch recipient {
        case 0: setup.index == 0
        case 1: configured && setup.index <= 1
        case 2: configured && endpointIndex(setup.index) != nil
        default: false
        }
      guard valid else {
        controller.controlStall()
        return
      }
      var status: UInt16 = 0
      if recipient == 2, let endpoint = endpointIndex(setup.index), controller.endpointHalted(endpoint) {
        status = 1
      }
      unsafe control[0] = UInt8(truncatingIfNeeded: status)
      unsafe control[1] = UInt8(truncatingIfNeeded: status >> 8)
      sendControlBytes(2)

    case 1, 3:  // CLEAR_FEATURE / SET_FEATURE
      // Feature selector zero is ENDPOINT_HALT. The device and interface
      // features are absent from the descriptors (the function is bus-powered
      // and has no remote wake), so endpoint halt is the only feature a host
      // may legally change. Halt is real controller state: accepting a clear
      // without clearing it would leave the host and the wire disagreeing
      // about whether recovery bytes can move.
      guard setup.requestType == 0x02, setup.value == 0, setup.length == 0,
        configured, let endpoint = endpointIndex(setup.index)
      else {
        controller.controlStall()
        return
      }
      guard controller.setEndpointHalt(endpoint, halted: setup.request == 3),
        controller.controlStatus()
      else {
        controller.controlStall()
        return
      }

    case 5:  // SET_ADDRESS
      // USB permits address changes only before configuration. The status
      // stage is still performed at the old address; the controller applies
      // the new one at the architecturally correct end of that stage.
      guard setup.requestType == 0, setup.length == 0, setup.index == 0, setup.value <= 127,
        !configured
      else {
        controller.controlStall()
        return
      }
      guard controller.controlStatus() else {
        controller.controlStall()
        return
      }
      controller.setAddress(UInt8(setup.value))
      addressed = setup.value != 0

    case 6:  // GET_DESCRIPTOR
      getDescriptor(setup)

    case 8:  // GET_CONFIGURATION
      guard setup.requestType == 0x80, setup.length == 1, setup.value == 0, setup.index == 0
      else {
        controller.controlStall()
        return
      }
      unsafe control[0] = configured ? 1 : 0
      sendControlBytes(1)

    case 9:  // SET_CONFIGURATION
      // Configuration is an addressed-state operation. In particular a host
      // cannot skip SET_ADDRESS after reset and still reach the endpoints.
      // A zero value while already unconfigured remains the harmless
      // deconfiguration shape this function has always accepted.
      guard setup.requestType == 0, setup.length == 0, setup.index == 0, setup.value <= 1,
        setup.value == 0 || addressed
      else {
        controller.controlStall()
        return
      }
      let replacingConfiguredStream = configured
      if setup.value == 0 {
        configured = false
        // Deconfiguration retires the bulk endpoints. Bytes acknowledged
        // into them but not yet consumed are outside the frame protocol and
        // cannot be replayed, so an established recovery byte stream ends
        // rather than joining itself silently to a later configuration.
        failed = failed || replacingConfiguredStream
        controller.disableEndpoints()
        eraseReceivePacket()
        guard controller.controlStatus() else {
          controller.controlStall()
          return
        }
        return
      }
      if replacingConfiguredStream {
        // Retire the old endpoint state before its replacement exists. The
        // configuration's endpoints and data toggles are wire state, not a
        // software flag the old stream can inherit.
        controller.disableEndpoints()
      }
      guard controller.configureEndpoints(
        bulkOut: identity.bulkOutEndpoint, bulkIn: identity.bulkInEndpoint,
        notification: identity.notificationEndpoint,
        bulkMaxPacketBytes: identity.speed.maximumBulkPacketBytes,
        notificationMaxPacketBytes: usbCdcAcmNotificationPacketBytes)
      else {
        // The boundary does not promise atomic hardware configuration. Retire
        // whatever partial endpoint shape the controller may have reached so
        // a refused enumeration never leaves live endpoints behind.
        controller.disableEndpoints()
        failed = failed || replacingConfiguredStream
        eraseReceivePacket()
        controller.controlStall()
        return
      }
      guard controller.controlStatus() else {
        controller.controlStall()
        controller.disableEndpoints()
        failed = failed || replacingConfiguredStream
        eraseReceivePacket()
        return
      }
      configured = true
      wasConfigured = true
      failed = failed || replacingConfiguredStream
      eraseReceivePacket()

    case 10:  // GET_INTERFACE
      guard setup.requestType == 0x81, configured, setup.length == 1, setup.value == 0,
        setup.index <= 1
      else {
        controller.controlStall()
        return
      }
      unsafe control[0] = 0
      sendControlBytes(1)

    case 11:  // SET_INTERFACE
      guard setup.requestType == 0x01, configured, setup.length == 0, setup.value == 0,
        setup.index <= 1, controller.controlStatus()
      else {
        controller.controlStall()
        return
      }

    default:
      controller.controlStall()
    }
  }

  // Invariant: `control` is pinned writable memory at least as large as the longest descriptor, as checked at construction.
  private mutating func getDescriptor(_ setup: UsbSetupPacket) {
    guard setup.requestType == 0x80 else {
      controller.controlStall()
      return
    }
    let descriptorType = UInt8(truncatingIfNeeded: setup.value >> 8)
    let descriptorIndex = UInt8(truncatingIfNeeded: setup.value)
    // USB uses `wIndex` for the language only on nonzero string descriptors;
    // every other descriptor request carries zero there. Rejecting the
    // language would make ordinary host enumeration stop after the language
    // table, while accepting an unknown language would describe text the host
    // did not ask for.
    let indexIsValid =
      if descriptorType == 3 {
        descriptorIndex == 0 ? setup.index == 0 : setup.index == 0x0409
      } else {
        setup.index == 0
      }
    guard indexIsValid else {
      controller.controlStall()
      return
    }
    var available = 0
    switch descriptorType {
    case 1:
      guard descriptorIndex == 0, unsafe usbWriteDeviceDescriptor(identity: identity, into: control)
      else {
        controller.controlStall()
        return
      }
      available = 18
    case 2:
      guard descriptorIndex == 0,
        unsafe usbWriteConfigurationDescriptor(
          identity: identity, maxPacketBytes: identity.speed.maximumBulkPacketBytes,
          type: 2, into: control)
      else {
        controller.controlStall()
        return
      }
      available = usbCdcAcmConfigurationDescriptorBytes
    case 3:
      if descriptorIndex == 0 {
        guard let count = unsafe usbWriteLanguageDescriptor(into: control) else {
          controller.controlStall()
          return
        }
        available = count
      } else if descriptorIndex == 1 {
        guard let count = unsafe usbWriteStringDescriptor("Tarwin", into: control) else {
          controller.controlStall()
          return
        }
        available = count
      } else if descriptorIndex == 2 {
        guard let count = unsafe usbWriteStringDescriptor("Tarwin Recovery", into: control) else {
          controller.controlStall()
          return
        }
        available = count
      } else {
        controller.controlStall()
        return
      }
    case 6:
      guard identity.highSpeedCapable, descriptorIndex == 0,
        unsafe usbWriteDeviceQualifier(into: control)
      else {
        controller.controlStall()
        return
      }
      available = 10
    case 7:
      guard identity.highSpeedCapable, descriptorIndex == 0 else {
        controller.controlStall()
        return
      }
      let otherSpeed: UsbDeviceSpeed = identity.speed == .fullSpeed ? .highSpeed : .fullSpeed
      guard unsafe usbWriteConfigurationDescriptor(
        identity: identity, maxPacketBytes: otherSpeed.maximumBulkPacketBytes,
        type: 7, into: control)
      else {
        controller.controlStall()
        return
      }
      available = usbCdcAcmConfigurationDescriptorBytes
    default:
      controller.controlStall()
      return
    }
    if setup.length == 0 {
      // A control read whose requested length is zero has no data stage at
      // all. Emitting even a zero-length IN packet here would invent one.
      guard controller.controlStatus() else {
        controller.controlStall()
        return
      }
      return
    }
    sendControlBytes(min(Int(setup.length), available))
  }

  // Invariant: `control` is pinned writable memory at least as large as the longest descriptor, as checked at construction.
  private mutating func handleClass(_ setup: UsbSetupPacket) {
    // ACM requests are interface class requests. Recovery implements the
    // serial state but no telephone call-control extension.
    guard configured, setup.index == 0, setup.requestType & 0x1f == 1 else {
      controller.controlStall()
      return
    }
    switch setup.request {
    case 0x20:  // SET_LINE_CODING
      guard setup.requestType == 0x21, setup.value == 0, setup.length == 7 else {
        controller.controlStall()
        return
      }
      awaitingLineCoding = true
    case 0x21:  // GET_LINE_CODING
      guard setup.requestType == 0xa1, setup.value == 0, setup.length == 7 else {
        controller.controlStall()
        return
      }
      unsafe lineCoding.write(into: control)
      sendControlBytes(min(Int(setup.length), 7))
    case 0x22:  // SET_CONTROL_LINE_STATE
      guard setup.requestType == 0x21, setup.length == 0, setup.index == 0,
        setup.value & 0xfffc == 0, controller.controlStatus()
      else {
        controller.controlStall()
        return
      }
      controlLines = setup.value & 3
    case 0x23:  // SEND_BREAK
      // A break has no meaning for the framed recovery byte stream. It is a
      // valid ACM operation and is accepted without changing bytes in flight.
      guard setup.requestType == 0x21, setup.length == 0, setup.index == 0,
        controller.controlStatus()
      else {
        controller.controlStall()
        return
      }
    default:
      controller.controlStall()
    }
  }
}

/// A `RecoveryLink` over a USB CDC ACM function. Like the serial link it is
/// polled: when no packet is ready or the IN endpoint has no room, `wait`
/// decides whether the host is gone while giving the composition a place to
/// service the machine watchdog. A packet error, or a bus reset/disconnect
/// after configuration, or endpoint-retiring deconfiguration or
/// reconfiguration, makes the link fail rather than pretending that
/// bytes lost inside a frame never existed.
public struct UsbCdcRecoveryLink<Controller: UsbDeviceController, Wait: SerialLinkWait>: RecoveryLink {
  public var function: UsbCdcAcmFunction<Controller>
  public var wait: Wait

  public init(function: consuming UsbCdcAcmFunction<Controller>, wait: consuming Wait) {
    self.function = function
    self.wait = wait
  }

  // Invariant: `buffer` is valid writable memory for its count; received USB packet memory is pinned inside the function and copied in bounded contiguous runs into the caller's range.
  public mutating func receive(into buffer: UnsafeMutableRawBufferPointer) -> Bool {
    var filled = 0
    while filled < buffer.count {
      function.poll()
      guard !function.failed else { return false }
      let wanted = unsafe UnsafeMutableRawBufferPointer(rebasing: buffer[filled...])
      let got = unsafe function.readBulk(into: wanted)
      if got != 0 {
        filled += got
      } else {
        guard wait.idle() else { return false }
      }
    }
    return true
  }

  /// Send the byte stream, ending an exactly full-packet write with a
  /// zero-length packet. USB bulk IN transfers otherwise remain open from the
  /// host controller's point of view: a final maximum-size packet carries the
  /// bytes onto the wire, but a host that asked for more does not complete
  /// that read until a short packet arrives. The empty packet is stream
  /// framing only; it contributes no byte to the recovery protocol.
  // Invariant: `bytes` is valid readable memory for its count and each accepted packet is copied by the controller before this call continues.
  public mutating func send(_ bytes: UnsafeRawBufferPointer) -> Bool {
    var sent = 0
    let packetBytes = Int(function.identity.speed.maximumBulkPacketBytes)
    while sent < bytes.count {
      function.poll()
      guard !function.failed else { return false }
      let count = min(bytes.count - sent, packetBytes)
      let packet = unsafe UnsafeRawBufferPointer(rebasing: bytes[sent..<(sent + count)])
      if unsafe function.sendBulk(packet) {
        sent += count
      } else {
        guard wait.idle() else { return false }
      }
    }
    guard bytes.count != 0, bytes.count % packetBytes == 0 else { return true }
    let terminator = unsafe UnsafeRawBufferPointer(start: bytes.baseAddress, count: 0)
    while true {
      function.poll()
      guard !function.failed else { return false }
      if unsafe function.sendBulk(terminator) { return true }
      guard wait.idle() else { return false }
    }
  }

  /// Wait until every accepted packet has been committed to the wire, as a
  /// composition does before answering `restart` and resetting.
  public mutating func drain() -> Bool {
    while !function.drained() {
      function.poll()
      guard !function.failed, wait.idle() else { return false }
    }
    return true
  }
}

// One PS/2 device presented to the input service as a HID device: the
// transport the bus-independent HID driver talks to, and the pump that
// turns the port's bytes into reports on the Input ring.

import HIDInput
import TarwinDeviceKit
import TarwinIPC

public struct PS2HIDTransport: HIDTransport {
  public let controller: I8042Controller
  public let port: PS2Port
  public let kind: PS2DeviceKind
  /// PS/2 devices carry no vendor; the product is the identity the device
  /// gave when asked.
  public var vendor: UInt16 { 0 }
  public let product: UInt16

  var descriptor: [UInt8] {
    switch kind {
    case .keyboard: return PS2KeyboardFormat.descriptor
    case .mouse: return PS2MouseFormat.descriptor
    case .synapticsTouchpad(let info): return PS2TouchpadFormat.descriptor(info)
    case .elantechTouchpad(let info): return PS2ElantechFormat.descriptor(info)
    case .cypressTouchpad(let info): return PS2CypressFormat.descriptor(info)
    case .alpsTouchpad(let info): return PS2ALPSFormat.descriptor(info)
    }
  }
  public var reportDescriptorLength: Int { descriptor.count }
  public mutating func readReportDescriptor() -> Result<[UInt8], DriverError> {
    .success(descriptor)
  }
  public mutating func getReport(_ kind: HIDReportKind, reportID: UInt8, length: Int)
    -> Result<[UInt8], DriverError>
  {
    // The lights are the one thing that can be read back.
    guard self.kind == .keyboard, kind == .output, length == 1 else {
      return .failure(.unsupported("the device cannot be asked for this report"))
    }
    return .success([Self.report(lights: controller.lights)])
  }
  public mutating func setReport(_ kind: HIDReportKind, reportID: UInt8, _ bytes: [UInt8])
    -> Result<Void, DriverError>
  {
    guard self.kind == .keyboard, kind == .output, bytes.count == 1 else {
      return .failure(.unsupported("the device takes no such report"))
    }
    // The report has num, caps, scroll from bit 0; the keyboard wants
    // scroll, num, caps.
    let value = bytes[0]
    do throws(DriverError) {
      try controller.setLights(port, value >> 2 & 1 | (value & 1) << 1 | (value & 2) << 1)
      return .success(())
    } catch { return .failure(error) }
  }
  static func report(lights: UInt8) -> UInt8 { lights >> 1 & 3 | (lights & 1) << 2 }
  public mutating func setIdleIndefinite() -> Result<Void, DriverError> { .success(()) }
  public mutating func selectReportProtocol() -> Result<Void, DriverError> { .success(()) }
}

/// What became of a byte.
public enum PS2ByteOutcome: Equatable, Sendable {
  /// Part of a report not yet whole, or nothing the input service sees.
  case absorbed
  /// A report went to the input ring; `notifyPeer` says its reader sleeps.
  case delivered(notifyPeer: Bool)
  /// The device reset itself or was exchanged and is no longer the kind
  /// this driver was made for (or nothing answers): retire this driver and
  /// make one for `now`.
  case replaced(now: PS2DeviceKind?)
}

public struct PS2HIDDriver: ~Copyable {
  public var device: HIDInputDevice<PS2HIDTransport>
  /// The pointing stick behind or beside the port's touchpad, presented
  /// as the plain HID mouse it is when the driver runtime supplied its
  /// ring. Its bytes are unwrapped from the touchpad's absolute stream by
  /// the touchpad's decoder.
  private var stickDevice: HIDInputDevice<PS2HIDTransport>?
  public let port: PS2Port
  public let kind: PS2DeviceKind
  private let controller: I8042Controller
  private var keyboard = PS2KeyboardDecoder()
  private var mouse: PS2MouseDecoder
  private var touchpad: PS2SynapticsDecoder?
  private var elantech: PS2ElantechDecoder?
  private var cypress: PS2CypressDecoder?
  private var alps: PS2ALPSDecoder?
  private var stickMouse: PS2MouseDecoder?
  private var stickAttached = false

  /// The ACPI identities of the controller's two device nodes.
  public static let keyboardHardwareIDs = ["PNP0303", "PNP030B"]
  public static let mouseHardwareIDs = ["PNP0F03", "PNP0F13"]

  /// Presents the device on `port`. Fails when nothing usable is there.
  public init(controller: I8042Controller, port: PS2Port, writer: consuming InputReportWriter)
    throws(DriverError)
  {
    guard let kind = controller.devices[port] else { throw .deviceRemoved }
    let device = try HIDInputDevice(
      transport: PS2HIDTransport(
        controller: controller, port: port, kind: kind,
        product: controller.identities[port] ?? 0),
      writer: writer)
    self.controller = controller
    self.port = port
    self.kind = kind
    if case .mouse(let wheel, let extraButtons) = kind {
      mouse = PS2MouseDecoder(wheel: wheel, extraButtons: extraButtons)
    } else {
      mouse = PS2MouseDecoder(wheel: false, extraButtons: false)
    }
    if case .synapticsTouchpad(let info) = kind {
      let stick = controller.sticks[port]
      touchpad = PS2SynapticsDecoder(info: info, fourByteClient: stick?.wheel == true)
    }
    if case .elantechTouchpad(let info) = kind {
      elantech = PS2ElantechDecoder(info: info)
    }
    if case .cypressTouchpad(let info) = kind {
      cypress = PS2CypressDecoder(info: info)
    }
    if case .alpsTouchpad(let info) = kind {
      alps = PS2ALPSDecoder(info: info)
    }
    self.device = device
  }

  /// Presents the pointing stick the controller found behind or beside
  /// the port's touchpad, as the plain HID mouse it is, on its own ring,
  /// and answers what publishing its node takes. A pad without a stick has
  /// nothing to present.
  public mutating func attachStick(writer: consuming InputReportWriter) throws(DriverError)
    -> (properties: [(key: String, value: PropertyValue)], descriptorBytes: [UInt8])
  {
    guard !stickAttached, let stick = controller.sticks[port]
    else { throw .unsupported("the port has no pass-through stick") }
    switch kind {
    case .synapticsTouchpad, .elantechTouchpad:
      break
    case .keyboard, .mouse, .cypressTouchpad, .alpsTouchpad:
      throw .unsupported("the port has no pass-through stick")
    }
    let device = try HIDInputDevice(
      transport: PS2HIDTransport(
        controller: controller, port: port,
        kind: .mouse(wheel: stick.wheel, extraButtons: stick.extraButtons),
        product: UInt16(stick.identity)),
      writer: writer)
    let publication = (properties: device.nodeProperties, descriptorBytes: device.descriptorBytes)
    stickMouse = PS2MouseDecoder(wheel: stick.wheel, extraButtons: stick.extraButtons)
    stickDevice = consume device
    stickAttached = true
    return publication
  }

  /// Takes one byte `poll` returned for this driver's port. Bytes the
  /// touchpad unwrapped from a pass-through packet reach the stick's own
  /// mouse decoder in the same interrupt; a report either device makes
  /// wakes the port's input service.
  public mutating func received(_ byte: UInt8, timestampNanoseconds: UInt64)
    -> Result<PS2ByteOutcome, DriverError>
  {
    let primary = receivedPrimary(byte, timestampNanoseconds: timestampNanoseconds)
    guard case .success(var outcome) = primary else { return primary }
    // The unwrapped bytes are drained whether or not the stick was ever
    // presented: undrained ones would otherwise accumulate without bound.
    while let stickByte = touchpad?.drainStick() {
      outcome = Self.merging(outcome, acceptStick(stickByte, timestampNanoseconds))
    }
    while let stickByte = elantech?.drainStick() {
      outcome = Self.merging(outcome, acceptStick(stickByte, timestampNanoseconds))
    }
    return .success(outcome)
  }

  /// One unwrapped stick byte. A pass-through stick that answers its own
  /// reset announcement forgets what was held exactly as a directly
  /// attached mouse does; the release is still a report on the stick's
  /// own ring.
  private mutating func acceptStick(_ byte: UInt8, _ timestamp: UInt64) -> PS2ByteOutcome {
    switch stickMouse?.accept(byte) {
    case .report(let bytes)?:
      return deliverStick(bytes, timestamp)
    case .announced?:
      guard case .report(let bytes)? = stickMouse?.releaseAll() else { return .absorbed }
      return deliverStick(bytes, timestamp)
    case nil:
      return .absorbed
    }
  }

  /// The port device's own decoding of one byte, before the stick's share
  /// of the same stream is drained.
  private mutating func receivedPrimary(_ byte: UInt8, timestampNanoseconds: UInt64)
    -> Result<PS2ByteOutcome, DriverError>
  {
    let event: PS2DecoderEvent?
    switch kind {
    case .keyboard: event = keyboard.accept(byte)
    case .mouse: event = mouse.accept(byte)
    case .synapticsTouchpad: event = touchpad?.accept(byte)
    case .elantechTouchpad: event = elantech?.accept(byte)
    case .cypressTouchpad: event = cypress?.accept(byte)
    case .alpsTouchpad: event = alps?.accept(byte)
    }
    switch event {
    case nil: return .success(.absorbed)
    case .report(let bytes):
      var outcome = deliver(bytes, timestampNanoseconds)
      // The ALPS tap-and-drag transition is two input frames of one
      // hardware packet. Deliver the queued second frame in the same
      // interrupt rather than wait for motion that may never come.
      while case .report(let extra)? = alps?.drain() {
        outcome = Self.merging(outcome, deliver(extra, timestampNanoseconds))
      }
      return .success(outcome)
    case .announced:
      // A device forgets what was held when it resets.
      var outcome = PS2ByteOutcome.absorbed
      if kind == .keyboard, case .report(let bytes)? = keyboard.releaseAll() {
        outcome = deliver(bytes, timestampNanoseconds)
      }
      if case .mouse = kind, case .report(let bytes)? = mouse.releaseAll() {
        outcome = deliver(bytes, timestampNanoseconds)
      }
      if case .synapticsTouchpad = kind, case .report(let bytes)? = touchpad?.releaseAll() {
        outcome = deliver(bytes, timestampNanoseconds)
      }
      if case .elantechTouchpad = kind, case .report(let bytes)? = elantech?.releaseAll() {
        outcome = deliver(bytes, timestampNanoseconds)
      }
      if case .cypressTouchpad = kind, case .report(let bytes)? = cypress?.releaseAll() {
        outcome = deliver(bytes, timestampNanoseconds)
      }
      if case .alpsTouchpad = kind, case .report(let bytes)? = alps?.releaseAll() {
        outcome = deliver(bytes, timestampNanoseconds)
      }
      switch controller.replugged(port) {
      case .failure(let error): return .failure(error)
      case .success(let now): return .success(now == kind ? outcome : .replaced(now: now))
      }
    }
  }

  /// After the system slept: nothing is known to be held any more, and a
  /// half-read packet is not finished by what comes next. The port device
  /// and its stick each release what they were reporting: one sleep can
  /// otherwise leave a button down after every touch contact was lifted.
  public mutating func resumed(timestampNanoseconds: UInt64) -> PS2ByteOutcome {
    var outcome = PS2ByteOutcome.absorbed
    if case .report(let bytes)? = mouse.releaseAll() {
      outcome = Self.merging(outcome, deliver(bytes, timestampNanoseconds))
    }
    if case .report(let bytes)? = stickMouse?.releaseAll() {
      outcome = Self.merging(outcome, deliverStick(bytes, timestampNanoseconds))
    }
    if case .report(let bytes)? = touchpad?.releaseAll() {
      outcome = Self.merging(outcome, deliver(bytes, timestampNanoseconds))
    }
    touchpad?.resynchronize()
    if case .report(let bytes)? = elantech?.releaseAll() {
      outcome = Self.merging(outcome, deliver(bytes, timestampNanoseconds))
    }
    elantech?.resynchronize()
    if case .report(let bytes)? = cypress?.releaseAll() {
      outcome = Self.merging(outcome, deliver(bytes, timestampNanoseconds))
    }
    cypress?.resynchronize()
    if case .report(let bytes)? = alps?.releaseAll() {
      outcome = Self.merging(outcome, deliver(bytes, timestampNanoseconds))
    }
    alps?.resynchronize()
    if case .report(let bytes)? = keyboard.releaseAll() {
      outcome = Self.merging(outcome, deliver(bytes, timestampNanoseconds))
    }
    return outcome
  }

  /// The union of two input-delivery outcomes: either ring having a
  /// sleeping reader wakes it.
  private static func merging(_ outcome: PS2ByteOutcome, _ next: PS2ByteOutcome) -> PS2ByteOutcome {
    guard case .delivered(let existing) = outcome else { return next }
    guard case .delivered(let notify) = next else { return outcome }
    return .delivered(notifyPeer: existing || notify)
  }

  private mutating func deliver(_ bytes: [UInt8], _ timestamp: UInt64) -> PS2ByteOutcome {
    switch device.received(bytes, timestampNanoseconds: timestamp) {
    case .success(let notify): .delivered(notifyPeer: notify)
    // A full ring loses the report, as for every input device; the ring
    // marks the loss for its reader.
    case .failure: .absorbed
    }
  }

  private mutating func deliverStick(_ bytes: [UInt8], _ timestamp: UInt64) -> PS2ByteOutcome {
    guard var device = stickDevice.take() else { return .absorbed }
    let outcome = device.received(bytes, timestampNanoseconds: timestamp)
    stickDevice = consume device
    // A full ring loses the report, as for every input device; the ring
    // marks the loss for its reader.
    guard case .success(let notify) = outcome else { return .absorbed }
    return .delivered(notifyPeer: notify)
  }

  /// The stick endpoint's share of `report`: a report written to or read
  /// from the stick rather than the port's own device. Nil when the stick
  /// was never presented. The device is taken out of its optional and put
  /// back around the work — the way the core takes a port's device out of
  /// its table rather than reach into the storage.
  public mutating func sendStick(_ bytes: [UInt8], kind: HIDReportKind)
    -> Result<Void, DriverError>?
  {
    guard var device = stickDevice.take() else { return nil }
    let result = device.send(bytes, kind: kind)
    stickDevice = consume device
    return result
  }

  public mutating func readStick(_ kind: HIDReportKind, reportID: UInt8)
    -> Result<[UInt8], DriverError>?
  {
    guard var device = stickDevice.take() else { return nil }
    let result = device.read(kind, reportID: reportID)
    stickDevice = consume device
    return result
  }
}

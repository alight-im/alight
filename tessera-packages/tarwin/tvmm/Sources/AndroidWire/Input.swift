// Canonical Android input payloads carried in WindowOperation.input messages.
// The guest agent injects these as Linux input events; the wire therefore uses
// the same little-endian type/code/value triple as virtio-input, but adds one
// rule the raw evdev byte stream does not encode: every message is a complete
// atomic update ending in SYN_REPORT. A partial update is never delivered.

public enum AndroidInputEvdev {
  public static let evSyn: UInt16 = 0x00
  public static let evKey: UInt16 = 0x01
  public static let evRel: UInt16 = 0x02
  public static let evAbs: UInt16 = 0x03

  public static let synReport: UInt16 = 0

  public static let relX: UInt16 = 0
  public static let relY: UInt16 = 1
  public static let relHWheel: UInt16 = 6
  public static let relWheel: UInt16 = 8

  public static let absX: UInt16 = 0
  public static let absY: UInt16 = 1
  public static let absMtSlot: UInt16 = 0x2f
  public static let absMtPositionX: UInt16 = 0x35
  public static let absMtPositionY: UInt16 = 0x36
  public static let absMtTrackingId: UInt16 = 0x39

  public static let btnLeft: UInt16 = 0x110
  public static let btnRight: UInt16 = 0x111
  public static let btnMiddle: UInt16 = 0x112
  public static let btnTouch: UInt16 = 0x14a
}

public struct AndroidInputEvent: Equatable, Sendable {
  public static let byteCount = 8

  public let type: UInt16
  public let code: UInt16
  public let value: UInt32

  public init(type: UInt16, code: UInt16, value: UInt32) {
    self.type = type
    self.code = code
    self.value = value
  }

  public init(type: UInt16, code: UInt16, signedValue: Int32) {
    self.init(type: type, code: code, value: UInt32(bitPattern: signedValue))
  }

  public init?(bytes: ArraySlice<UInt8>) {
    guard bytes.count == Self.byteCount else { return nil }
    let start = bytes.startIndex
    type = UInt16(bytes[start]) | UInt16(bytes[start + 1]) << 8
    code = UInt16(bytes[start + 2]) | UInt16(bytes[start + 3]) << 8
    value = UInt32(bytes[start + 4]) | UInt32(bytes[start + 5]) << 8
      | UInt32(bytes[start + 6]) << 16 | UInt32(bytes[start + 7]) << 24
  }

  public var bytes: [UInt8] {
    [
      UInt8(type & 255), UInt8(type >> 8), UInt8(code & 255), UInt8(code >> 8),
      UInt8(value & 255), UInt8((value >> 8) & 255), UInt8((value >> 16) & 255),
      UInt8(value >> 24),
    ]
  }

  public var isReportBoundary: Bool {
    type == AndroidInputEvdev.evSyn && code == AndroidInputEvdev.synReport && value == 0
  }

  public static var reportBoundary: AndroidInputEvent {
    AndroidInputEvent(type: AndroidInputEvdev.evSyn, code: AndroidInputEvdev.synReport, value: 0)
  }
}

/// One atomic host-input update. Empty updates have no input meaning and are
/// rejected rather than consuming a sequence position on the ordered channel.
public struct AndroidInputBatch: Equatable, Sendable {
  public static let maximumEvents = WindowMessage.maxPayload / AndroidInputEvent.byteCount

  public let events: [AndroidInputEvent]

  public init?(events: [AndroidInputEvent]) {
    guard events.count > 1, events.count <= Self.maximumEvents,
      events.last?.isReportBoundary == true,
      !events.dropLast().contains(where: { $0.type == AndroidInputEvdev.evSyn })
    else { return nil }
    self.events = events
  }

  public init?(payload: [UInt8]) {
    guard !payload.isEmpty, payload.count <= WindowMessage.maxPayload,
      payload.count % AndroidInputEvent.byteCount == 0
    else { return nil }
    var decoded: [AndroidInputEvent] = []
    decoded.reserveCapacity(payload.count / AndroidInputEvent.byteCount)
    var offset = 0
    while offset < payload.count {
      guard let event = AndroidInputEvent(
        bytes: payload[offset..<(offset + AndroidInputEvent.byteCount)])
      else { return nil }
      decoded.append(event)
      offset += AndroidInputEvent.byteCount
    }
    self.init(events: decoded)
  }

  public var payload: [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(events.count * AndroidInputEvent.byteCount)
    for event in events {
      bytes.append(UInt8(event.type & 255))
      bytes.append(UInt8(event.type >> 8))
      bytes.append(UInt8(event.code & 255))
      bytes.append(UInt8(event.code >> 8))
      bytes.append(UInt8(event.value & 255))
      bytes.append(UInt8((event.value >> 8) & 255))
      bytes.append(UInt8((event.value >> 16) & 255))
      bytes.append(UInt8(event.value >> 24))
    }
    return bytes
  }
}

private func androidInputBatch(_ events: [AndroidInputEvent]) -> AndroidInputBatch? {
  AndroidInputBatch(events: events + [.reportBoundary])
}

/// One type-B multitouch contact update inside one atomic frame. A negative
/// tracking identifier ends the contact in the selected slot; a nonnegative
/// one starts or continues it. Slot and coordinate values are evdev values and
/// are not reinterpreted by the bridge.
public struct AndroidTouchContact: Equatable, Sendable {
  public let slot: UInt32
  public let trackingID: Int32
  public let x: UInt32?
  public let y: UInt32?

  public init(slot: UInt32, trackingID: Int32, x: UInt32?, y: UInt32?) {
    self.slot = slot
    self.trackingID = trackingID
    self.x = x
    self.y = y
  }
}

/// Host-input to evdev-update mapping. MosaicDisplay supplies already-routed
/// per-window input; these constructors only encode that input in the contract
/// the Android agent injects. They do not invent motion, key repeat, contact
/// lifetimes or synchronization events beyond the terminating report boundary.
public enum AndroidInputMapping {
  public static func key(_ code: UInt16, pressed: Bool) -> AndroidInputBatch? {
    androidInputBatch([
      AndroidInputEvent(type: AndroidInputEvdev.evKey, code: code, value: pressed ? 1 : 0)
    ])
  }

  public static func pointerMotion(dx: Int32, dy: Int32) -> AndroidInputBatch? {
    var events: [AndroidInputEvent] = []
    if dx != 0 {
      events.append(
        AndroidInputEvent(type: AndroidInputEvdev.evRel, code: AndroidInputEvdev.relX, signedValue: dx))
    }
    if dy != 0 {
      events.append(
        AndroidInputEvent(type: AndroidInputEvdev.evRel, code: AndroidInputEvdev.relY, signedValue: dy))
    }
    guard !events.isEmpty else { return nil }
    return androidInputBatch(events)
  }

  public static func pointerWheel(vertical: Int32, horizontal: Int32) -> AndroidInputBatch? {
    var events: [AndroidInputEvent] = []
    if vertical != 0 {
      events.append(
        AndroidInputEvent(
          type: AndroidInputEvdev.evRel, code: AndroidInputEvdev.relWheel, signedValue: vertical))
    }
    if horizontal != 0 {
      events.append(
        AndroidInputEvent(
          type: AndroidInputEvdev.evRel, code: AndroidInputEvdev.relHWheel, signedValue: horizontal))
    }
    guard !events.isEmpty else { return nil }
    return androidInputBatch(events)
  }

  public static func pointerButton(_ button: UInt16, pressed: Bool) -> AndroidInputBatch? {
    androidInputBatch([
      AndroidInputEvent(type: AndroidInputEvdev.evKey, code: button, value: pressed ? 1 : 0)
    ])
  }

  public static func absoluteTablet(x: UInt32, y: UInt32, touching: Bool) -> AndroidInputBatch? {
    androidInputBatch([
      AndroidInputEvent(type: AndroidInputEvdev.evAbs, code: AndroidInputEvdev.absX, value: x),
      AndroidInputEvent(type: AndroidInputEvdev.evAbs, code: AndroidInputEvdev.absY, value: y),
      AndroidInputEvent(
        type: AndroidInputEvdev.evKey, code: AndroidInputEvdev.btnTouch, value: touching ? 1 : 0),
    ])
  }

  /// Encode one type-B frame. The fixed 64-contact bound is a machine
  /// resource envelope; the wider message-payload limit remains enforced by
  /// AndroidInputBatch itself.
  public static func multitouch(_ contacts: [AndroidTouchContact]) -> AndroidInputBatch? {
    guard !contacts.isEmpty, contacts.count <= 64 else { return nil }
    var seen = Set<UInt32>()
    var events: [AndroidInputEvent] = []
    for contact in contacts {
      guard contact.slot <= UInt32(Int32.max), contact.trackingID >= -1,
        seen.insert(contact.slot).inserted
      else {
        return nil
      }
      events.append(
        AndroidInputEvent(
          type: AndroidInputEvdev.evAbs, code: AndroidInputEvdev.absMtSlot, value: contact.slot))
      events.append(
        AndroidInputEvent(
          type: AndroidInputEvdev.evAbs, code: AndroidInputEvdev.absMtTrackingId,
          signedValue: contact.trackingID))
      if let x = contact.x {
        events.append(
          AndroidInputEvent(
            type: AndroidInputEvdev.evAbs, code: AndroidInputEvdev.absMtPositionX, value: x))
      }
      if let y = contact.y {
        events.append(
          AndroidInputEvent(
            type: AndroidInputEvdev.evAbs, code: AndroidInputEvdev.absMtPositionY, value: y))
      }
    }
    return androidInputBatch(events)
  }
}

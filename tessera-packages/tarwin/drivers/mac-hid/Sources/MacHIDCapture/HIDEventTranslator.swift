import AppKit
import Darwin
import HostedDeviceWire
import TarwinArchHosted

public enum HIDKeycodes {
  private static let table: [UInt8] = [
      4,22,7,9,11,10,29,27,6,25,0,5,20,26,8,21,
      28,23,30,31,32,33,35,34,46,38,36,45,37,39,48,18,
      24,47,12,19,40,15,13,52,14,51,49,54,56,17,16,55,
      43,44,53,42,0,41,231,227,225,57,226,224,229,230,228,0,
      108,99,0,85,0,87,0,83,0,0,0,84,88,0,86,109,
      110,103,98,89,90,91,92,93,94,95,111,96,97,137,135,133,
      62,63,64,60,65,66,145,68,144,104,107,105,0,67,0,69,
      0,106,73,74,75,76,61,77,59,78,58,80,79,81,82,
    ]
  public static func usage(for key: UInt16) -> UInt8? {
    guard Int(key) < table.count, table[Int(key)] != 0 else { return nil }
    return table[Int(key)]
  }
}

/// The Consumer-page controls exposed as bits 0...14 of the two-byte
/// consumer report, in report order. Bit 15 is reserved zero.
public enum HIDConsumerControl {
  public static let bitOrder: [UInt16] = [
    0x30, 0x6f, 0x70, 0x79, 0x7a, 0x35, 0xe2, 0xe9,
    0xea, 0xcd, 0xb5, 0xb6, 0xb3, 0xb4, 0xb8,
  ]

  /// Map an NX special key number to its report bit. These are the media,
  /// display brightness, keyboard illumination, power and eject keys delivered
  /// in system-defined subtype-8 events.
  public static func bit(forNXKey key: Int) -> UInt16? {
    switch key {
    case 6: return 1 << 0       // power
    case 2: return 1 << 1       // display brightness up
    case 3: return 1 << 2       // display brightness down
    case 21: return 1 << 3      // keyboard illumination up
    case 22: return 1 << 4      // keyboard illumination down
    case 23: return 1 << 5      // keyboard illumination toggle
    case 7: return 1 << 6       // mute
    case 0: return 1 << 7       // volume up
    case 1: return 1 << 8       // volume down
    case 16: return 1 << 9      // play/pause
    case 17: return 1 << 10     // next track
    case 18: return 1 << 11     // previous track
    case 19: return 1 << 12     // fast forward
    case 20: return 1 << 13     // rewind
    case 14: return 1 << 14     // eject
    default: return nil
    }
  }

  /// Subtype-8 data1 carries the special key in its high half-word and the
  /// key state in the high byte of its low half-word; state 0x0a is down.
  public static func press(data1: Int) -> (key: Int, pressed: Bool)? {
    let key = (data1 >> 16) & 0xffff
    guard bit(forNXKey: key) != nil else { return nil }
    let state = (data1 & 0xff00) >> 8
    return (key, state == 0x0a)
  }
}

/// One AppKit-independent snapshot of an indirect touch. The identity is the
/// NSCopying object Apple supplies for the touch lifetime; tests can therefore
/// exercise the same equality contract without constructing private NSTouch
/// instances.
struct HIDTouchSample {
  let identity: any NSCopying & NSObjectProtocol
  let x, y: Double
  let phase: NSTouch.Phase
  let resting: Bool
}

private struct HIDTouchContact {
  var identity: (any NSCopying & NSObjectProtocol)?
  var x: UInt16 = 0
  var y: UInt16 = 0
  var present = false
  var confident = false
}

@MainActor public final class HIDEventTranslator {
  public var onLEDs: ((UInt8) -> Void)?
  public private(set) var focused = false
  private let channel: any HostedDeviceChannel
  private var held: InlineArray<256, Bool> = .init(repeating: false)
  private var modifiers: UInt8 = 0
  private var buttons: UInt8 = 0
  private var sequence: UInt64 = 0
  private var tabletInRange = false
  private var tabletInverted = false
  private var consumer: UInt16 = 0
  private var touchContacts: InlineArray<10, HIDTouchContact> = .init(repeating: HIDTouchContact())
  public init(channel: any HostedDeviceChannel) {
    self.channel = channel
  }
  public static func nowNs() -> UInt64 {
    clock.monotonicNanos()
  }
  private static let clock = HostClock()
  public func receive(_ bytes: UnsafeRawBufferPointer) {
    guard let frame = FrameView(bytes), frame.family == 1, frame.kind == HIDKind.leds,
      frame.payload.count == 1 else { return }
    onLEDs?(frame.payload[0])
  }
  public func setFocused(_ value: Bool, timestampNs: UInt64? = nil) {
    if focused && !value {
      for i in 0..<256 { held[i] = false }
      modifiers = 0; buttons = 0; consumer = 0
      keyboard(timestampNs ?? Self.nowNs())
      emit(HIDKind.pointer, size: 17, time: timestampNs ?? Self.nowNs()) { _ in }
      tabletInRange = false
      tabletInverted = false
      emit(HIDKind.tablet, size: 13, time: timestampNs ?? Self.nowNs()) { _ in }
      clearTouches()
      emitTouch(time: timestampNs ?? Self.nowNs())
      emit(HIDKind.consumer, size: 2, time: timestampNs ?? Self.nowNs()) { _ in }
    }
    focused = value
  }
  private func emit(_ kind: UInt16, size: Int, flags: UInt16 = 0, time: UInt64,
    fill: (UnsafeMutableRawBufferPointer) -> Void) {
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { payload in
      payload.initialize(repeating: 0)
      let p = UnsafeMutableRawBufferPointer(rebasing: UnsafeMutableRawBufferPointer(payload)[..<size])
      fill(p)
      withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 96) { storage in
        let out = UnsafeMutableRawBufferPointer(storage)
        sequence &+= 1
        if let count = FrameView.encode(family: 1, kind: kind, flags: flags,
          sequence: sequence, timestampNs: time, payload: UnsafeRawBufferPointer(p), into: out) {
          channel.send(frame: UnsafeRawBufferPointer(rebasing: out[..<count]))
        }
      }
    }
  }
  private func clearTouches() {
    for index in 0..<10 { touchContacts[index] = HIDTouchContact() }
  }

  /// Encode the fixed ten-slot touchpad report. Bit zero of each slot's first
  /// byte is Confidence, bit one is Tip Switch, and bits two through seven
  /// carry the slot-stable contact identifier. Absent slots are zero. Scan time
  /// wraps as a UInt16 in the descriptor's 100 microsecond units.
  private func emitTouch(time: UInt64) {
    emit(HIDKind.touch, size: 53, time: time) { p in
      var active = 0
      for slot in 0..<10 {
        let contact = touchContacts[slot]
        guard contact.identity != nil else { continue }
        let base = slot * 5
        p[base] = UInt8(slot + 1) << 2 | (contact.present ? 2 : 0) | (contact.confident ? 1 : 0)
        Wire.write(UInt64(contact.x), to: p, at: base + 1, width: 2)
        Wire.write(UInt64(contact.y), to: p, at: base + 3, width: 2)
        if contact.present { active += 1 }
      }
      Wire.write((time / 100_000) & 0xffff, to: p, at: 50, width: 2)
      p[52] = UInt8(active)
    }
  }

  /// Apply the touch samples carried by one event. AppKit identities are stable
  /// for a touch lifetime but may be copied, so slots are compared with `isEqual`.
  /// The scan is bounded by the hardware/report maximum of ten contacts and
  /// performs no allocation or growth with event history. Resting is a present
  /// but unconfident contact state rather than a lifetime or tip end, so it
  /// keeps its identity for a later active transition. Any end or cancellation
  /// emits one final tip-up report before releasing the slot, regardless of the
  /// last resting state.
  func touchReport(_ samples: [HIDTouchSample], time: UInt64) {
    var terminal: UInt16 = 0
    for sample in samples {
      var slot: Int?
      for index in 0..<10 {
        if touchContacts[index].identity?.isEqual(sample.identity) == true {
          slot = index
          break
        }
      }
      if slot == nil {
        for index in 0..<10 where touchContacts[index].identity == nil {
          slot = index
          break
        }
      }
      guard let index = slot else { continue }
      var contact = touchContacts[index]
      contact.identity = sample.identity
      contact.x = UInt16(normalized(sample.x))
      // AppKit's indirect-surface origin is lower-left, while Tarwin's
      // digitizer contract uses the same top-down Y direction as the native
      // touchpad translators. Invert the normalized fraction before rounding
      // so clamping still spans the complete u16 range symmetrically.
      contact.y = UInt16(normalized(1 - sample.y))
      let ended = sample.phase.contains(.ended)
      let cancelled = sample.phase.contains(.cancelled)
      contact.present = !ended && !cancelled
      contact.confident = contact.present && !sample.resting
      touchContacts[index] = contact
      if cancelled || ended { terminal |= UInt16(1 << index) }
    }
    emitTouch(time: time)
    for index in 0..<10 where terminal & UInt16(1 << index) != 0 {
      touchContacts[index] = HIDTouchContact()
    }
  }

  private func consumerReport(_ time: UInt64) {
    emit(HIDKind.consumer, size: 2, time: time) { p in
      Wire.write(UInt64(consumer), to: p, at: 0, width: 2)
    }
  }
  private func keyboard(_ time: UInt64) {
    emit(HIDKind.keyboard, size: 8, time: time) { p in
      p[0] = modifiers
      var count = 0
      for i in 0..<224 where held[i] {
        if count < 6 { p[2 + count] = UInt8(i) }; count += 1
      }
      if count > 6 { for i in 2..<8 { p[i] = 1 } }
    }
  }
  private func signed(_ value: Double) -> UInt64 {
    UInt64(UInt16(bitPattern: Int16(value.isFinite ? max(-32768, min(32767, value.rounded())) : 0)))
  }
  private func normalized(_ value: Double) -> UInt64 {
    UInt64(value.isFinite ? max(0, min(65535, (value * 65535).rounded())) : 0)
  }
  private func fixed(_ value: Double) -> UInt64 {
    UInt64(UInt32(bitPattern: Int32(value.isFinite
      ? max(Double(Int32.min), min(Double(Int32.max), (value * 65536).rounded())) : 0)))
  }
  /// Switch bits of the version-1 tablet report. Bit 1 remains In Range for
  /// compatibility with the original hosted wire; the other digitizer switch
  /// usages follow in the bits declared by the report descriptor.
  static func tabletFlags(
    isPoint: Bool, inRange: Bool, pressure: Float, buttonMask: NSEvent.ButtonMask,
    inverted: Bool
  ) -> UInt8 {
    var flags: UInt8 = inRange ? 2 : 0
    if isPoint {
      if buttonMask.contains(.penTip) || pressure > 0 { flags |= 1 }
      if buttonMask.contains(.penLowerSide) { flags |= 4 }
      if buttonMask.contains(.penUpperSide) { flags |= 8 }
    }
    if inverted { flags |= 0x30 }
    return flags
  }
  private func syncModifiers(_ flags: NSEvent.ModifierFlags) {
    for (flag, left, right) in [(NSEvent.ModifierFlags.control, UInt8(1), UInt8(16)),
      (.shift, 2, 32), (.option, 4, 64), (.command, 8, 128)] {
      if !flags.contains(flag) { modifiers &= ~(left | right) }
      else if modifiers & (left | right) == 0 { modifiers |= left }
    }
  }
  /// Emit one tablet frame after proximity state has been applied. macOS
  /// reports the eraser end only as proximity's pointing-device type; points
  /// that follow it therefore use the inversion retained here.
  func tabletReport(
    isPoint: Bool, x: UInt64, y: UInt64, pressure: Float, tiltX: Double, tiltY: Double,
    rotation: Float, buttonMask: NSEvent.ButtonMask,
    proximityType: NSEvent.PointingDeviceType, enteringProximity: Bool, time: UInt64
  ) {
    let inverted: Bool
    if isPoint {
      tabletInRange = true
      inverted = tabletInverted
    } else {
      tabletInRange = enteringProximity
      inverted = proximityType == .eraser
      tabletInverted = enteringProximity && inverted
    }
    emit(HIDKind.tablet, size: 13, time: time) { p in
      p[0] = Self.tabletFlags(
        isPoint: isPoint, inRange: tabletInRange, pressure: pressure,
        buttonMask: buttonMask, inverted: inverted)
      Wire.write(x, to: p, at: 1, width: 2); Wire.write(y, to: p, at: 3, width: 2)
      if isPoint {
        Wire.write(normalized(Double(pressure)), to: p, at: 5, width: 2)
        Wire.write(signed(tiltX), to: p, at: 7, width: 2)
        Wire.write(signed(tiltY), to: p, at: 9, width: 2)
        let twist = rotation.isFinite ? max(0, min(360, rotation)) : 0
        Wire.write(UInt64(twist), to: p, at: 11, width: 2)
      }
    }
  }
  /// Translate one host event. `location` is the event position in the same
  /// coordinate system as `windowSize`; nil uses the event's window location.
  /// Scanout views pass a view-local position so an output embedded below the
  /// window origin does not shift every absolute pointer report.
  public func translate(
    _ event: NSEvent, windowSize: CGSize, location: CGPoint? = nil, timestampNs: UInt64? = nil
  ) {
    guard focused else { return }
    let time = timestampNs ?? Self.nowNs()
    let point = location ?? event.locationInWindow
    let x = normalized(windowSize.width > 0 ? point.x / windowSize.width : 0)
    let y = normalized(windowSize.height > 0 ? point.y / windowSize.height : 0)
    switch event.type {
    case .keyDown, .keyUp:
      guard let usage = HIDKeycodes.usage(for: event.keyCode) else { return }
      syncModifiers(event.modifierFlags)
      held[Int(usage)] = event.type == .keyDown
      keyboard(time)
    case .flagsChanged:
      if let usage = HIDKeycodes.usage(for: event.keyCode), usage >= 0xe0 {
        let bit = UInt8(1 << (usage - 0xe0))
        let flag: NSEvent.ModifierFlags = switch usage {
        case 0xe0,0xe4: .control
        case 0xe1,0xe5: .shift
        case 0xe2,0xe6: .option
        default: .command
        }
        if event.modifierFlags.contains(flag) { modifiers ^= bit }
        else { modifiers &= ~(bit | (usage < 0xe4 ? bit << 4 : bit >> 4)) }
      }
      if event.keyCode == 57 {
        held[57] = true; keyboard(time); held[57] = false
      }
      keyboard(time)
    case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
         .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
         .scrollWheel:
      if [.leftMouseDown,.rightMouseDown,.otherMouseDown,.leftMouseUp,.rightMouseUp,.otherMouseUp].contains(event.type),
        event.buttonNumber >= 0, event.buttonNumber < 5 {
        let bit = UInt8(1 << event.buttonNumber)
        if [.leftMouseDown,.rightMouseDown,.otherMouseDown].contains(event.type) { buttons |= bit }
        else { buttons &= ~bit }
      }
      let scroll = event.type == .scrollWheel
      emit(HIDKind.pointer, size: 17, flags: scroll && event.hasPreciseScrollingDeltas ? 1 : 0, time: time) { p in
        p[0] = buttons
        Wire.write(signed(scroll ? 0 : event.deltaX), to: p, at: 1, width: 2)
        Wire.write(signed(scroll ? 0 : event.deltaY), to: p, at: 3, width: 2)
        Wire.write(fixed(scroll ? event.scrollingDeltaY : 0), to: p, at: 5, width: 4)
        Wire.write(fixed(scroll ? event.scrollingDeltaX : 0), to: p, at: 9, width: 4)
        Wire.write(x, to: p, at: 13, width: 2); Wire.write(y, to: p, at: 15, width: 2)
      }
    case .mouseCancelled:
      // Cancellation replaces every missing mouse-up for the cancelled stream.
      // The wire has no cancellation subtype, so release the host button state
      // in place; without held buttons there is no guest-visible transition.
      guard buttons != 0 else { return }
      buttons = 0
      emit(HIDKind.pointer, size: 17, time: time) { p in
        Wire.write(x, to: p, at: 13, width: 2); Wire.write(y, to: p, at: 15, width: 2)
      }
    case .magnify, .rotate, .swipe, .smartMagnify:
      emit(HIDKind.gesture, size: 17, time: time) { p in
        p[0] = event.type == .magnify ? 1 : event.type == .rotate ? 2 : event.type == .swipe ? 3 : 4
        let values = (event.type == .magnify ? Double(event.magnification) : event.type == .rotate ? Double(event.rotation) : event.deltaX, event.deltaY)
        for (offset, value) in [(1, values.0), (5, values.1)] {
          let fixed = Int32(value.isFinite ? max(Double(Int32.min), min(Double(Int32.max), value * 65536)) : 0)
          Wire.write(UInt64(UInt32(bitPattern: fixed)), to: p, at: offset, width: 4)
        }
        Wire.write(UInt64(event.phase.rawValue), to: p, at: 9, width: 4)
        Wire.write(UInt64(event.momentumPhase.rawValue), to: p, at: 13, width: 4)
      }
    case .pressure:
      // Force Touch pressure gestures carry magnitude, the fractional approach
      // toward the next stage, and the integer stage; momentum has no meaning.
      emit(HIDKind.gesture, size: 17, time: time) { p in
        p[0] = 5
        Wire.write(fixed(Double(event.pressure)), to: p, at: 1, width: 4)
        Wire.write(fixed(Double(event.stageTransition)), to: p, at: 5, width: 4)
        Wire.write(UInt64(UInt32(clamping: event.stage)), to: p, at: 9, width: 4)
      }
    case .gesture:
      // Indirect trackpad contacts arrive as NSEventTypeGesture. Unlike the
      // positional pointer frames above, these coordinates belong to the touch
      // surface itself; converting them through the scanout window would invent
      // a direct-touch relationship macOS does not report.
      let samples = event.touches(matching: .any, in: nil).map {
        HIDTouchSample(
          identity: $0.identity, x: $0.normalizedPosition.x,
          y: $0.normalizedPosition.y, phase: $0.phase, resting: $0.isResting)
      }
      // A type-29 event with no touches carries no lifecycle transition;
      // emitting here would only repeat the current state as input noise.
      guard !samples.isEmpty else { return }
      touchReport(samples, time: time)
    case .systemDefined:
      guard event.subtype.rawValue == 8,
        let press = HIDConsumerControl.press(data1: event.data1),
        let bit = HIDConsumerControl.bit(forNXKey: press.key)
      else { return }
      let before = consumer
      if press.pressed { consumer |= bit } else { consumer &= ~bit }
      if consumer != before { consumerReport(time) }
    case .tabletPoint, .tabletProximity:
      let isPoint = event.type == .tabletPoint
      tabletReport(
        isPoint: isPoint, x: x, y: y, pressure: isPoint ? event.pressure : 0,
        tiltX: isPoint ? event.tilt.x * 90 : 0, tiltY: isPoint ? event.tilt.y * 90 : 0,
        rotation: isPoint ? event.rotation : 0,
        buttonMask: isPoint ? event.buttonMask : [],
        proximityType: isPoint ? .unknown : event.pointingDeviceType,
        enteringProximity: isPoint || event.isEnteringProximity, time: time)
    default: break
    }
  }
}

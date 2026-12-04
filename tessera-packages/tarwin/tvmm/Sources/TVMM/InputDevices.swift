// The input devices of a machine (§24.3 virtio-input, VM-062): what each of
// the four kinds says it is, the bounded queue of events between the VM's
// input router and a device, and the messages the router and the machine
// exchange. Events are the wire's `virtio_input_event`; nothing here makes
// one up: what a guest reads is what its router sent, in the order it was
// sent.

/// The kinds of input device a machine has.
public enum TvmmInputKind: UInt8, CaseIterable, Sendable {
  case keyboard = 1
  case pointer = 2
  case tablet = 3
  case touch = 4

  /// The name a configuration and a command line use.
  public var name: String {
    switch self {
    case .keyboard: return "keyboard"
    case .pointer: return "pointer"
    case .tablet: return "tablet"
    case .touch: return "touch"
    }
  }

  public init?(name: String) {
    guard let kind = Self.allCases.first(where: { $0.name == name }) else { return nil }
    self = kind
  }
}

/// The event types and codes of the Linux input wire that the devices use.
public enum TvmmInputCode {
  public static let synchronization: UInt16 = 0x00
  public static let key: UInt16 = 0x01
  public static let relative: UInt16 = 0x02
  public static let absolute: UInt16 = 0x03
  public static let led: UInt16 = 0x11
  public static let repeating: UInt16 = 0x14

  public static let buttonLeft: UInt16 = 0x110
  public static let buttonTouch: UInt16 = 0x14a
  public static let relativeX: UInt16 = 0x00
  public static let relativeY: UInt16 = 0x01
  public static let relativeHorizontalWheel: UInt16 = 0x06
  public static let relativeWheel: UInt16 = 0x08
  public static let relativeWheelFine: UInt16 = 0x0b
  public static let relativeHorizontalWheelFine: UInt16 = 0x0c
  public static let absoluteX: UInt16 = 0x00
  public static let absoluteY: UInt16 = 0x01
  public static let touchSlot: UInt16 = 0x2f
  public static let touchX: UInt16 = 0x35
  public static let touchY: UInt16 = 0x36
  public static let touchContact: UInt16 = 0x39

  /// The event that ends an update.
  public static var report: VirtioInputEvent { VirtioInputEvent(type: 0, code: 0, value: 0) }
}

private func inputBits(_ codes: some Sequence<UInt16>) -> [UInt8] {
  var bits = [UInt8](repeating: 0, count: 128)
  for code in codes where code < 1024 { bits[Int(code >> 3)] |= 1 << UInt8(code & 7) }
  return bits
}

extension TvmmInputKind {
  /// The largest coordinate of the tablet and of a touch contact: the
  /// router scales the surface it routes from onto 0 through this.
  public static let absoluteMaximum: UInt32 = 32767
  /// How many contacts the touch device follows at once.
  public static let touchSlots: UInt32 = 10

  /// What the device of this kind tells its driver it is.
  public var description: VirtioInputDescription {
    typealias Code = TvmmInputCode
    let buttons = Code.buttonLeft...(Code.buttonLeft + 4)
    let wheels = [
      Code.relativeHorizontalWheel, Code.relativeWheel, Code.relativeWheelFine,
      Code.relativeHorizontalWheelFine,
    ]
    let span = VirtioInputAbsInfo(
      minimum: 0, maximum: Self.absoluteMaximum, fuzz: 0, flat: 0, resolution: 0)
    let title: String
    var properties: [UInt16] = []
    var events: [UInt8: [UInt8]] = [:]
    var axes: [UInt8: VirtioInputAbsInfo] = [:]
    switch self {
    case .keyboard:
      title = "Tessera Keyboard"
      // Every key of a full keyboard; the guest repeats a held key itself.
      events[UInt8(Code.key)] = inputBits(1...248)
      events[UInt8(Code.led)] = inputBits(0...2)
      events[UInt8(Code.repeating)] = inputBits(0...1)
    case .pointer:
      title = "Tessera Pointer"
      events[UInt8(Code.key)] = inputBits(buttons)
      events[UInt8(Code.relative)] = inputBits([Code.relativeX, Code.relativeY] + wheels)
    case .tablet:
      title = "Tessera Tablet"
      events[UInt8(Code.key)] = inputBits(buttons)
      events[UInt8(Code.relative)] = inputBits(wheels)
      events[UInt8(Code.absolute)] = inputBits([Code.absoluteX, Code.absoluteY])
      axes[UInt8(Code.absoluteX)] = span
      axes[UInt8(Code.absoluteY)] = span
    case .touch:
      title = "Tessera Touch"
      properties = [1]  // a direct device: contacts are where they show
      events[UInt8(Code.key)] = inputBits([Code.buttonTouch])
      events[UInt8(Code.absolute)] = inputBits([
        Code.touchSlot, Code.touchX, Code.touchY, Code.touchContact,
      ])
      axes[UInt8(Code.touchSlot)] = VirtioInputAbsInfo(
        minimum: 0, maximum: Self.touchSlots - 1, fuzz: 0, flat: 0, resolution: 0)
      axes[UInt8(Code.touchX)] = span
      axes[UInt8(Code.touchY)] = span
      axes[UInt8(Code.touchContact)] = VirtioInputAbsInfo(
        minimum: 0, maximum: 65535, fuzz: 0, flat: 0, resolution: 0)
    }
    return VirtioInputDescription(
      name: Array(title.utf8), serial: Array("tvmm-\(name)".utf8),
      ids: VirtioInputIDs(bustype: 0x06, vendor: 0x1af4, product: UInt16(rawValue), version: 1),
      properties: inputBits(properties), eventBits: events, absoluteAxes: axes)!
  }
}

/// The events a router sent for one device and the device has not given
/// its driver yet. An update (the events of one change, ended by the
/// report event) is admitted whole or not at all, and only when every
/// event in it is one the device said it has; the driver takes events in
/// the order they were admitted, as many at a time as it has room for.
/// Admitting and draining cost what they move, whatever passed before.
public struct TvmmInputQueue {
  /// The most events one update has.
  public static let updateLimit = 128
  /// How many events the queue holds: at least one update.
  public let capacity: Int
  /// Per event type a router may send, the codes the device has.
  private let codes: [UInt16: [UInt8]]
  private var events: [VirtioInputEvent] = []
  private var first = 0

  public enum Admission: Equatable, Sendable { case queued, full, refused }

  public init?(description: VirtioInputDescription, capacity: Int = 1024) {
    guard capacity >= Self.updateLimit else { return nil }
    self.capacity = capacity
    var codes: [UInt16: [UInt8]] = [:]
    for type in [TvmmInputCode.key, TvmmInputCode.relative, TvmmInputCode.absolute] {
      if let bits = description.eventBits[UInt8(type)] { codes[type] = bits }
    }
    self.codes = codes
  }

  public var count: Int { events.count - first }
  /// Whether an update of any admissible length has room.
  public var hasRoom: Bool { count + Self.updateLimit <= capacity }

  private func has(_ event: VirtioInputEvent) -> Bool {
    guard event.code < 1024, let bits = codes[event.type] else { return false }
    return bits[Int(event.code >> 3)] & (1 << UInt8(event.code & 7)) != 0
  }

  /// Whether `update` is one the device takes: events it has, then the
  /// report event, and no other event of that type.
  public func admits(_ update: [VirtioInputEvent]) -> Bool {
    guard update.count >= 2, update.count <= Self.updateLimit,
      update[update.count - 1] == TvmmInputCode.report
    else { return false }
    return update.dropLast().allSatisfy(has)
  }

  public mutating func admit(_ update: [VirtioInputEvent]) -> Admission {
    guard admits(update) else { return .refused }
    guard count + update.count <= capacity else { return .full }
    events.append(contentsOf: update)
    return .queued
  }

  /// The next events, at most `limit` of them.
  public mutating func drain(limit: Int) -> [VirtioInputEvent] {
    let taken = min(max(limit, 0), count)
    guard taken > 0 else { return [] }
    let result = Array(events[first..<first + taken])
    first += taken
    if first == events.count {
      events.removeAll(keepingCapacity: true)
      first = 0
    } else if first >= capacity {
      events.removeFirst(first)
      first = 0
    }
    return result
  }

  public mutating func removeAll() {
    events.removeAll(keepingCapacity: true)
    first = 0
  }

  /// What is queued, for a stopped machine's state: the rest of an update
  /// the driver has part of is given to it after a restore.
  public func encodeState() -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(count * 8)
    for event in events[first...] { bytes.append(contentsOf: event.bytes) }
    return bytes
  }

  /// Install such a state into an empty queue. False, with nothing
  /// installed, unless it is what a queue of this device could hold.
  public mutating func restoreState(_ bytes: [UInt8]) -> Bool {
    guard count == 0, bytes.count % 8 == 0, bytes.count / 8 <= capacity else { return false }
    var restored: [VirtioInputEvent] = []
    restored.reserveCapacity(bytes.count / 8)
    var run = 0
    for offset in stride(from: 0, to: bytes.count, by: 8) {
      guard let event = VirtioInputEvent(bytes: Array(bytes[offset..<offset + 8])) else {
        return false
      }
      if event == TvmmInputCode.report {
        run = 0
      } else {
        run += 1
        guard has(event), run < Self.updateLimit else { return false }
      }
      restored.append(event)
    }
    guard run == 0 else { return false }
    events = restored
    first = 0
    return true
  }
}

/// A message between a machine and its input router: eight bytes that
/// name the device (its kind, then zeroes), then whole events. From the
/// router it is one update for that device; from the machine it is what
/// the guest's driver set on the device (a keyboard's lights).
public enum TvmmInputMessage {
  public static let headerBytes = 8
  public static let limit = headerBytes + 8 * TvmmInputQueue.updateLimit

  public static func encode(_ kind: TvmmInputKind, _ events: [VirtioInputEvent]) -> [UInt8] {
    var bytes: [UInt8] = [kind.rawValue, 0, 0, 0, 0, 0, 0, 0]
    bytes.reserveCapacity(headerBytes + events.count * 8)
    for event in events { bytes.append(contentsOf: event.bytes) }
    return bytes
  }

  public static func decode(_ bytes: [UInt8]) -> (kind: TvmmInputKind, events: [VirtioInputEvent])? {
    guard bytes.count > headerBytes, bytes.count <= limit, (bytes.count - headerBytes) % 8 == 0,
      let kind = TvmmInputKind(rawValue: bytes[0]), bytes[1..<headerBytes].allSatisfy({ $0 == 0 })
    else { return nil }
    var events: [VirtioInputEvent] = []
    events.reserveCapacity((bytes.count - headerBytes) / 8)
    for offset in stride(from: headerBytes, to: bytes.count, by: 8) {
      guard let event = VirtioInputEvent(bytes: Array(bytes[offset..<offset + 8])) else {
        return nil
      }
      events.append(event)
    }
    return (kind, events)
  }
}

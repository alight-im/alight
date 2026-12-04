// Modern virtio-input (device type 18). Two split queues share no state:
// the event queue carries device-written input events toward the driver,
// the status queue carries driver-written events (LEDs, force feedback)
// toward the device. The transport supplies little-endian reads and writes;
// the caller resolves direction-limited DMA grants and keeps them pinned
// until each completion. Device input is untrusted: a completion reports
// bytes, never structure, so every event is decoded from exact bytes with
// trailing partial records dropped rather than interpreted.

/// virtio-input device type number.
public let virtioInputDeviceID: UInt16 = 18

/// One input event record: 8 bytes, little-endian type, code and value.
/// The encoding is the virtio-input wire encoding; meaning (EV_KEY,
/// input-event codes) belongs to the input subsystem that consumes these.
public struct InputEvent: Equatable, Sendable {
  public let type: UInt16
  public let code: UInt16
  public let value: UInt32

  public init(type: UInt16, code: UInt16, value: UInt32) {
    self.type = type
    self.code = code
    self.value = value
  }

  public init?(bytes: [UInt8]) {
    guard bytes.count == 8 else { return nil }
    type = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
    code = UInt16(bytes[2]) | UInt16(bytes[3]) << 8
    value =
      UInt32(bytes[4]) | UInt32(bytes[5]) << 8 | UInt32(bytes[6]) << 16 | UInt32(bytes[7]) << 24
  }

  public var bytes: [UInt8] {
    [
      UInt8(truncatingIfNeeded: type), UInt8(truncatingIfNeeded: type >> 8),
      UInt8(truncatingIfNeeded: code), UInt8(truncatingIfNeeded: code >> 8),
      UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
      UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24),
    ]
  }
}

/// Decode every complete event record in a device-written completion.
/// `written` is the byte count the device reported for the buffer; it is
/// clamped to the buffer's own length before use because the device is
/// untrusted, and any trailing bytes short of a full 8-byte record are not
/// an event.
public func decodeInputEvents(written: UInt32, bufferBytes: UInt32, read: (Int) -> UInt8)
  -> [InputEvent]
{
  let usable = min(written, bufferBytes)
  let count = Int(usable / 8)
  var events: [InputEvent] = []
  events.reserveCapacity(count)
  for index in 0..<count {
    let base = index * 8
    let record = (0..<8).map { read(base + $0) }
    if let event = InputEvent(bytes: record) { events.append(event) }
  }
  return events
}

/// Minimal UTF-8 validation for device-supplied strings: scalar values
/// only, no overlong encodings, no surrogates, no truncation.
private func isValidUTF8(_ bytes: [UInt8]) -> Bool {
  var index = 0
  while index < bytes.count {
    let first = bytes[index]
    if first < 0x80 {
      index += 1
      continue
    }
    let length: Int
    var value: UInt32
    if first & 0xe0 == 0xc0 {
      length = 2
      value = UInt32(first & 0x1f)
    } else if first & 0xf0 == 0xe0 {
      length = 3
      value = UInt32(first & 0x0f)
    } else if first & 0xf8 == 0xf0 {
      length = 4
      value = UInt32(first & 0x07)
    } else {
      return false
    }
    guard index + length <= bytes.count else { return false }
    for offset in 1..<length {
      let continuation = bytes[index + offset]
      guard continuation & 0xc0 == 0x80 else { return false }
      value = (value << 6) | UInt32(continuation & 0x3f)
    }
    let minimum: UInt32 = length == 2 ? 0x80 : length == 3 ? 0x800 : 0x10000
    guard value >= minimum, value <= 0x10ffff, !(0xd800...0xdfff).contains(value) else {
      return false
    }
    index += length
  }
  return true
}

/// The configuration selectors of virtio-input. `select` and `subsel` are
/// write-only command bytes in the device configuration; `size` reports how
/// many union bytes are valid for the last selection.
public enum InputConfigSelect: UInt8, Equatable, Sendable {
  case unset = 0x00
  case name = 0x01
  case serial = 0x02
  case deviceIDs = 0x03
  case propertyBits = 0x10
  case eventBits = 0x11
  case absoluteInfo = 0x12
}

public struct InputDeviceIDs: Equatable, Sendable {
  public let busType: UInt16
  public let vendor: UInt16
  public let product: UInt16
  public let version: UInt16

  public init(busType: UInt16, vendor: UInt16, product: UInt16, version: UInt16) {
    self.busType = busType
    self.vendor = vendor
    self.product = product
    self.version = version
  }
}

public struct InputAbsoluteInfo: Equatable, Sendable {
  public let minimum: UInt32
  public let maximum: UInt32
  public let fuzz: UInt32
  public let flat: UInt32
  public let resolution: UInt32

  public init(minimum: UInt32, maximum: UInt32, fuzz: UInt32, flat: UInt32, resolution: UInt32) {
    self.minimum = minimum
    self.maximum = maximum
    self.fuzz = fuzz
    self.flat = flat
    self.resolution = resolution
  }
}

public enum InputConfigValue: Equatable, Sendable {
  case string(String)
  case ids(InputDeviceIDs)
  case bits([UInt8])
  case absolute(InputAbsoluteInfo)
}

/// The exact outcome of one configuration read. The virtio specification
/// uses size zero for "no information"; a nonzero byte count with the wrong
/// typed shape or invalid string encoding is malformed device evidence,
/// not an absent optional item.
public enum InputConfigReadState: Equatable, Sendable {
  case absent
  case value(InputConfigValue)
  case malformed
}

/// Read one configuration item with absence and malformed device evidence
/// kept distinct. The selector serialization and byte bounds are exactly
/// those of `readInputConfiguration`.
public func readInputConfigurationState(
  item: InputConfigSelect, subselection: UInt8,
  select: (UInt8, UInt8) -> Void, byte: (Int) -> UInt8,
  size: () -> UInt8
) -> InputConfigReadState {
  select(item.rawValue, subselection)
  let length = size()
  guard length <= 128 else { return .malformed }
  let bytes = (0..<Int(length)).map(byte)
  switch item {
  case .unset:
    return .absent
  case .name, .serial:
    guard !bytes.isEmpty else { return .absent }
    // No Foundation here: validate UTF-8 explicitly so malformed device
    // bytes never become a lossy replacement-character string presented to
    // the user as the device's identity.
    guard isValidUTF8(bytes) else { return .malformed }
    return .value(.string(String(decoding: bytes, as: UTF8.self)))
  case .deviceIDs:
    guard !bytes.isEmpty else { return .absent }
    guard bytes.count == 8 else { return .malformed }
    func word(_ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
    return .value(
      .ids(InputDeviceIDs(busType: word(0), vendor: word(2), product: word(4), version: word(6))))
  case .propertyBits, .eventBits:
    guard !bytes.isEmpty else { return .absent }
    return .value(.bits(bytes))
  case .absoluteInfo:
    guard !bytes.isEmpty else { return .absent }
    guard bytes.count == 20 else { return .malformed }
    func dword(_ at: Int) -> UInt32 {
      UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
        | UInt32(bytes[at + 3]) << 24
    }
    return .value(
      .absolute(
        InputAbsoluteInfo(
          minimum: dword(0), maximum: dword(4), fuzz: dword(8), flat: dword(12),
          resolution: dword(16))))
  }
}

/// Read one configuration item. Virtio-input has no configuration
/// generation counter: the driver writes both selector bytes, then reads
/// `size` and exactly that many union bytes. Configuration access is
/// serialized by the caller, so no other selector write can interleave with
/// the read. `select` writes the selector bytes and `byte` reads one union
/// byte. A size above 128 is a device error and is never read out; the
/// union is 128 bytes, so larger sizes have no storage to come from.
/// Zero-size items are valid (an empty name, a feature the device does not
/// have) only where the caller's shape permits them; typed shapes require
/// their exact byte count.
public func readInputConfiguration(
  item: InputConfigSelect, subselection: UInt8,
  select: (UInt8, UInt8) -> Void, byte: (Int) -> UInt8,
  size: () -> UInt8
) -> InputConfigValue? {
  switch readInputConfigurationState(
    item: item, subselection: subselection, select: select, byte: byte, size: size)
  {
  case .value(let value):
    return value
  case .absent:
    // This older convenience interface predates exact absence reporting.
    // Keep its established empty-value representation for strings and
    // bitmaps; typed records remain nil when unsupported.
    switch item {
    case .name, .serial: return .string("")
    case .propertyBits, .eventBits: return .bits([])
    case .unset, .deviceIDs, .absoluteInfo: return nil
    }
  case .malformed:
    return nil
  }
}

/// One virtio input bitmap. Bit n is bit `n % 8` of byte `n / 8`, the same
/// little-endian bit order evdev uses and QEMU emits; the device-supplied
/// byte count is preserved exactly rather than canonicalized.
public struct InputBitmap: Equatable, Sendable {
  public let bytes: [UInt8]

  public init(bytes: [UInt8]) { self.bytes = bytes }

  public func contains(code: UInt16) -> Bool {
    let byteIndex = Int(code / 8)
    guard byteIndex < bytes.count else { return false }
    return bytes[byteIndex] & (UInt8(1) << UInt8(code % 8)) != 0
  }

  /// Every set code in ascending numeric order. The architected 128-byte
  /// union bounds this walk at 1,024 bits.
  public var setCodes: [UInt16] {
    var codes: [UInt16] = []
    for (byteIndex, byte) in bytes.enumerated() where byte != 0 {
      for bit in 0..<8 where byte & (UInt8(1) << UInt8(bit)) != 0 {
        codes.append(UInt16(byteIndex * 8 + bit))
      }
    }
    return codes
  }

  public var hasAnyCode: Bool { bytes.contains { $0 != 0 } }
}

/// The supported codes of one input event type.
public struct InputEventTypeCapability: Equatable, Sendable {
  public let type: UInt8
  public let bitmap: InputBitmap

  public init(type: UInt8, bitmap: InputBitmap) {
    self.type = type
    self.bitmap = bitmap
  }
}

/// Absolute-axis metadata belonging to one supported EV_ABS code.
public struct InputAbsoluteAxis: Equatable, Sendable {
  public let axis: UInt8
  public let info: InputAbsoluteInfo

  public init(axis: UInt8, info: InputAbsoluteInfo) {
    self.axis = axis
    self.info = info
  }
}

/// The bounded device inventory produced during virtio-input device
/// initialization. The transport records exact bitmaps and metadata but
/// deliberately does not interpret input semantics.
public struct InputDeviceInventory: Equatable, Sendable {
  public let name: String?
  public let serial: String?
  public let ids: InputDeviceIDs?
  public let properties: InputBitmap
  public let eventTypes: [InputEventTypeCapability]
  public let absoluteAxes: [InputAbsoluteAxis]

  public init(
    name: String?, serial: String?, ids: InputDeviceIDs?, properties: InputBitmap,
    eventTypes: [InputEventTypeCapability], absoluteAxes: [InputAbsoluteAxis]
  ) {
    self.name = name
    self.serial = serial
    self.ids = ids
    self.properties = properties
    self.eventTypes = eventTypes
    self.absoluteAxes = absoluteAxes
  }
}

public enum InputDiscoveryFailure: Error, Equatable, Sendable {
  /// A selected item had an impossible size, wrong typed shape or invalid
  /// string encoding. The select/subsel pair identifies the exact evidence.
  case malformedConfiguration(select: UInt8, subselection: UInt8)
  /// EV_ABS advertised a code the u8 ABS_INFO subselection cannot name, so
  /// the device contract cannot be represented exactly.
  case indescribableAbsoluteAxis(UInt16)
  /// EV_ABS advertised an axis whose mandatory ABS_INFO item was absent.
  case missingAbsoluteInfo(UInt8)
}

/// Linux evdev, whose device model virtio-input mirrors, numbers event
/// types 0...0x1f. Querying that complete bounded space is the only way to
/// satisfy the initialization requirement without knowing type assignments
/// in the transport driver.
public let inputEventTypeMaximum: UInt8 = 0x1f
public let inputEventTypeAbsolute: UInt8 = 0x03

/// Perform the virtio-input initialization inventory: query identity and
/// properties, then every event type and the ABS_INFO of every advertised
/// absolute axis. Configuration access must be serialized by the caller.
/// Unsupported items are absent; malformed nonzero evidence fails the whole
/// inventory closed because partial input capabilities are not a safe input
/// device description.
public func discoverInputDevice(
  select: (UInt8, UInt8) -> Void, byte: (Int) -> UInt8, size: () -> UInt8
) -> Result<InputDeviceInventory, InputDiscoveryFailure> {
  enum Reply {
    case absent
    case value(InputConfigValue)
    case failure(InputDiscoveryFailure)
  }
  func malformed(_ item: InputConfigSelect, _ subselection: UInt8) -> InputDiscoveryFailure {
    .malformedConfiguration(select: item.rawValue, subselection: subselection)
  }
  func read(_ item: InputConfigSelect, _ subselection: UInt8) -> Reply {
    switch readInputConfigurationState(
      item: item, subselection: subselection, select: select, byte: byte, size: size)
    {
    case .malformed: return .failure(malformed(item, subselection))
    case .absent: return .absent
    case .value(let value): return .value(value)
    }
  }

  let name: String?
  switch read(.name, 0) {
  case .failure(let failure): return .failure(failure)
  case .absent: name = nil
  case .value(.string(let value)): name = value
  case .value(_): return .failure(malformed(.name, 0))
  }
  let serial: String?
  switch read(.serial, 0) {
  case .failure(let failure): return .failure(failure)
  case .absent: serial = nil
  case .value(.string(let value)): serial = value
  case .value(_): return .failure(malformed(.serial, 0))
  }

  let ids: InputDeviceIDs?
  switch read(.deviceIDs, 0) {
  case .failure(let failure): return .failure(failure)
  case .absent: ids = nil
  case .value(.ids(let value)): ids = value
  case .value(_): return .failure(malformed(.deviceIDs, 0))
  }

  var properties = InputBitmap(bytes: [])
  switch read(.propertyBits, 0) {
  case .failure(let failure): return .failure(failure)
  case .absent: break
  case .value(.bits(let bytes)): properties = InputBitmap(bytes: bytes)
  case .value(_): return .failure(malformed(.propertyBits, 0))
  }

  var eventTypes: [InputEventTypeCapability] = []
  var absoluteBitmap = InputBitmap(bytes: [])
  for type in UInt8(0)...inputEventTypeMaximum {
    switch read(.eventBits, type) {
    case .failure(let failure): return .failure(failure)
    case .absent: continue
    case .value(.bits(let bytes)):
      let bitmap = InputBitmap(bytes: bytes)
      guard bitmap.hasAnyCode else { continue }
      eventTypes.append(InputEventTypeCapability(type: type, bitmap: bitmap))
      if type == inputEventTypeAbsolute { absoluteBitmap = bitmap }
    case .value(_): return .failure(malformed(.eventBits, type))
    }
  }

  var absoluteAxes: [InputAbsoluteAxis] = []
  for code in absoluteBitmap.setCodes {
    guard code <= UInt16(UInt8.max) else { return .failure(.indescribableAbsoluteAxis(code)) }
    let axis = UInt8(code)
    switch read(.absoluteInfo, axis) {
    case .failure(let failure): return .failure(failure)
    case .absent: return .failure(.missingAbsoluteInfo(axis))
    case .value(.absolute(let info)):
      absoluteAxes.append(InputAbsoluteAxis(axis: axis, info: info))
    case .value(_): return .failure(malformed(.absoluteInfo, axis))
    }
  }

  return .success(
    InputDeviceInventory(
      name: name, serial: serial, ids: ids, properties: properties,
      eventTypes: eventTypes, absoluteAxes: absoluteAxes))
}

/// The queue shapes of one virtio-input device. Buffers on the event queue
/// are sized in whole event records: a buffer whose length is not a
/// multiple of 8 would let the device write a partial trailing record the
/// driver then has to reason about, so it is refused at submission. The
/// status queue is the exact reverse direction and carries whole records
/// for the same reason. The owner serializes publication and completion but
/// keeps as many independent buffers live as the ring has descriptors, so a
/// burst of input or output events does not have to wait for one buffer's
/// synchronous DMA retirement before the next can be published.
public struct InputQueueOwner: ~Copyable {
  public enum Kind {
    /// Device-writable event buffers, queue index 0.
    case events
    /// Device-readable status buffers, queue index 1.
    case status
  }

  public struct Completion: Equatable, Sendable {
    public let cookie: UInt64
    public let written: UInt32

    public init(cookie: UInt64, written: UInt32) {
      self.cookie = cookie
      self.written = written
    }
  }

  private struct Outstanding: Equatable {
    var cookie: UInt64
    var result: UInt32?
  }

  public let kind: Kind
  private var ring = SplitQueue()
  private var outstanding: [Outstanding] = []
  private var stopped = false
  public private(set) var broken = false
  public var consumed: UInt16 { ring.consumed }
  public var liveBufferCount: Int { outstanding.count }

  public init?(kind: Kind, count: Int) {
    self.kind = kind
    guard ring.initialize(count) else { return nil }
  }

  /// Publish one pinned buffer under a caller-owned nonzero cookie. `iova`
  /// is its device address and `bytes` its length, which must be a nonzero
  /// multiple of the 8-byte record and fit the queue's segment model. The
  /// cookie names the caller's pin in every later completion and release;
  /// it may be reused only after the previous use has been retired. Returns
  /// false without publishing when the shape is wrong, the cookie is live,
  /// or the ring has no free descriptor.
  public mutating func submit(
    cookie: UInt64, iova: UInt64, bytes: UInt32,
    descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    available: (Int, UInt16) -> Void, publish: (UInt16) -> Void
  ) -> Bool {
    guard !stopped, !broken, cookie != 0, bytes > 0, bytes % 8 == 0, bytes <= 65536,
      outstanding.count < ring.size,
      !outstanding.contains(where: { $0.cookie == cookie })
    else { return false }
    guard
      ring.submit(
        cookie, [Segment(iova: iova, length: bytes, deviceWrites: kind == .events)],
        descriptor, available, publish)
    else { return false }
    outstanding.append(Outstanding(cookie: cookie, result: nil))
    return true
  }

  private mutating func fail() {
    broken = true
    stopped = true
    // A broken device may have arbitrary in-flight state, but the pins still
    // belong to the driver. Make every uncompleted buffer retireable through
    // the same drain-first path as reset instead of leaking it permanently.
    for index in outstanding.indices where outstanding[index].result == nil {
      outstanding[index].result = 0
    }
  }

  /// Observe one used-ring entry. A completion is recorded but its buffer is
  /// not retired here: retirement is the exact-cookie release, after the
  /// drain, because the device may still hold the translated address in its
  /// model or in a not-yet-invalidated IOTLB entry. A status buffer grants no
  /// writable bytes, so its used length is discarded: QEMU's input model
  /// reports bytes consumed there even though the count cannot describe input.
  /// Used entries may complete
  /// live buffers in any order; a cookie that is not live means the device
  /// completed memory outside the driver's current grant set and breaks the
  /// queue. Call poll repeatedly until it returns nil to drain every
  /// currently available completion.
  @discardableResult
  public mutating func poll(
    acquire: () -> UInt16, head: (Int) -> UInt32, written: (Int) -> UInt32
  ) -> Completion? {
    // Consume even when no driver buffer is live: device-used entries are
    // untrusted regardless of current occupancy, and an entry outside the
    // grant set must poison the queue at its interrupt-time position rather
    // than being left to collide with a later submission.
    guard !stopped, !broken else { return nil }
    switch ring.consume(
      acquire, head, written,
      readOnlyLengthPolicy: kind == .status ? .discard : .reject
    ) {
    case .empty:
      return nil
    case .broken:
      fail()
      return nil
    case .completed(let buffer):
      guard let index = outstanding.firstIndex(where: {
        $0.cookie == buffer.cookie && $0.result == nil
      }) else {
        fail()
        return nil
      }
      let amount = kind == .events ? buffer.written : 0
      outstanding[index].result = amount
      return Completion(cookie: buffer.cookie, written: amount)
    }
  }

  /// Device reset path: forget every outstanding submission. Recorded
  /// completions keep their actual byte counts; uncompleted buffers become
  /// releasable as zero-length completions. No pin is forgotten here.
  public mutating func stop() {
    stopped = true
    for index in outstanding.indices where outstanding[index].result == nil {
      outstanding[index].result = 0
    }
  }

  /// Retire one exact buffer after reset, IOTLB and ATC invalidation have
  /// drained. Returns the written byte count of its completion — meaningful
  /// for the event queue, zero for a status retirement — or nil while no
  /// completion was observed or the drain has not finished. A failed drain
  /// leaves the cookie live so retry cannot duplicate the underlying pin.
  /// Short input exposes only the used prefix; the caller scrubs the whole
  /// span before re-granting.
  public mutating func release(cookie: UInt64, drain: () -> Bool) -> UInt32? {
    guard let index = outstanding.firstIndex(where: { $0.cookie == cookie }),
      let done = outstanding[index].result, drain()
    else { return nil }
    outstanding.remove(at: index)
    return done
  }
}

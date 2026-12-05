// The System channel protocol, `tessera.system` (LibTessera.md section 12):
// the process's line to the OS and the root of service discovery. Requests
// are built here and sent with `channelCall`; events arrive as messages
// with the EVENT flag and are decoded by `SystemEvent`.

public enum SystemProtocol {
  /// The CalVer the protocol was introduced in, as the header carries it.
  public static let version: UInt32 = 2026_10

  private static func ordinal(_ method: StaticString) -> UInt64 {
    MessageHeader.ordinal(service: "tessera.system", method: method)
  }
  public static let connectService = ordinal("connectService")
  public static let listServices = ordinal("listServices")
  public static let attach = ordinal("attach")
  public static let ackLifecycle = ordinal("ackLifecycle")
  static let lifecycle = ordinal("lifecycle")
  static let memoryPressure = ordinal("memoryPressure")
  static let terminateSoon = ordinal("terminateSoon")
  static let grantDelivered = ordinal("grantDelivered")
  static let grantRevoked = ordinal("grantRevoked")
  static let grantExpired = ordinal("grantExpired")
  static let entitlementChanged = ordinal("entitlementChanged")
  static let powerChanged = ordinal("powerChanged")
  static let thermalChanged = ordinal("thermalChanged")
  static let networkChanged = ordinal("networkChanged")
  static let deviceChanged = ordinal("deviceChanged")
  static let volumeChanged = ordinal("volumeChanged")
  static let localeChanged = ordinal("localeChanged")
  static let timeChanged = ordinal("timeChanged")

  private static func request(_ ordinal: UInt64, into bytes: UnsafeMutableRawBufferPointer)
    -> MessageEncoder
  {
    MessageEncoder(bytes: bytes, header: MessageHeader(ordinal: ordinal, version: version))
  }

  /// Builds `connectService(name)`; returns the request length. The reply
  /// carries the service's Channel (see `connectServiceReply`).
  public static func encodeConnectService(
    name: UnsafeRawBufferPointer, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    guard !name.isEmpty, wireValidUTF8(name) else { throw TesseraError(.invalidArgument) }
    var e = request(connectService, into: bytes)
    e.put(bytes: name)
    return try e.finish()
  }

  public static func encodeListServices(into bytes: UnsafeMutableRawBufferPointer)
    throws(TesseraError) -> Int
  {
    var e = request(listServices, into: bytes)
    return try e.finish()
  }

  /// Builds `attach`, the request that subscribes this channel to System
  /// events. It carries no arguments; the answer is empty or an error.
  public static func encodeAttach(into bytes: UnsafeMutableRawBufferPointer)
    throws(TesseraError) -> Int
  {
    var e = request(attach, into: bytes)
    return try e.finish()
  }

  public static func encodeAckLifecycle(
    sequence: UInt64, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    var e = request(ackLifecycle, into: bytes)
    e.put(sequence)
    return try e.finish()
  }

  /// Checks that `d` is the reply to `ordinal` with transaction `id`, and
  /// throws the error an error reply carries.
  static func openReply(_ d: inout MessageDecoder, ordinal: UInt64, id: UInt64)
    throws(TesseraError)
  {
    guard d.header.flags.contains(.response), !d.header.flags.contains(.event),
      d.header.ordinal == ordinal, d.header.transactionId == id
    else { throw TesseraError(.invalidArgument) }
    try d.throwIfErrorReply()
  }

  /// The Channel to the service. `NotEntitled` and `NotFound` arrive as the
  /// thrown error.
  public static func connectServiceReply(
    bytes: UnsafeRawBufferPointer, handles: UnsafeBufferPointer<Handle>, transactionId: UInt64
  ) throws(TesseraError) -> Handle {
    var d = try MessageDecoder(bytes: bytes, handles: handles)
    try openReply(&d, ordinal: connectService, id: transactionId)
    guard let channel = try d.getHandle() else { throw TesseraError(.invalidArgument) }
    return channel
  }

  /// Validates the empty answer to `attach`.
  public static func attachReply(bytes: UnsafeRawBufferPointer, transactionId: UInt64)
    throws(TesseraError)
  {
    var d = try MessageDecoder(bytes: bytes)
    try openReply(&d, ordinal: attach, id: transactionId)
  }

  public static func ackLifecycleReply(bytes: UnsafeRawBufferPointer, transactionId: UInt64)
    throws(TesseraError)
  {
    var d = try MessageDecoder(bytes: bytes)
    try openReply(&d, ordinal: ackLifecycle, id: transactionId)
  }

  /// Calls `body` with each service's name and the entitlement it needs.
  public static func listServicesReply(
    bytes: UnsafeRawBufferPointer, transactionId: UInt64,
    _ body: (_ name: UnsafeRawBufferPointer, _ entitlement: UnsafeRawBufferPointer?) -> Void
  ) throws(TesseraError) {
    var d = try MessageDecoder(bytes: bytes)
    try openReply(&d, ordinal: listServices, id: transactionId)
    // A ServiceInfo is at least a name count and a presence word.
    let count = try d.beginVector(minimumElementSize: 16)
    for _ in 0..<count {
      let name = try d.getString()
      let entitlement = try d.getPresence() ? try d.getString() : nil
      body(name, entitlement)
    }
  }

  // MARK: Canonical event production

  private static func eventEncoder(
    _ ordinal: UInt64, into bytes: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<Handle>
  ) -> MessageEncoder {
    MessageEncoder(
      bytes: bytes, handles: handles,
      header: MessageHeader(ordinal: ordinal, flags: [.event], version: version))
  }

  /// Builds a `lifecycle` event. The event carries no handles; the answer
  /// is the exact message byte count.
  public static func encodeLifecycleEvent(
    sequence: UInt64, state: LifecycleState, deadline: UInt64?, needsAck: Bool,
    into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    var e = eventEncoder(
      lifecycle, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.put(sequence)
    e.putEnum(state.rawValue)
    e.putPresence(deadline != nil)
    if let deadline { e.put(deadline) }
    e.put(needsAck)
    return try e.finish()
  }

  public static func encodeMemoryPressureEvent(
    _ level: MemoryPressureLevel, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    var e = eventEncoder(
      memoryPressure, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.putEnum(level.rawValue)
    return try e.finish()
  }

  public static func encodeTerminateSoonEvent(
    deadline: UInt64, reason: UInt32, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    var e = eventEncoder(
      terminateSoon, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.put(deadline)
    e.put(reason)
    return try e.finish()
  }

  /// Builds a `grantDelivered` event, moving `node` into the first handle
  /// slot of the message.
  public static func encodeGrantDeliveredEvent(
    requestId: UInt64, node: Handle, grantId: GrantId,
    into bytes: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<Handle>
  ) throws(TesseraError) -> Int {
    guard node.isValid else { throw TesseraError(.invalidArgument) }
    var e = eventEncoder(grantDelivered, into: bytes, handles: handles)
    e.put(requestId)
    e.put(handle: node)
    e.put(grantId.low)
    e.put(grantId.high)
    return try e.finish()
  }

  public static func encodeGrantRevokedEvent(
    grantId: GrantId, reason: UInt32, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    var e = eventEncoder(
      grantRevoked, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.put(grantId.low)
    e.put(grantId.high)
    e.put(reason)
    return try e.finish()
  }

  public static func encodeGrantExpiredEvent(
    grantId: GrantId, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    var e = eventEncoder(
      grantExpired, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.put(grantId.low)
    e.put(grantId.high)
    return try e.finish()
  }

  /// Builds an `entitlementChanged` event, moving the replacement page into
  /// the first handle slot of the message.
  public static func encodeEntitlementChangedEvent(
    page: Handle, into bytes: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<Handle>
  ) throws(TesseraError) -> Int {
    guard page.isValid else { throw TesseraError(.invalidArgument) }
    var e = eventEncoder(entitlementChanged, into: bytes, handles: handles)
    e.put(handle: page)
    return try e.finish()
  }

  static func validPowerInfoRecord(_ record: UnsafeRawBufferPointer) -> Bool {
    guard record.count == PowerInfo.byteCount, PowerInfo(wire: record) != nil,
      Wire.u8(record, 16) <= 1,
      wirePaddingIsZero(record, from: 17, to: 24), wirePaddingIsZero(record, from: 52, to: 56)
    else { return false }
    return true
  }

  /// Builds a `powerChanged` event from the canonical 64-byte PowerInfo
  /// record. Reserved bytes must be zero, exactly as the shared page's
  /// producer writes them.
  public static func encodePowerChangedEvent(
    info record: UnsafeRawBufferPointer, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    guard validPowerInfoRecord(record) else { throw TesseraError(.invalidArgument) }
    var e = eventEncoder(
      powerChanged, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.putFixed(bytes: record)
    return try e.finish()
  }

  public static func encodeThermalChangedEvent(
    level: UInt32, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    guard level <= 3 else { throw TesseraError(.invalidArgument) }
    var e = eventEncoder(
      thermalChanged, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.put(level)
    return try e.finish()
  }

  /// Builds a `networkChanged` event. The summary is the event's raw body;
  /// because a wire message is eight-byte-aligned and the reader passes the
  /// whole body through, only an already aligned summary has an exact
  /// round trip.
  public static func encodeNetworkChangedEvent(
    summary: UnsafeRawBufferPointer, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    guard summary.count % 8 == 0 else { throw TesseraError(.invalidArgument) }
    var e = eventEncoder(
      networkChanged, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.putFixed(bytes: summary)
    return try e.finish()
  }

  public static func encodeDeviceChangedEvent(
    deviceClass: DeviceClass, deviceId: UInt64, added: Bool,
    into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    var e = eventEncoder(
      deviceChanged, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.putEnum(deviceClass.rawValue)
    e.put(deviceId)
    e.put(added)
    return try e.finish()
  }

  public static func encodeVolumeChangedEvent(
    mounted: Bool, path: UnsafeRawBufferPointer, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    guard wireValidUTF8(path) else { throw TesseraError(.invalidArgument) }
    var e = eventEncoder(
      volumeChanged, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.put(mounted)
    e.put(bytes: path)
    return try e.finish()
  }

  public static func encodeLocaleChangedEvent(
    locale: UnsafeRawBufferPointer, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    guard wireValidUTF8(locale) else { throw TesseraError(.invalidArgument) }
    var e = eventEncoder(
      localeChanged, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.put(bytes: locale)
    return try e.finish()
  }

  static func validRealtimeDetailsRecord(_ record: UnsafeRawBufferPointer) -> Bool {
    guard record.count == RealtimeDetails.byteCount, Wire.u8(record, 8) <= 1,
      wirePaddingIsZero(record, from: 9, to: 16)
    else { return false }
    return true
  }

  /// Builds a `timeChanged` event from the canonical 32-byte
  /// RealtimeDetails record.
  public static func encodeTimeChangedEvent(
    details record: UnsafeRawBufferPointer, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    guard validRealtimeDetailsRecord(record) else { throw TesseraError(.invalidArgument) }
    var e = eventEncoder(
      timeChanged, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.putFixed(bytes: record)
    return try e.finish()
  }
}

public enum LifecycleState: UInt32, Sendable {
  case foreground, background, suspending, resumed, terminating
}

public enum MemoryPressureLevel: UInt32, Sendable { case normal, warning, critical }

/// One event from the System channel. Byte views borrow the message.
public enum SystemEvent {
  case lifecycle(sequence: UInt64, state: LifecycleState, deadline: UInt64?, needsAck: Bool)
  case memoryPressure(MemoryPressureLevel)
  case terminateSoon(deadline: UInt64, reason: UInt32)
  case grantDelivered(requestId: UInt64, node: Handle, grantId: GrantId)
  case grantRevoked(grantId: GrantId, reason: UInt32)
  case grantExpired(grantId: GrantId)
  /// The replacement entitlement page.
  case entitlementChanged(Handle)
  case powerChanged(PowerInfo)
  case thermalChanged(level: UInt32)
  /// The summary's layout belongs to the network service; passed through.
  case networkChanged(summary: UnsafeRawBufferPointer)
  case deviceChanged(deviceClass: DeviceClass, deviceId: UInt64, added: Bool)
  case volumeChanged(mounted: Bool, path: UnsafeRawBufferPointer)
  case localeChanged(locale: UnsafeRawBufferPointer)
  case timeChanged(RealtimeDetails)
  /// An event a newer system sends that this build does not know: the
  /// protocol grows by adding ordinals, so it is reported, not refused.
  case unknown(ordinal: UInt64)

  /// Decodes a message read from the System channel. Anything that is not
  /// a well-formed event throws `invalidArgument`.
  public init(bytes: UnsafeRawBufferPointer, handles: UnsafeBufferPointer<Handle>)
    throws(TesseraError)
  {
    var d = try MessageDecoder(bytes: bytes, handles: handles)
    // Even an opaque or unknown event is a wire-format-v1 message, so its
    // final padding is part of the bytes and the whole message is aligned.
    guard bytes.count % 8 == 0, d.header.flags == .event, d.header.transactionId == 0 else {
      throw TesseraError(.invalidArgument)
    }
    func grantId(_ d: inout MessageDecoder) throws(TesseraError) -> GrantId {
      let low: UInt64 = try d.get()
      return GrantId(low: low, high: try d.get())
    }
    func enumeration<T: RawRepresentable>(_ d: inout MessageDecoder, _: T.Type)
      throws(TesseraError) -> T where T.RawValue == UInt32
    {
      guard let value = T(rawValue: try d.get()) else { throw TesseraError(.invalidArgument) }
      return value
    }
    var exactBody = true
    switch d.header.ordinal {
    case SystemProtocol.lifecycle:
      let sequence: UInt64 = try d.get()
      let state = try enumeration(&d, LifecycleState.self)
      let deadline: UInt64? = try d.getPresence() ? try d.get() : nil
      self = .lifecycle(
        sequence: sequence, state: state, deadline: deadline, needsAck: try d.getBool())
    case SystemProtocol.memoryPressure:
      self = .memoryPressure(try enumeration(&d, MemoryPressureLevel.self))
    case SystemProtocol.terminateSoon:
      let deadline: UInt64 = try d.get()
      self = .terminateSoon(deadline: deadline, reason: try d.get())
    case SystemProtocol.grantDelivered:
      let request: UInt64 = try d.get()
      guard let node = try d.getHandle() else { throw TesseraError(.invalidArgument) }
      self = .grantDelivered(requestId: request, node: node, grantId: try grantId(&d))
    case SystemProtocol.grantRevoked:
      let id = try grantId(&d)
      self = .grantRevoked(grantId: id, reason: try d.get())
    case SystemProtocol.grantExpired:
      self = .grantExpired(grantId: try grantId(&d))
    case SystemProtocol.entitlementChanged:
      guard let page = try d.getHandle() else { throw TesseraError(.invalidArgument) }
      self = .entitlementChanged(page)
    case SystemProtocol.powerChanged:
      let powerRecord = try d.getFixed(size: PowerInfo.byteCount)
      guard SystemProtocol.validPowerInfoRecord(powerRecord),
        let info = PowerInfo(wire: powerRecord)
      else {
        throw TesseraError(.invalidArgument)
      }
      self = .powerChanged(info)
    case SystemProtocol.thermalChanged:
      let level: UInt32 = try d.get()
      guard level <= 3 else { throw TesseraError(.invalidArgument) }
      self = .thermalChanged(level: level)
    case SystemProtocol.networkChanged:
      exactBody = false
      self = .networkChanged(
        summary: UnsafeRawBufferPointer(rebasing: bytes[MessageHeader.byteCount...]))
    case SystemProtocol.deviceChanged:
      let deviceClass = try enumeration(&d, DeviceClass.self)
      let device: UInt64 = try d.get()
      self = .deviceChanged(deviceClass: deviceClass, deviceId: device, added: try d.getBool())
    case SystemProtocol.volumeChanged:
      let mounted = try d.getBool()
      self = .volumeChanged(mounted: mounted, path: try d.getString())
    case SystemProtocol.localeChanged:
      self = .localeChanged(locale: try d.getString())
    case SystemProtocol.timeChanged:
      let timeRecord = try d.getFixed(size: RealtimeDetails.byteCount)
      guard SystemProtocol.validRealtimeDetailsRecord(timeRecord) else {
        throw TesseraError(.invalidArgument)
      }
      self = .timeChanged(RealtimeDetails(wire: timeRecord))
    default:
      exactBody = false
      self = .unknown(ordinal: d.header.ordinal)
    }
    if exactBody { try d.finish() }
  }
}

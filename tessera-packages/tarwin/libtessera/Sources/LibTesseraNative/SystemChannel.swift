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
  /// thrown error. The reply is exact: one handle, no trailing body bytes.
  /// `handles` is therefore the received-handle slice, not the capacity of
  /// the caller's receive storage.
  public static func connectServiceReply(
    bytes: UnsafeRawBufferPointer, handles: UnsafeBufferPointer<Handle>, transactionId: UInt64
  ) throws(TesseraError) -> Handle {
    var d = try MessageDecoder(bytes: bytes, handles: handles)
    try openReply(&d, ordinal: connectService, id: transactionId)
    guard handles.count == 1 else { throw TesseraError(.invalidArgument) }
    guard let channel = try d.getHandle() else { throw TesseraError(.invalidArgument) }
    try d.finish()
    return channel
  }

  /// Validates the empty answer to `attach`.
  public static func attachReply(bytes: UnsafeRawBufferPointer, transactionId: UInt64)
    throws(TesseraError)
  {
    var d = try MessageDecoder(bytes: bytes)
    try openReply(&d, ordinal: attach, id: transactionId)
    try d.finish()
  }

  /// Validates the empty answer to `ackLifecycle`.
  public static func ackLifecycleReply(bytes: UnsafeRawBufferPointer, transactionId: UInt64)
    throws(TesseraError)
  {
    var d = try MessageDecoder(bytes: bytes)
    try openReply(&d, ordinal: ackLifecycle, id: transactionId)
    try d.finish()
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
    try d.endVector()
    try d.finish()
  }

  // MARK: Canonical event production

  private static func eventEncoder(
    _ ordinal: UInt64, into bytes: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<Handle>
  ) -> MessageEncoder {
    MessageEncoder(
      bytes: bytes, handles: handles,
      header: MessageHeader(ordinal: ordinal, flags: .event, version: version))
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
    level: ThermalLevel, into bytes: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    var e = eventEncoder(
      thermalChanged, into: bytes, handles: UnsafeMutableBufferPointer(start: nil, count: 0))
    e.putEnum(level.rawValue)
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

extension LibTessera {
  /// Sends one already encoded System request through the blocking
  /// request-reply transport. `encodedBytes` is the exact encoded length, so
  /// `request` may be a larger scratch buffer without putting its unused
  /// bytes on the wire.
  @inline(__always)
  private mutating func systemRoundTrip(
    _ system: Handle, request: UnsafeMutableRawBufferPointer, encodedBytes: Int,
    response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<Handle> = UnsafeMutableBufferPointer(
      start: nil, count: 0),
    deadline: UInt64, transactions: borrowing TransactionIds
  ) throws(TesseraError) -> MessageDecoder {
    guard encodedBytes >= MessageHeader.byteCount, encodedBytes <= request.count else {
      throw TesseraError(.invalidArgument)
    }
    return try channelRequest(
      system,
      request: UnsafeMutableRawBufferPointer(rebasing: request[..<encodedBytes]),
      response: response, responseHandles: responseHandles, deadline: deadline,
      transactions: transactions)
  }

  /// Subscribes this System channel to events (`System/attach`). The request
  /// and reply use the caller's scratch storage; no storage is retained after
  /// the call returns.
  public mutating func systemAttach(
    _ system: Handle, request: UnsafeMutableRawBufferPointer,
    response: UnsafeMutableRawBufferPointer, deadline: UInt64,
    transactions: borrowing TransactionIds
  ) throws(TesseraError) {
    let length = try SystemProtocol.encodeAttach(into: request)
    let reply = try systemRoundTrip(
      system, request: request, encodedBytes: length, response: response, deadline: deadline,
      transactions: transactions)
    try SystemProtocol.attachReply(
      bytes: reply.bytes, transactionId: reply.header.transactionId)
  }

  /// Acknowledges a lifecycle event that carried `needsAck`. A late or
  /// malformed broker answer is surfaced exactly as the transport or strict
  /// reply contract reports it; the acknowledgement is never treated as
  /// delivered because submission merely succeeded.
  public mutating func systemAckLifecycle(
    _ system: Handle, sequence: UInt64, request: UnsafeMutableRawBufferPointer,
    response: UnsafeMutableRawBufferPointer, deadline: UInt64,
    transactions: borrowing TransactionIds
  ) throws(TesseraError) {
    let length = try SystemProtocol.encodeAckLifecycle(sequence: sequence, into: request)
    let reply = try systemRoundTrip(
      system, request: request, encodedBytes: length, response: response, deadline: deadline,
      transactions: transactions)
    try SystemProtocol.ackLifecycleReply(
      bytes: reply.bytes, transactionId: reply.header.transactionId)
  }

  /// Connects to a named service through the System channel. The returned
  /// handle is the service end's peer Channel, already installed by the
  /// reply. If a malformed broker moves more than the one handle the schema
  /// permits, the surplus handles are closed before the reply is refused so
  /// accepting the malformed message cannot leak them.
  public mutating func serviceConnect(
    _ system: Handle, name: UnsafeRawBufferPointer,
    request: UnsafeMutableRawBufferPointer, response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<Handle>, deadline: UInt64,
    transactions: borrowing TransactionIds
  ) throws(TesseraError) -> Handle {
    let length = try SystemProtocol.encodeConnectService(name: name, into: request)
    let reply = try systemRoundTrip(
      system, request: request, encodedBytes: length, response: response,
      responseHandles: responseHandles, deadline: deadline, transactions: transactions)
    if reply.handles.count > 1 {
      for handle in reply.handles.dropFirst() where handle.isValid { try? handleClose(handle) }
    }
    return try SystemProtocol.connectServiceReply(
      bytes: reply.bytes, handles: reply.handles,
      transactionId: reply.header.transactionId)
  }

  /// Lists the services the broker publishes, invoking `body` for each
  /// borrowing name and optional required-entitlement name in wire order.
  /// The views borrow `response` and are valid only until that storage is
  /// reused. The complete vector and message must decode exactly; truncation,
  /// nonzero padding, malformed UTF-8 and trailing bytes are refusals.
  public mutating func systemListServices(
    _ system: Handle, request: UnsafeMutableRawBufferPointer,
    response: UnsafeMutableRawBufferPointer, deadline: UInt64,
    transactions: borrowing TransactionIds,
    body: (_ name: UnsafeRawBufferPointer, _ entitlement: UnsafeRawBufferPointer?) -> Void
  ) throws(TesseraError) {
    let length = try SystemProtocol.encodeListServices(into: request)
    let reply = try systemRoundTrip(
      system, request: request, encodedBytes: length, response: response, deadline: deadline,
      transactions: transactions)
    try SystemProtocol.listServicesReply(
      bytes: reply.bytes, transactionId: reply.header.transactionId, body)
  }

  /// The fixed-record `serviceList` surface of LibTessera.md section 25:
  /// one 160-byte record per service, name at offset 0 in a 96-byte field
  /// and required entitlement at offset 96 in a 64-byte field, both zero
  /// padded. Returns the record count. When `out` is too small nothing is
  /// written and `bufferTooSmall` carries the byte count the complete list
  /// needs.
  ///
  /// Overlong names are represented exactly as the fixed format represents
  /// them elsewhere in LibTessera: their first field-width bytes, with the
  /// rest of the zeroed field acting as padding. The broker's own service
  /// names are bounded by the format, so this is a malformed-peer recovery
  /// rule rather than the normal path.
  public mutating func serviceList(
    _ system: Handle, out: UnsafeMutableRawBufferPointer,
    request: UnsafeMutableRawBufferPointer, response: UnsafeMutableRawBufferPointer,
    deadline: UInt64, transactions: borrowing TransactionIds
  ) throws(TesseraError) -> Int {
    let length = try SystemProtocol.encodeListServices(into: request)
    let reply = try systemRoundTrip(
      system, request: request, encodedBytes: length, response: response, deadline: deadline,
      transactions: transactions)
    var count = 0
    try SystemProtocol.listServicesReply(
      bytes: reply.bytes, transactionId: reply.header.transactionId
    ) { _, _ in count += 1 }
    let product = count.multipliedReportingOverflow(by: 160)
    guard !product.overflow else { throw TesseraError(.outOfRange) }
    guard product.partialValue <= out.count else {
      throw TesseraError(.bufferTooSmall, detail: UInt64(product.partialValue))
    }
    for index in 0..<product.partialValue { out[index] = 0 }
    guard product.partialValue != 0, let base = out.baseAddress else { return 0 }
    func copyTruncating(_ source: UnsafeRawBufferPointer, at offset: Int, room: Int) {
      let length = min(source.count, room)
      guard length != 0 else { return }
      UnsafeMutableRawBufferPointer(start: base.advanced(by: offset), count: length).copyMemory(
        from: UnsafeRawBufferPointer(rebasing: source[..<length]))
    }
    var index = 0
    try SystemProtocol.listServicesReply(
      bytes: reply.bytes, transactionId: reply.header.transactionId
    ) { name, entitlement in
      copyTruncating(name, at: index * 160, room: 96)
      if let entitlement { copyTruncating(entitlement, at: index * 160 + 96, room: 64) }
      index += 1
    }
    return count
  }

  /// Reads and strictly decodes one event from the process's System channel.
  ///
  /// Byte and handle storage are caller-owned exactly as in `channelRead`.
  /// A short buffer leaves the message queued for a retry with more room.
  /// Once a message is received its handles have already entered the caller's
  /// table: if strict event validation then refuses the message, this
  /// composition closes every handle it carried before rethrowing, so a
  /// malformed broker or service cannot use an unparseable event to leak
  /// capabilities. A valid `.unknown` event is returned instead; its handle
  /// count is in the delivery and those entries remain owned by the caller.
  public mutating func systemReadEvent(
    _ system: Handle, bytes: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<Handle>
  ) throws(TesseraError) -> SystemEventDelivery {
    let received = try channelRead(system, bytes: bytes, handles: handles)
    do throws(TesseraError) {
      let event = try SystemEvent(
        bytes: UnsafeRawBufferPointer(rebasing: bytes[..<received.bytes]),
        handles: UnsafeBufferPointer(rebasing: handles[..<received.handles]))
      return SystemEventDelivery(event: event, handles: received.handles)
    } catch {
      for index in 0..<received.handles {
        if handles[index].isValid { try? handleClose(handles[index]) }
        handles[index] = .invalid
      }
      throw error
    }
  }
}

/// One System-channel event plus the number of handles its message carried.
///
/// The count is significant for `.unknown`: a future event may carry handles
/// this train does not know how to interpret. They are already in the handle
/// storage the caller passed to `systemReadEvent`, so the count is the exact
/// ownership boundary for inspecting or closing them. For a known event the
/// strict decoder has already proved the count is the schema's zero or one.
public struct SystemEventDelivery {
  public let event: SystemEvent
  public let handles: Int

  public init(event: SystemEvent, handles: Int) {
    self.event = event
    self.handles = handles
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
  case thermalChanged(level: ThermalLevel)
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
  ///
  /// `handles` must be exactly the handles received with this message, not
  /// the capacity of the caller's storage. A known event's schema has a fixed
  /// handle count: one for `grantDelivered` and `entitlementChanged`, zero
  /// for every other event this train defines. Extra capabilities are never
  /// silently treated as decoration. An unknown ordinal remains opaque for
  /// additive evolution; its handles remain the caller's ownership problem
  /// because no schema of this train can say what they mean.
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
    // Nil means an unknown future ordinal whose handle shape is intentionally
    // opaque. A known event always has one exact handle count.
    var expectedHandles: Int? = 0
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
      expectedHandles = 1
      let request: UInt64 = try d.get()
      guard let node = try d.getHandle() else { throw TesseraError(.invalidArgument) }
      self = .grantDelivered(requestId: request, node: node, grantId: try grantId(&d))
    case SystemProtocol.grantRevoked:
      let id = try grantId(&d)
      self = .grantRevoked(grantId: id, reason: try d.get())
    case SystemProtocol.grantExpired:
      self = .grantExpired(grantId: try grantId(&d))
    case SystemProtocol.entitlementChanged:
      expectedHandles = 1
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
      self = .thermalChanged(level: try enumeration(&d, ThermalLevel.self))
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
      expectedHandles = nil
      self = .unknown(ordinal: d.header.ordinal)
    }
    if let expectedHandles, handles.count != expectedHandles {
      throw TesseraError(.invalidArgument)
    }
    if exactBody { try d.finish() }
  }
}

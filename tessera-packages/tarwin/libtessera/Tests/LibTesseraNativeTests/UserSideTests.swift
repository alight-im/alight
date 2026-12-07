import LibTesseraNative
import LibTesseraTarwin
import Synchronization
import TarwinABI
import Testing

// The parts of LibTessera that run with no kernel entry, and the calls the
// syscall package has no provider for (their words are checked as sent).

@Test func messagesRoundTripThroughWireFormatV1() throws {
  var storage = [UInt8](repeating: 0xAA, count: 256)
  var handleStorage = [Handle](repeating: .invalid, count: 4)
  let text = bytes("hello")
  let (length, moved) = try storage.withUnsafeMutableBytes { raw in
    try handleStorage.withUnsafeMutableBufferPointer { handles in
      var e = MessageEncoder(
        bytes: raw, handles: handles,
        header: MessageHeader(transactionId: 7, ordinal: 99, flags: [.response], version: 202_610))
      e.put(true)
      e.put(UInt32(0xDEAD_BEEF))
      e.put(UInt16(513))
      e.put(Int64(-5))
      text.withUnsafeBytes { e.put(bytes: $0) }
      e.putPresence(true)
      e.put(UInt64(1 << 40))
      e.put(handle: Handle(raw: 0x123))
      e.put(handle: nil)
      return (try e.finish(), e.handleCount)
    }
  }
  #expect(length % 8 == 0)
  #expect(moved == 1)
  try storage.withUnsafeBytes { raw in
    try handleStorage.withUnsafeBufferPointer { handles in
      var d = try MessageDecoder(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<length]),
        handles: UnsafeBufferPointer(rebasing: handles[..<moved]))
      #expect(d.header.transactionId == 7 && d.header.ordinal == 99)
      #expect(d.header.flags == [.response] && d.header.version == 202_610)
      #expect(try d.getBool())
      #expect(try d.get(UInt32.self) == 0xDEAD_BEEF)
      #expect(try d.get(UInt16.self) == 513)
      #expect(try d.get(Int64.self) == -5)
      #expect(string(try d.getBytes()) == "hello")
      #expect(try d.getPresence())
      #expect(try d.get(UInt64.self) == 1 << 40)
      #expect(try d.getHandle() == Handle(raw: 0x123))
      #expect(try d.getHandle() == nil)
      // Nothing is left to read, and reading on is refused.
      refused { _ = try d.get(UInt64.self) }
    }
  }
}

@Test func theOrdinalIsTheSpecHashOfTheQualifiedName() {
  // FNV-1a 64 worked values: the empty input is the offset basis, and "a"
  // is the published test vector.
  let empty = [UInt8]()
  #expect(empty.withUnsafeBytes { MessageHeader.ordinal($0) } == 0xcbf2_9ce4_8422_2325)
  #expect(bytes("a").withUnsafeBytes { MessageHeader.ordinal($0) } == 0xaf63_dc4c_8601_ec8c)
  let qualified = bytes("tessera.system/connectService")
  #expect(
    qualified.withUnsafeBytes { MessageHeader.ordinal($0) }
      == MessageHeader.ordinal(service: "tessera.system", method: "connectService"))
  #expect(
    SystemProtocol.attach
      == MessageHeader.ordinal(service: "tessera.system", method: "attach"))
  #expect(SystemProtocol.connectService != SystemProtocol.listServices)
  #expect(SystemProtocol.attach != SystemProtocol.connectService)
}

@Test func anEncoderThatRunsOutOfRoomSaysSoAndStaysInBounds() {
  var storage = [UInt8](repeating: 0x55, count: 48)
  let big = [UInt8](repeating: 1, count: 100)
  storage.withUnsafeMutableBytes { raw in
    let window = UnsafeMutableRawBufferPointer(rebasing: raw[..<40])
    var e = MessageEncoder(bytes: window, header: MessageHeader(ordinal: 1, version: 1))
    big.withUnsafeBytes { e.put(bytes: $0) }
    e.put(UInt64(9))
    refused { _ = try e.finish() }
  }
  #expect(storage[40...].allSatisfy { $0 == 0x55 })
}

@Test func anEncoderRefusesANegativeVectorCountWithoutTrapping() {
  var storage = [UInt8](repeating: 0, count: 64)
  storage.withUnsafeMutableBytes { raw in
    var encoder = MessageEncoder(bytes: raw, header: MessageHeader(ordinal: 0, version: 0))
    encoder.beginVector(count: -1)
    encoder.endVector()
    #expect(encoder.overflowed)
    #expect(throws: TesseraError.self) { _ = try encoder.finish() }
  }
  #expect(storage.allSatisfy { $0 == 0 })
}

@Test func hostileMessagesAreRefusedNotRead() throws {
  // A vector claiming more elements than the message could hold.
  var storage = [UInt8](repeating: 0, count: 64)
  let length = try storage.withUnsafeMutableBytes { raw in
    var e = MessageEncoder(bytes: raw, header: MessageHeader(ordinal: 1, version: 1))
    e.put(UInt64.max)
    return try e.finish()
  }
  storage.withUnsafeBytes { raw in
    let message = UnsafeRawBufferPointer(rebasing: raw[..<length])
    refused {
      var d = try MessageDecoder(bytes: message)
      _ = try d.getBytes()
    }
    refused {
      var d = try MessageDecoder(bytes: message)
      _ = try d.beginVector(minimumElementSize: 8)
    }
    refused { _ = try MessageDecoder(bytes: UnsafeRawBufferPointer(rebasing: raw[..<10])) }
  }
}

@Test func wireFormatV1RefusesNonzeroCanonicalPadding() throws {
  // A Bool followed by a UInt32 leaves bytes 25...27 as fixed-field padding.
  var fixed = [UInt8](repeating: 0, count: 64)
  let fixedLength = try fixed.withUnsafeMutableBytes { raw in
    var encoder = MessageEncoder(bytes: raw, header: MessageHeader(ordinal: 1, version: 1))
    encoder.put(true)
    encoder.put(UInt32(7))
    return try encoder.finish()
  }
  fixed[25] = 1
  fixed.withUnsafeBytes { raw in
    let message = UnsafeRawBufferPointer(rebasing: raw[..<fixedLength])
    refused {
      var decoder = try MessageDecoder(bytes: message)
      _ = try decoder.getBool()
      _ = try decoder.get(UInt32.self)
    }
  }

  // A one-byte Bytes field is followed by seven zero bytes before the next
  // eight-byte boundary.
  var payload = [UInt8](repeating: 0, count: 64)
  let payloadLength = try payload.withUnsafeMutableBytes { raw in
    var encoder = MessageEncoder(bytes: raw, header: MessageHeader(ordinal: 1, version: 1))
    withUnsafeBytes(of: UInt8(9)) { encoder.put(bytes: $0) }
    return try encoder.finish()
  }
  payload[33] = 1
  payload.withUnsafeBytes { raw in
    let message = UnsafeRawBufferPointer(rebasing: raw[..<payloadLength])
    refused {
      var decoder = try MessageDecoder(bytes: message)
      _ = try decoder.getBytes()
    }
  }

  // Vector element padding is part of the vector's canonical form. A valid
  // one-byte vector reads first; the same bytes with one padding bit set do not.
  var vector = [UInt8](repeating: 0, count: 64)
  let vectorLength = try vector.withUnsafeMutableBytes { raw in
    var encoder = MessageEncoder(bytes: raw, header: MessageHeader(ordinal: 1, version: 1))
    encoder.beginVector(count: 1)
    encoder.put(UInt8(7))
    encoder.endVector()
    return try encoder.finish()
  }
  try vector.withUnsafeBytes { raw in
    var decoder = try MessageDecoder(
      bytes: UnsafeRawBufferPointer(rebasing: raw[..<vectorLength]))
    #expect(try decoder.beginVector(minimumElementSize: 1) == 1)
    #expect(try decoder.get(UInt8.self) == 7)
    try decoder.endVector()
  }
  vector[33] = 1
  vector.withUnsafeBytes { raw in
    let message = UnsafeRawBufferPointer(rebasing: raw[..<vectorLength])
    refused {
      var decoder = try MessageDecoder(bytes: message)
      _ = try decoder.beginVector(minimumElementSize: 1)
      _ = try decoder.get(UInt8.self)
      try decoder.endVector()
    }
  }
}

@Test func anErrorReplyThrowsTheErrorItCarries() throws {
  var storage = [UInt8](repeating: 0, count: 64)
  let length = try storage.withUnsafeMutableBytes { raw in
    var e = MessageEncoder(
      bytes: raw,
      header: MessageHeader(
        transactionId: 5, ordinal: SystemProtocol.connectService, flags: [.response, .error],
        version: SystemProtocol.version))
    e.put(error: TesseraError(.notEntitled, detail: 77))
    return try e.finish()
  }
  storage.withUnsafeBytes { raw in
    do {
      _ = try SystemProtocol.connectServiceReply(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<length]),
        handles: UnsafeBufferPointer(start: nil, count: 0), transactionId: 5)
      Issue.record("an error reply produced a channel")
    } catch let error as TesseraError {
      #expect(error.code == .notEntitled && error.detail == 77)
    } catch { Issue.record("unexpected error \(error)") }
    // The same bytes offered as the answer to another call are refused.
    refused {
      _ = try SystemProtocol.connectServiceReply(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<length]),
        handles: UnsafeBufferPointer(start: nil, count: 0), transactionId: 6)
    }
  }
}

@Test func systemAttachSubscribesTheChannelAndValidatesItsEmptyReply() throws {
  var request = [UInt8](repeating: 0, count: 32)
  let length = try request.withUnsafeMutableBytes { try SystemProtocol.encodeAttach(into: $0) }
  #expect(length == MessageHeader.byteCount)
  try request.withUnsafeBytes { raw in
    var decoder = try MessageDecoder(
      bytes: UnsafeRawBufferPointer(rebasing: raw[..<length]))
    #expect(decoder.header.ordinal == SystemProtocol.attach)
    #expect(decoder.header.flags.isEmpty)
    #expect(decoder.header.version == SystemProtocol.version)
    #expect(decoder.remaining == 0)
  }
  refused {
    var short = [UInt8](repeating: 0, count: MessageHeader.byteCount - 1)
    _ = try short.withUnsafeMutableBytes { try SystemProtocol.encodeAttach(into: $0) }
  }

  var reply = [UInt8](repeating: 0, count: 64)
  let replyLength = try reply.withUnsafeMutableBytes { raw in
    var encoder = MessageEncoder(
      bytes: raw,
      header: MessageHeader(
        transactionId: 9, ordinal: SystemProtocol.attach, flags: [.response],
        version: SystemProtocol.version))
    return try encoder.finish()
  }
  try reply.withUnsafeBytes { raw in
    try SystemProtocol.attachReply(
      bytes: UnsafeRawBufferPointer(rebasing: raw[..<replyLength]), transactionId: 9)
    refused {
      try SystemProtocol.attachReply(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<replyLength]), transactionId: 10)
    }
    // Even eight canonical-looking zero bytes after the empty schema are
    // trailing input, not a valid empty reply.
    refused {
      try SystemProtocol.attachReply(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<(replyLength + 8)]), transactionId: 9)
    }
  }

  // The broker can refuse attachment; the caller receives that error rather
  // than treating the channel as subscribed.
  let errorLength = try reply.withUnsafeMutableBytes { raw in
    var encoder = MessageEncoder(
      bytes: raw,
      header: MessageHeader(
        transactionId: 9, ordinal: SystemProtocol.attach, flags: [.response, .error],
        version: SystemProtocol.version))
    encoder.put(error: TesseraError(.peerClosed))
    return try encoder.finish()
  }
  do {
    try reply.withUnsafeBytes { raw in
      try SystemProtocol.attachReply(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<errorLength]), transactionId: 9)
    }
    Issue.record("an attach error reply was accepted")
  } catch let error as TesseraError {
    #expect(error.code == .peerClosed)
  } catch { Issue.record("unexpected error \(error)") }
}

@Test func connectServiceRepliesAreExactlyOneHandleAndNoTrailingBytes() throws {
  var reply = [UInt8](repeating: 0, count: 96)
  var moved = [Handle](repeating: .invalid, count: 1)
  let length = try reply.withUnsafeMutableBytes { raw in
    try moved.withUnsafeMutableBufferPointer { slots in
      var encoder = MessageEncoder(
        bytes: raw, handles: slots,
        header: MessageHeader(
          transactionId: 17, ordinal: SystemProtocol.connectService, flags: [.response],
          version: SystemProtocol.version))
      encoder.put(handle: Handle(raw: 0x77))
      return try encoder.finish()
    }
  }
  #expect(moved[0].raw == 0x77)
  try reply.withUnsafeBytes { raw in
    let exact = UnsafeRawBufferPointer(rebasing: raw[..<length])
    let one = [Handle(raw: 0x77)]
    let got = try one.withUnsafeBufferPointer {
      try SystemProtocol.connectServiceReply(bytes: exact, handles: $0, transactionId: 17)
    }
    #expect(got.raw == 0x77)
    // The received-handle slice is exact. Empty capacity after it is not
    // part of the schema and trailing message bytes are not ignorable.
    let surplus = [Handle(raw: 0x77), Handle.invalid]
    refused {
      surplus.withUnsafeBufferPointer {
        _ = try SystemProtocol.connectServiceReply(bytes: exact, handles: $0, transactionId: 17)
      }
    }
    refused {
      one.withUnsafeBufferPointer {
        _ = try SystemProtocol.connectServiceReply(
          bytes: UnsafeRawBufferPointer(rebasing: raw[..<(length + 8)]), handles: $0,
          transactionId: 17)
      }
    }
  }
}

@Test func serviceDiscoveryRoundTrips() throws {
  var request = [UInt8](repeating: 0, count: 128)
  let name = bytes("tessera.namespace")
  let length = try request.withUnsafeMutableBytes { raw in
    try name.withUnsafeBytes { try SystemProtocol.encodeConnectService(name: $0, into: raw) }
  }
  try request.withUnsafeBytes { raw in
    var d = try MessageDecoder(bytes: UnsafeRawBufferPointer(rebasing: raw[..<length]))
    #expect(d.header.ordinal == SystemProtocol.connectService && d.header.flags.isEmpty)
    #expect(string(try d.getBytes()) == "tessera.namespace")
  }
  // The system's reply: a list of two services, one gated.
  var reply = [UInt8](repeating: 0, count: 256)
  let replyLength = try reply.withUnsafeMutableBytes { raw in
    var e = MessageEncoder(
      bytes: raw,
      header: MessageHeader(
        transactionId: 3, ordinal: SystemProtocol.listServices, flags: [.response],
        version: SystemProtocol.version))
    e.beginVector(count: 2)
    bytes("tessera.namespace").withUnsafeBytes { e.put(bytes: $0) }
    e.putPresence(false)
    bytes("tessera.debug").withUnsafeBytes { e.put(bytes: $0) }
    e.putPresence(true)
    bytes("tessera.debug.attach").withUnsafeBytes { e.put(bytes: $0) }
    return try e.finish()
  }
  var listed: [String] = []
  try reply.withUnsafeBytes { raw in
    try SystemProtocol.listServicesReply(
      bytes: UnsafeRawBufferPointer(rebasing: raw[..<replyLength]), transactionId: 3
    ) { name, entitlement in
      listed.append(string(name) + (entitlement.map { " needs " + string($0) } ?? ""))
    }
  }
  #expect(listed == ["tessera.namespace", "tessera.debug needs tessera.debug.attach"])
  refused {
    try reply.withUnsafeBytes { raw in
      try SystemProtocol.listServicesReply(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<(replyLength + 8)]), transactionId: 3
      ) { _, _ in }
    }
  }

  // A service name is a wire String: Unicode is valid, malformed UTF-8 is
  // refused before a request is written or a reply is lent to the caller.
  let unicodeName = bytes("tessera.ünïcode")
  let unicodeLength = try request.withUnsafeMutableBytes { raw in
    try unicodeName.withUnsafeBytes {
      try SystemProtocol.encodeConnectService(name: $0, into: raw)
    }
  }
  try request.withUnsafeBytes { raw in
    var d = try MessageDecoder(bytes: UnsafeRawBufferPointer(rebasing: raw[..<unicodeLength]))
    #expect(string(try d.getString()) == "tessera.ünïcode")
  }
  let malformedName: [UInt8] = [0xED, 0xA0, 0x80]
  refused {
    try malformedName.withUnsafeBytes { name in
      try request.withUnsafeMutableBytes { raw in
        _ = try SystemProtocol.encodeConnectService(name: name, into: raw)
      }
    }
  }
  var malformedReply = [UInt8](repeating: 0, count: 128)
  let malformedReplyLength = try malformedReply.withUnsafeMutableBytes { raw in
    var e = MessageEncoder(
      bytes: raw,
      header: MessageHeader(
        transactionId: 3, ordinal: SystemProtocol.listServices, flags: [.response],
        version: SystemProtocol.version))
    e.beginVector(count: 1)
    malformedName.withUnsafeBytes { e.put(bytes: $0) }
    e.putPresence(false)
    return try e.finish()
  }
  refused {
    try malformedReply.withUnsafeBytes { raw in
      try SystemProtocol.listServicesReply(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<malformedReplyLength]), transactionId: 3
      ) { _, _ in }
    }
  }
}

@Test func systemEventsDecodeByOrdinal() throws {
  func event(_ method: StaticString, _ body: (inout MessageEncoder) -> Void) throws -> [UInt8] {
    var storage = [UInt8](repeating: 0, count: 256)
    let length = try storage.withUnsafeMutableBytes { raw in
      var e = MessageEncoder(
        bytes: raw,
        header: MessageHeader(
          ordinal: MessageHeader.ordinal(service: "tessera.system", method: method),
          flags: [.event], version: SystemProtocol.version))
      body(&e)
      return try e.finish()
    }
    return Array(storage[..<length])
  }
  func decode(_ message: [UInt8], handles: [Handle] = []) throws -> SystemEvent {
    try message.withUnsafeBytes { raw in
      try handles.withUnsafeBufferPointer { try SystemEvent(bytes: raw, handles: $0) }
    }
  }
  let lifecycle = try event("lifecycle") { e in
    e.put(UInt64(12))
    e.putEnum(LifecycleState.suspending.rawValue)
    e.putPresence(true)
    e.put(UInt64(5_000))
    e.put(true)
  }
  guard case .lifecycle(12, .suspending, .some(5_000), true) = try decode(lifecycle) else {
    Issue.record("lifecycle event decoded wrongly")
    return
  }
  let revoked = try event("grantRevoked") { e in
    e.put(UInt64(1))
    e.put(UInt64(2))
    e.put(UInt32(9))
  }
  guard case .grantRevoked(GrantId(low: 1, high: 2), 9) = try decode(revoked) else {
    Issue.record("grantRevoked decoded wrongly")
    return
  }
  let page = try event("entitlementChanged") { e in
    e.put(UInt32(0))
  }
  guard case .entitlementChanged(Handle(raw: 0x88)) = try decode(page, handles: [Handle(raw: 0x88)])
  else {
    Issue.record("entitlementChanged decoded wrongly")
    return
  }
  let volume = try event("volumeChanged") { e in
    e.put(true)
    bytes("Volumes/Card").withUnsafeBytes { e.put(bytes: $0) }
  }
  // The event borrows the message's bytes, so it is read while they live.
  try volume.withUnsafeBytes { raw in
    let event = try SystemEvent(bytes: raw, handles: UnsafeBufferPointer(start: nil, count: 0))
    guard case .volumeChanged(true, let path) = event else {
      Issue.record("volumeChanged decoded wrongly")
      return
    }
    #expect(string(path) == "Volumes/Card")
  }
  let locale = try event("localeChanged") { e in
    bytes("français").withUnsafeBytes { e.put(bytes: $0) }
  }
  guard case .localeChanged(let localeName) = try decode(locale) else {
    Issue.record("localeChanged decoded wrongly")
    return
  }
  #expect(string(localeName) == "français")
  // The same String rule applies to event text: the surrogate sequence is
  // opaque Bytes, never a path or locale.
  let malformedText: [UInt8] = [0xED, 0xA0, 0x80]
  let badVolume = try event("volumeChanged") { e in
    e.put(true)
    malformedText.withUnsafeBytes { e.put(bytes: $0) }
  }
  refused { _ = try decode(badVolume) }
  let badLocale = try event("localeChanged") { e in
    malformedText.withUnsafeBytes { e.put(bytes: $0) }
  }
  refused { _ = try decode(badLocale) }

  // An event from a newer system is reported, not refused; a request
  // dressed as an event source is refused.
  let future = try event("somethingNew") { e in e.put(UInt64(1)) }
  guard case .unknown = try decode(future) else {
    Issue.record("an unknown event was not passed through")
    return
  }
  // Unknown ordinals pass through only whole wire-format messages; their
  // opacity is not a licence for a nonaligned final byte count.
  refused { _ = try decode(future + [0]) }
  var request = [UInt8](repeating: 0, count: 64)
  let length = try request.withUnsafeMutableBytes {
    try SystemProtocol.encodeAckLifecycle(sequence: 12, into: $0)
  }
  refused { _ = try decode(Array(request[..<length])) }
  // A truncated event never reads past its end, and a known ordinal does
  // not acquire unversioned trailing fields: growth happens by new ordinals.
  refused { _ = try decode(Array(lifecycle.dropLast(16))) }
  refused { _ = try decode(lifecycle + [0, 0, 0, 0, 0, 0, 0, 0]) }

  // Handle-carrying transport is part of the schema, not inert metadata.
  // A lifecycle event carries no handle and a replacement entitlement page
  // exactly one; surplus capabilities are malformed input, never silently
  // ignored decorations.
  refused { _ = try decode(lifecycle, handles: [Handle(raw: 0x99)]) }
  refused { _ = try decode(page, handles: [Handle(raw: 0x88), Handle(raw: 0x99)]) }
}

@Test func systemEventsEncodeCanonicallyAndRoundTrip() throws {
  var messageStorage = [UInt8](repeating: 0xAA, count: 256)
  var handleStorage = [Handle](repeating: .invalid, count: 4)
  func lengthOf(
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<Handle>) throws -> Int
  ) throws -> Int {
    try messageStorage.withUnsafeMutableBytes { raw in
      try handleStorage.withUnsafeMutableBufferPointer { handles in
        try body(raw, handles)
      }
    }
  }
  func decode(_ length: Int, handles handleCount: Int = 0) throws -> SystemEvent {
    try messageStorage.withUnsafeBytes { raw in
      try handleStorage.withUnsafeBufferPointer { allHandles in
        try SystemEvent(
          bytes: UnsafeRawBufferPointer(rebasing: raw[..<length]),
          handles: UnsafeBufferPointer(rebasing: allHandles[..<handleCount]))
      }
    }
  }

  let lifecycleLength = try lengthOf { raw, _ in
    try SystemProtocol.encodeLifecycleEvent(
      sequence: 44, state: .background, deadline: 900, needsAck: true, into: raw)
  }
  guard case .lifecycle(44, .background, .some(900), true) = try decode(lifecycleLength) else {
    Issue.record("encoded lifecycle did not round trip")
    return
  }

  let pressureLength = try lengthOf { raw, _ in
    try SystemProtocol.encodeMemoryPressureEvent(.critical, into: raw)
  }
  guard case .memoryPressure(.critical) = try decode(pressureLength) else {
    Issue.record("encoded memory pressure did not round trip")
    return
  }

  let terminateLength = try lengthOf { raw, _ in
    try SystemProtocol.encodeTerminateSoonEvent(deadline: 7_000, reason: 3, into: raw)
  }
  guard case .terminateSoon(7_000, 3) = try decode(terminateLength) else {
    Issue.record("encoded terminateSoon did not round trip")
    return
  }

  handleStorage[0] = Handle(raw: 0x51)
  let deliveredLength = try lengthOf { raw, handles in
    try SystemProtocol.encodeGrantDeliveredEvent(
      requestId: 19, node: Handle(raw: 0x51), grantId: GrantId(low: 5, high: 6),
      into: raw, handles: handles)
  }
  guard case .grantDelivered(19, Handle(raw: 0x51), GrantId(low: 5, high: 6)) =
    try decode(deliveredLength, handles: 1)
  else {
    Issue.record("encoded grantDelivered did not round trip")
    return
  }

  let revokedLength = try lengthOf { raw, _ in
    try SystemProtocol.encodeGrantRevokedEvent(
      grantId: GrantId(low: 7, high: 8), reason: 2, into: raw)
  }
  guard case .grantRevoked(GrantId(low: 7, high: 8), 2) = try decode(revokedLength) else {
    Issue.record("encoded grantRevoked did not round trip")
    return
  }

  let expiredLength = try lengthOf { raw, _ in
    try SystemProtocol.encodeGrantExpiredEvent(grantId: GrantId(low: 9, high: 10), into: raw)
  }
  guard case .grantExpired(GrantId(low: 9, high: 10)) = try decode(expiredLength) else {
    Issue.record("encoded grantExpired did not round trip")
    return
  }

  handleStorage[0] = Handle(raw: 0x88)
  let entitlementLength = try lengthOf { raw, handles in
    try SystemProtocol.encodeEntitlementChangedEvent(
      page: Handle(raw: 0x88), into: raw, handles: handles)
  }
  guard case .entitlementChanged(Handle(raw: 0x88)) = try decode(entitlementLength, handles: 1)
  else {
    Issue.record("encoded entitlementChanged did not round trip")
    return
  }

  var power = [UInt8](repeating: 0, count: PowerInfo.byteCount)
  power.withUnsafeMutableBytes { record in
    Wire.put(UInt32(88), record, 0)
    Wire.put(UInt32(2), record, 4)
    Wire.put(UInt32(1), record, 8)
    Wire.put(UInt32(2), record, 12)
    record[16] = 1
    Wire.put(UInt64(300), record, 24)
    Wire.put(UInt64(0), record, 32)
    Wire.put(UInt32(12_000), record, 40)
    Wire.put(UInt32(20), record, 44)
    Wire.put(UInt32(30), record, 48)
    Wire.put(UInt64(1234), record, 56)
  }
  let powerLength = try power.withUnsafeBytes { record in
    try lengthOf { raw, _ in
      try SystemProtocol.encodePowerChangedEvent(info: record, into: raw)
    }
  }
  guard case .powerChanged(let powerInfo) = try decode(powerLength),
    powerInfo.batteryPercent == 88 && powerInfo.cpuThrottlePercent == 20
  else {
    Issue.record("encoded powerChanged did not round trip")
    return
  }
  // A producer is not the only strict side: the same reserved byte makes
  // the encoded event malformed when it arrives.
  messageStorage[MessageHeader.byteCount + 17] = 1
  refused { _ = try decode(powerLength) }

  let thermalLength = try lengthOf { raw, _ in
    try SystemProtocol.encodeThermalChangedEvent(level: .critical, into: raw)
  }
  guard case .thermalChanged(.critical) = try decode(thermalLength) else {
    Issue.record("encoded thermalChanged did not round trip")
    return
  }
  // The thermal level is typed on both sides. A raw value outside nominal
  // through critical on the wire is malformed evidence, not a fourth state.
  messageStorage[MessageHeader.byteCount] = 4
  refused { _ = try decode(thermalLength) }

  let summary: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
  let networkLength = try summary.withUnsafeBytes { summaryBytes in
    try lengthOf { raw, _ in
      try SystemProtocol.encodeNetworkChangedEvent(summary: summaryBytes, into: raw)
    }
  }
  guard case .networkChanged(let decodedSummary) = try decode(networkLength),
    decodedSummary.count == summary.count,
    decodedSummary.elementsEqual(summary)
  else {
    Issue.record("encoded networkChanged did not round trip")
    return
  }

  let deviceLength = try lengthOf { raw, _ in
    try SystemProtocol.encodeDeviceChangedEvent(
      deviceClass: .camera, deviceId: 91, added: true, into: raw)
  }
  guard case .deviceChanged(.camera, 91, true) = try decode(deviceLength) else {
    Issue.record("encoded deviceChanged did not round trip")
    return
  }

  let path = bytes("Volumes/Card")
  let volumeLength = try path.withUnsafeBytes { pathBytes in
    try lengthOf { raw, _ in
      try SystemProtocol.encodeVolumeChangedEvent(mounted: true, path: pathBytes, into: raw)
    }
  }
  try messageStorage.withUnsafeBytes { raw in
    let event = try SystemEvent(
      bytes: UnsafeRawBufferPointer(rebasing: raw[..<volumeLength]),
      handles: UnsafeBufferPointer(start: nil, count: 0))
    guard case .volumeChanged(true, let decodedPath) = event else {
      Issue.record("encoded volumeChanged did not round trip")
      return
    }
    #expect(string(decodedPath) == "Volumes/Card")
  }

  let locale = bytes("français")
  let localeLength = try locale.withUnsafeBytes { localeBytes in
    try lengthOf { raw, _ in
      try SystemProtocol.encodeLocaleChangedEvent(locale: localeBytes, into: raw)
    }
  }
  guard case .localeChanged(let decodedLocale) = try decode(localeLength),
    string(decodedLocale) == "français"
  else {
    Issue.record("encoded localeChanged did not round trip")
    return
  }

  var realtime = [UInt8](repeating: 0, count: RealtimeDetails.byteCount)
  realtime.withUnsafeMutableBytes { record in
    Wire.put(Int64(-40), record, 0)
    record[8] = 1
    Wire.put(UInt64(123), record, 16)
    Wire.put(UInt64(4), record, 24)
  }
  let timeLength = try realtime.withUnsafeBytes { record in
    try lengthOf { raw, _ in
      try SystemProtocol.encodeTimeChangedEvent(details: record, into: raw)
    }
  }
  guard case .timeChanged(let details) = try decode(timeLength),
    details.monotonicOffset == -40 && details.synchronised && details.lastSet == 123
  else {
    Issue.record("encoded timeChanged did not round trip")
    return
  }
  messageStorage[MessageHeader.byteCount + 9] = 1
  refused { _ = try decode(timeLength) }
}

@Test func systemReadEventDeliversKnownEventsAndClosesMalformedHandlePayloads() throws {
  try onEveryISA(raw: [TarwinCall.channelRead: 5, TarwinCall.handleClose: 1]) { tessera, seen in
    var lifecycleBytes = [UInt8](repeating: 0, count: 128)
    let lifecycleLength = try lifecycleBytes.withUnsafeMutableBytes { raw in
      try SystemProtocol.encodeLifecycleEvent(
        sequence: 52, state: .suspending, deadline: 9_000, needsAck: true, into: raw)
    }
    var entitlementBytes = [UInt8](repeating: 0, count: 128)
    var encoderHandles = [Handle](repeating: .invalid, count: 1)
    let entitlementLength = try entitlementBytes.withUnsafeMutableBytes { raw in
      try encoderHandles.withUnsafeMutableBufferPointer { handles in
        try SystemProtocol.encodeEntitlementChangedEvent(
          page: Handle(raw: 0x88), into: raw, handles: handles)
      }
    }
    var unknownBytes = [UInt8](repeating: 0, count: 128)
    let unknownLength = try unknownBytes.withUnsafeMutableBytes { raw in
      var encoder = MessageEncoder(
        bytes: raw,
        header: MessageHeader(
          ordinal: 0xF07E_0001, flags: [.event], version: SystemProtocol.version))
      encoder.put(UInt64(1))
      return try encoder.finish()
    }
    let transportHandles: [UInt64] = [0x88, 0x99]
    // 0: lifecycle without handles; 1: an unknown future event with opaque
    // handles; 2: a one-handle known event malformed by two handles.
    var stage = 0
    var closed: [UInt64] = []
    seen.rawAnswer = { number, words in
      switch number {
      case TarwinCall.channelRead:
        if stage == 2 {
          _ = entitlementBytes.withUnsafeBytes { raw in
            poke(words[1], from: UnsafeRawBufferPointer(rebasing: raw[..<entitlementLength]))
          }
          _ = transportHandles.withUnsafeBytes { poke(words[3], from: $0) }
          return CallResult(first: UInt64(entitlementLength), second: UInt64(transportHandles.count))
        }
        if stage == 1 {
          _ = unknownBytes.withUnsafeBytes { raw in
            poke(words[1], from: UnsafeRawBufferPointer(rebasing: raw[..<unknownLength]))
          }
          _ = transportHandles.withUnsafeBytes { poke(words[3], from: $0) }
          return CallResult(first: UInt64(unknownLength), second: UInt64(transportHandles.count))
        }
        _ = lifecycleBytes.withUnsafeBytes { raw in
          poke(words[1], from: UnsafeRawBufferPointer(rebasing: raw[..<lifecycleLength]))
        }
        return CallResult(first: UInt64(lifecycleLength), second: 0)
      case TarwinCall.handleClose:
        closed.append(words[0])
        return CallResult()
      default:
        return CallResult()
      }
    }

    var message = [UInt8](repeating: 0, count: 256)
    var arrived = [Handle](repeating: .invalid, count: 4)
    let delivery = try message.withUnsafeMutableBytes { raw in
      try arrived.withUnsafeMutableBufferPointer { handles in
        try tessera.systemReadEvent(Handle(raw: 22), bytes: raw, handles: handles)
      }
    }
    #expect(delivery.handles == 0)
    guard case .lifecycle(52, .suspending, .some(9_000), true) = delivery.event else {
      Issue.record("systemReadEvent decoded the wrong lifecycle event")
      return
    }

    // A future ordinal remains valid opaque input. Its handles are not
    // interpreted or closed: the delivery count is the ownership boundary in
    // the caller's original handle storage.
    stage = 1
    let future = try message.withUnsafeMutableBytes { raw in
      try arrived.withUnsafeMutableBufferPointer { handles in
        try tessera.systemReadEvent(Handle(raw: 22), bytes: raw, handles: handles)
      }
    }
    #expect(future.handles == transportHandles.count)
    guard case .unknown(0xF07E_0001) = future.event else {
      Issue.record("systemReadEvent did not preserve an unknown event")
      return
    }
    #expect(closed.isEmpty)

    // Two delivered handles make a one-handle event malformed. They have
    // nevertheless entered the process, so the composition must close every
    // one before surfacing the refusal; the scratch slots are cleared to keep
    // a later owner from closing them again.
    stage = 2
    refused {
      try message.withUnsafeMutableBytes { raw in
        try arrived.withUnsafeMutableBufferPointer { handles in
          _ = try tessera.systemReadEvent(Handle(raw: 22), bytes: raw, handles: handles)
        }
      }
    }
    #expect(closed == transportHandles)
    #expect(arrived.allSatisfy { !$0.isValid })
  }
}

@Test func systemEventEncodingRefusesNoncanonicalInputBeforeWriting() throws {
  var messageStorage = [UInt8](repeating: 0xAA, count: 128)
  var handleStorage = [Handle](repeating: .invalid, count: 1)
  messageStorage.withUnsafeMutableBytes { raw in
    handleStorage.withUnsafeMutableBufferPointer { handles in
      #expect(
        (try? SystemProtocol.encodeEntitlementChangedEvent(
          page: .invalid, into: raw, handles: handles)) == nil)
      let malformed: [UInt8] = [0xED, 0xA0, 0x80]
      malformed.withUnsafeBytes { text in
        #expect((try? SystemProtocol.encodeLocaleChangedEvent(locale: text, into: raw)) == nil)
        #expect(
          (try? SystemProtocol.encodeVolumeChangedEvent(mounted: true, path: text, into: raw)) == nil)
      }
      let unalignedSummary: [UInt8] = [1]
      unalignedSummary.withUnsafeBytes { summary in
        #expect(
          (try? SystemProtocol.encodeNetworkChangedEvent(summary: summary, into: raw)) == nil)
      }
    }
  }

  var power = [UInt8](repeating: 0, count: PowerInfo.byteCount)
  power[17] = 1
  power.withUnsafeBytes { record in
    messageStorage.withUnsafeMutableBytes { raw in
      #expect((try? SystemProtocol.encodePowerChangedEvent(info: record, into: raw)) == nil)
    }
  }
  var realtime = [UInt8](repeating: 0, count: RealtimeDetails.byteCount)
  realtime[9] = 1
  realtime.withUnsafeBytes { record in
    messageStorage.withUnsafeMutableBytes { raw in
      #expect((try? SystemProtocol.encodeTimeChangedEvent(details: record, into: raw)) == nil)
    }
  }
}

@Test func theStartupMessageYieldsItsHandlesByTag() throws {
  func message(entries: [(UInt32, UInt32)], magic: UInt32 = StartupMessage.magic) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 48 + entries.count * 8)
    out.withUnsafeMutableBytes { raw in
      raw.storeBytes(of: magic.littleEndian, toByteOffset: 0, as: UInt32.self)
      raw.storeBytes(of: StartupMessage.version.littleEndian, toByteOffset: 4, as: UInt32.self)
      raw.storeBytes(of: UInt32(entries.count).littleEndian, toByteOffset: 8, as: UInt32.self)
      raw.storeBytes(of: UInt32(1).littleEndian, toByteOffset: 12, as: UInt32.self)
      raw.storeBytes(of: UInt64(0xA11).littleEndian, toByteOffset: 16, as: UInt64.self)
      raw.storeBytes(of: UInt64(42).littleEndian, toByteOffset: 24, as: UInt64.self)
      for (i, entry) in entries.enumerated() {
        raw.storeBytes(of: entry.0.littleEndian, toByteOffset: 48 + i * 8, as: UInt32.self)
        raw.storeBytes(of: entry.1.littleEndian, toByteOffset: 52 + i * 8, as: UInt32.self)
      }
    }
    return out
  }
  let handles = [Handle(raw: 0x1), Handle(raw: 0x2), Handle(raw: 0x3)]
  func parse(_ bytes: [UInt8], _ handles: [Handle]) throws -> StartupMessage {
    try bytes.withUnsafeBytes { raw in
      try handles.withUnsafeBufferPointer { try StartupMessage(bytes: raw, handles: $0) }
    }
  }
  let good = message(entries: [
    (StartupTag.system.rawValue, 2), (StartupTag.presence.rawValue, 0),
    (StartupTag.job.rawValue, 1),
  ])
  try good.withUnsafeBytes { raw in
    try handles.withUnsafeBufferPointer { handles in
      let startup = try StartupMessage(bytes: raw, handles: handles)
      #expect(startup.handle(.system) == Handle(raw: 0x3))
      #expect(startup.handle(.presence) == Handle(raw: 0x1))
      #expect(startup.handle(.job) == Handle(raw: 0x2))
      #expect(startup.handle(.bundle) == nil)
      #expect(startup.processId == 42 && startup.appId == 0xA11)
      #expect(startup.flags.contains(.isMainProcess))
    }
  }
  // Wrong magic, an index past the handles, one handle named twice, and a
  // length that disagrees with the count are all refused.
  refused { _ = try parse(message(entries: [], magic: 0x1234), []) }
  refused { _ = try parse(message(entries: [(1, 5)]), [handles[0]]) }
  refused { _ = try parse(message(entries: [(1, 0), (2, 0)]), [handles[0], handles[1]]) }
  refused { _ = try parse(good + [0, 0, 0, 0, 0, 0, 0, 0], handles) }
  refused { _ = try parse(good, [handles[0]]) }
}

@Test func entitlementsAreFoundByName() throws {
  let names = ["tessera.debug.attach", "tessera.network.client", "tessera.power.wakelock"]
  var page = [UInt8](repeating: 0, count: 512)
  func encode(_ names: [String], into page: inout [UInt8]) throws -> Int {
    try page.withUnsafeMutableBytes { raw in
      // The page is a bare body: encode through a message and drop the header.
      var scratch = [UInt8](repeating: 0, count: raw.count + MessageHeader.byteCount)
      let length = try scratch.withUnsafeMutableBytes { scratch in
        var e = MessageEncoder(bytes: scratch, header: MessageHeader(ordinal: 0, version: 0))
        e.beginVector(count: names.count)
        for name in names {
          bytes(name).withUnsafeBytes { e.put(bytes: $0) }
          let hasValue = name.hasSuffix("client")
          e.putPresence(hasValue)
          if hasValue { bytes("outbound").withUnsafeBytes { e.put(bytes: $0) } }
        }
        return try e.finish()
      }
      raw.copyBytes(from: scratch[MessageHeader.byteCount..<length])
      return length - MessageHeader.byteCount
    }
  }
  let length = try encode(names, into: &page)
  var offsets = [UInt32](repeating: 0, count: 8)
  try page.withUnsafeBytes { raw in
    try offsets.withUnsafeMutableBufferPointer { offsets in
      let set = try EntitlementSet(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<length]), offsets: offsets)
      for name in names { #expect(bytes(name).withUnsafeBytes { set.contains($0) }) }
      #expect(!bytes("tessera.power.wake").withUnsafeBytes { set.contains($0) })
      #expect(!bytes("").withUnsafeBytes { set.contains($0) })
      let value = bytes("tessera.network.client").withUnsafeBytes { set.value($0) }
      #expect(value.map(string) == "outbound")
      #expect(bytes("tessera.debug.attach").withUnsafeBytes { set.value($0) } == nil)
    }
  }
  // A Unicode name is valid UTF-8 and binary-searches by its bytes.
  var unicodePage = [UInt8](repeating: 0, count: 512)
  let unicodeLength = try encode(["tessera.ünïcode"], into: &unicodePage)
  try unicodePage.withUnsafeBytes { raw in
    try offsets.withUnsafeMutableBufferPointer { offsets in
      let set = try EntitlementSet(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<unicodeLength]), offsets: offsets)
      #expect(bytes("tessera.ünïcode").withUnsafeBytes { set.contains($0) })
    }
  }

  // An unsorted page would make lookups miss: it is refused whole.
  var unsorted = [UInt8](repeating: 0, count: 512)
  let unsortedLength = try encode(names.reversed(), into: &unsorted)
  unsorted.withUnsafeBytes { raw in
    offsets.withUnsafeMutableBufferPointer { offsets in
      refused {
        _ = try EntitlementSet(
          bytes: UnsafeRawBufferPointer(rebasing: raw[..<unsortedLength]), offsets: offsets)
      }
    }
  }

  // A name is the wire format's String type, never arbitrary bytes. The
  // opaque value may carry those bytes; the surrogate sequence here is not
  // UTF-8 and the page is refused whole.
  var malformed = [UInt8](repeating: 0, count: 128)
  let malformedLength = try malformed.withUnsafeMutableBytes { raw -> Int in
    var scratch = [UInt8](repeating: 0, count: raw.count + MessageHeader.byteCount)
    let length = try scratch.withUnsafeMutableBytes { scratch -> Int in
      var e = MessageEncoder(bytes: scratch, header: MessageHeader(ordinal: 0, version: 0))
      e.beginVector(count: 1)
      [UInt8]([0xED, 0xA0, 0x80]).withUnsafeBytes { e.put(bytes: $0) }
      e.putPresence(false)
      return try e.finish()
    }
    raw.copyBytes(from: scratch[MessageHeader.byteCount..<length])
    return length - MessageHeader.byteCount
  }
  malformed.withUnsafeBytes { raw in
    offsets.withUnsafeMutableBufferPointer { offsets in
      refused {
        _ = try EntitlementSet(
          bytes: UnsafeRawBufferPointer(rebasing: raw[..<malformedLength]), offsets: offsets)
      }
    }
  }
}

@Test func pathSyntaxFollowsTheNamespaceRules() {
  func check(_ path: String, single: Bool = false) -> TesseraError? {
    bytes(path).withUnsafeBytes { raw -> TesseraError? in
      do throws(TesseraError) {
        try Path.validate(raw, singleComponent: single)
        return nil
      } catch { return error }
    }
  }
  for good in ["", "a", "a/b/c", "..hidden", "file.tar.gz", "a/...", "a.", "x./y", "ünï/cödé", "\u{7F}"] {
    #expect(check(good) == nil, "\(good)")
  }
  // A path is UTF-8. The detail is the first byte of malformed input.
  let malformed: [UInt8] = [0x61, 0x2F, 0xED, 0xA0, 0x80]
  let malformedError = malformed.withUnsafeBytes { raw -> TesseraError? in
    do throws(TesseraError) {
      try Path.validate(raw)
      return nil
    } catch { return error }
  }
  #expect(malformedError?.code == .invalidPath && malformedError?.detail == 2)
  #expect(check("name", single: true) == nil)
  #expect(check("a/b", single: true)?.code == .invalidPath)
  #expect(check("", single: true)?.code == .invalidPath)
  // The detail is the offset of the offending byte.
  #expect(check("ab/./c")?.detail == 3)
  #expect(check("ab\u{1}")?.detail == 2)
  #expect(check("/a")?.code == .invalidPath)
  #expect(check("a/b/..")?.code == .invalidPath)
  let longComponent = String(repeating: "x", count: Path.maximumComponentBytes + 1)
  #expect(check(longComponent)?.code == .nameTooLong)
  #expect(check(String(repeating: "x", count: Path.maximumComponentBytes)) == nil)
  let longPath = Array(repeating: "abcdefgh", count: Path.maximumBytes / 8).joined(separator: "/")
  #expect(check(longPath)?.code == .nameTooLong)
}

@Test func thePowerPageIsReadOnlyWhenConsistent() {
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { page.deallocate() }
  page.initializeMemory(as: UInt8.self, repeating: 0)
  page.storeBytes(of: UInt32(64).littleEndian, toByteOffset: 0, as: UInt32.self)
  page.storeBytes(of: UInt64(2).littleEndian, toByteOffset: 64, as: UInt64.self)
  let reader = PowerPage(page: UnsafeRawBufferPointer(page))!
  #expect(reader.read()?.batteryPercent == 64)
  // A writer inside an update: no record, rather than a torn one.
  page.storeBytes(of: UInt64(3).littleEndian, toByteOffset: 64, as: UInt64.self)
  #expect(reader.read() == nil)
  // A finished update is visible again; an out-of-range field is not data.
  page.storeBytes(of: UInt32(30).littleEndian, toByteOffset: 0, as: UInt32.self)
  page.storeBytes(of: UInt64(4).littleEndian, toByteOffset: 64, as: UInt64.self)
  #expect(reader.read()?.batteryPercent == 30)
  page.storeBytes(of: UInt32(250).littleEndian, toByteOffset: 0, as: UInt32.self)
  #expect(reader.read() == nil)
  page.storeBytes(of: PowerInfo.noBattery.littleEndian, toByteOffset: 0, as: UInt32.self)
  #expect(reader.read()?.batteryPercent == PowerInfo.noBattery)
}

@Test func powerReadFromItsPageNeverEntersTheKernel() throws {
  try onEveryISA { tessera, _ in
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    page.initializeMemory(as: UInt8.self, repeating: 0)
    let reader = try #require(PowerPage(page: UnsafeRawBufferPointer(page)))

    // The writer's initial zero sequence is "not published yet", not a
    // zeroed power record.
    do {
      _ = try tessera.powerRead(page: reader)
      Issue.record("an unpublished power page produced a record")
    } catch let error as TesseraError {
      #expect(error.code == .shouldWait)
    } catch {
      Issue.record("unexpected error \(error)")
    }
    #expect(tessera.gate.entries == 0)

    page.storeBytes(of: UInt32(64).littleEndian, toByteOffset: 0, as: UInt32.self)
    page.storeBytes(of: UInt64(2).littleEndian, toByteOffset: 64, as: UInt64.self)
    let info = try tessera.powerRead(page: reader)
    #expect(info.batteryPercent == 64)
    #expect(tessera.gate.entries == 0)

    // A publisher inside an update is a retryable wait, not a kernel entry.
    page.storeBytes(of: UInt64(3).littleEndian, toByteOffset: 64, as: UInt64.self)
    do {
      _ = try tessera.powerRead(page: reader)
      Issue.record("an updating power page produced a record")
    } catch let error as TesseraError {
      #expect(error.code == .shouldWait)
    } catch {
      Issue.record("unexpected error \(error)")
    }
    #expect(tessera.gate.entries == 0)

    // A consistent record outside the defined ranges is not data, and
    // still does not fall back into the kernel.
    page.storeBytes(of: UInt32(250).littleEndian, toByteOffset: 0, as: UInt32.self)
    page.storeBytes(of: UInt64(4).littleEndian, toByteOffset: 64, as: UInt64.self)
    do {
      _ = try tessera.powerRead(page: reader)
      Issue.record("an impossible power page produced a record")
    } catch let error as TesseraError {
      #expect(error.code == .badState)
    } catch {
      Issue.record("unexpected error \(error)")
    }
    #expect(tessera.gate.entries == 0)
  }
}

@Test func wakeLockInfoDecodesItsCanonicalObjectRecordOnEveryISA() throws {
  try onEveryISA(raw: [TarwinCall.objectInfo: 5]) { tessera, seen in
    let lock = Handle(raw: 0x5150)
    let reason = bytes("backup")
    var state = WakeLockInfo.State.revoked.rawValue
    var kind = WakeLockKind.network.rawValue
    var wire = [UInt8](repeating: 0, count: WakeLockInfo.byteCount)
    func rewriteReason(_ bytes: [UInt8]) {
      wire.withUnsafeMutableBytes { out in
        for index in 32..<WakeLockInfo.byteCount { out[index] = 0 }
        Wire.put(UInt64(bytes.count), out, 24)
        for index in bytes.indices { out[32 + index] = bytes[index] }
      }
    }
    wire.withUnsafeMutableBytes { out in
      Wire.put(state, out, 0)
      Wire.put(kind, out, 4)
      Wire.put(UInt64(0xA11), out, 8)
      Wire.put(UInt64(1_234), out, 16)
    }
    rewriteReason(reason)
    seen.rawAnswer = { _, words in
      wire.withUnsafeMutableBytes { out in
        Wire.put(state, out, 0)
        Wire.put(kind, out, 4)
      }
      return wire.withUnsafeBytes { raw in
        _ = poke(words[3], from: raw)
        return CallResult(first: UInt64(raw.count))
      }
    }

    let info = try tessera.wakeLockInfo(lock)
    #expect(info.state == .revoked)
    #expect(info.kind == .network)
    #expect(info.processId == 0xA11)
    #expect(info.deadline == 1_234)
    #expect(info.reasonCount == reason.count)
    #expect(info.withReasonBytes { string($0) } == "backup")
    #expect(seen.raw.count == 1)
    #expect(seen.raw[0].number == TarwinCall.objectInfo)
    let objectInfoWords = seen.raw[0].words
    #expect(objectInfoWords.count == 5)
    if objectInfoWords.count == 5 {
      #expect(objectInfoWords[0] == lock.raw)
      #expect(objectInfoWords[1] == UInt64(ObjectType.wakeLock.rawValue))
      #expect(objectInfoWords[2] == 1)
      #expect(objectInfoWords[4] == UInt64(WakeLockInfo.byteCount))
    }

    // A full-length reason is exactly representable inline.
    let full = [UInt8](repeating: 0x61, count: WakeLockInfo.maximumReasonBytes)
    rewriteReason(full)
    let longest = try tessera.wakeLockInfo(lock)
    #expect(longest.reasonCount == WakeLockInfo.maximumReasonBytes)
    #expect(longest.withReasonBytes { raw in raw.allSatisfy { $0 == 0x61 } })

    func badState(_ operation: () throws -> Void) {
      do {
        try operation()
        Issue.record("a malformed WakeLock record produced a value")
      } catch let error as TesseraError {
        #expect(error.code == .badState)
      } catch {
        Issue.record("unexpected error \(error)")
      }
    }

    // Enumeration values outside version 1, an impossible length and a short
    // producer answer are never partially decoded.
    state = 3
    badState { _ = try tessera.wakeLockInfo(lock) }
    state = WakeLockInfo.State.revoked.rawValue
    kind = 4
    badState { _ = try tessera.wakeLockInfo(lock) }
    kind = WakeLockKind.network.rawValue
    wire.withUnsafeMutableBytes { Wire.put(UInt64(65), $0, 24) }
    badState { _ = try tessera.wakeLockInfo(lock) }

    // Capacity after the significant reason has no meaning in version 1. It
    // is not part of the value and is not reinterpreted as canonical padding.
    rewriteReason(reason)
    wire.withUnsafeMutableBytes { $0[32 + reason.count] = 1 }
    let ignoringUnusedCapacity = try tessera.wakeLockInfo(lock)
    #expect(ignoringUnusedCapacity.withReasonBytes { string($0) } == "backup")

    rewriteReason(reason)
    seen.rawAnswer = { _, _ in CallResult(first: UInt64(WakeLockInfo.byteCount - 1)) }
    badState { _ = try tessera.wakeLockInfo(lock) }
  }
}

@Test func streamInfoRequiresTheCompleteObjectRecordOnEveryISA() throws {
  try onEveryISA(raw: [TarwinCall.objectInfo: 5]) { tessera, seen in
    let stream = Handle(raw: 0x5E)
    var bytesToWrite = StreamInfo.byteCount
    var wire = [UInt8](repeating: 0, count: StreamInfo.byteCount)
    wire.withUnsafeMutableBytes { out in
      Wire.put(StreamState.running.rawValue, out, 0)
      Wire.put(UInt64(801), out, 8)
      Wire.put(UInt64(2), out, 16)
      Wire.put(UInt64(97), out, 24)
      Wire.put(UInt64(1), out, 32)
      Wire.put(UInt32(7), out, 40)
      Wire.put(UInt64(0xD), out, 48)
      Wire.put(UInt32(8), out, 56)
      Wire.put(UInt32(4_096), out, 60)
    }
    seen.rawAnswer = { _, words in
      wire.withUnsafeBytes { raw in
        _ = poke(words[3], from: raw)
        return CallResult(first: UInt64(bytesToWrite))
      }
    }

    let info = try tessera.streamInfo(stream)
    #expect(info.state == .running)
    #expect(info.latency == 801)
    #expect(info.dropped == 2)
    #expect(info.delivered == 97)
    #expect(info.underruns == 1)
    #expect(info.deviceClass == 7)
    #expect(info.deviceId == 0xD)
    #expect(info.bufferCount == 8)
    #expect(info.bufferSize == 4_096)

    bytesToWrite = StreamInfo.byteCount - 1
    do {
      _ = try tessera.streamInfo(stream)
      Issue.record("a short stream record produced a value")
    } catch let error as TesseraError {
      #expect(error.code == .badState)
    } catch {
      Issue.record("unexpected error \(error)")
    }
  }
}

/// Word counts of the calls served by kernel packages outside the syscall
/// package, as their providers declare them.
let elsewhere: [UInt64: UInt32] = [
  TarwinCall.handleClose: 1, TarwinCall.handleDuplicate: 2, TarwinCall.handleReplace: 2,
  TarwinCall.syncWait32: 3,
  TarwinCall.syncWake: 2, TarwinCall.timerSet: 6, TarwinCall.timerSetPeriodic: 7,
  TarwinCall.jobCreate: 2, TarwinCall.grantRequest: 8, TarwinCall.portWait: 4,
  TarwinCall.objectSetName: 3, TarwinCall.memoryMap: 6, TarwinCall.memoryProtect: 3,
]

@Test func handleAndTimerCallsSendTheirWordsInOrder() throws {
  try onEveryISA(raw: elsewhere) { tessera, seen in
    seen.rawResult = CallResult(first: 0x4242)
    let copy = try tessera.handleDuplicate(Handle(raw: 0x11), rights: [.read, .wait])
    #expect(copy.raw == 0x4242)
    // The exact all-ones spelling is the inheritance sentinel; any other
    // use of reserved rights space is not a rights reduction and stays out
    // of the kernel. Replacement never accepts the sentinel.
    refused {
      _ = try tessera.handleDuplicate(Handle(raw: 0x11), rights: Rights(rawValue: 1 << 32))
    }
    refused {
      _ = try tessera.handleReplace(Handle(raw: 0x11), rights: Rights(rawValue: 1 << 32))
    }
    refused { _ = try tessera.handleReplace(Handle(raw: 0x11), rights: .same) }
    #expect(seen.raw.count == 1)
    try tessera.timerSetPeriodic(
      Handle(raw: 0x12), first: 100, period: 50, slack: 5, options: [.wake],
      port: Handle(raw: 0x9), key: 200)
    #expect(seen.raw.count == 2)
    #expect(seen.raw[0].words == [0x11, Rights([.read, .wait]).rawValue])
    #expect(
      seen.raw[1].words == [0x12, 100, 50, 5, UInt64(TimerOptions.wake.rawValue), 0x9, 200])
    // A period of zero would never be periodic.
    refused {
      try tessera.timerSetPeriodic(
        Handle(raw: 0x12), first: 100, period: 0, port: Handle(raw: 0x9), key: 201)
    }
    #expect(seen.raw.count == 2)
  }
}

@Test func objectAndThreadNamesAreUTF8BeforeEntry() throws {
  try onEveryISA(raw: elsewhere) { tessera, seen in
    let malformed: [UInt8] = [0xED, 0xA0, 0x80]
    try malformed.withUnsafeBytes { name in
      refused { try tessera.objectSetName(Handle(raw: 0x11), name: name) }
      refused { _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0, name: name) }
    }
    #expect(tessera.gate.entries == 0)
    #expect(seen.raw.isEmpty)

    try bytes("wörker").withUnsafeBytes { name in
      try tessera.objectSetName(Handle(raw: 0x11), name: name)
    }
    #expect(seen.raw.count == 1)
    #expect(seen.raw[0].number == TarwinCall.objectSetName)
  }
}

@Test func kernelErrorsSurfaceWithTheirCodeAndDetail() throws {
  try onEveryISA(raw: elsewhere) { tessera, seen in
    seen.rawResult = CallResult(
      status: UInt64(ErrorCode.notEntitled.rawValue) | 1 << 32, detail: 0x99)
    do {
      try tessera.handleClose(Handle(raw: 0x11))
      Issue.record("a failed close was reported as success")
    } catch let error as TesseraError {
      #expect(error.code == .notEntitled && error.detail == 0x99)
      // A policy failure always points at its audit record.
      #expect(error.flags & TesseraError.hasAuditReference != 0)
    } catch { Issue.record("unexpected error \(error)") }
  }
}

@Test func writableExecutableProtectionIsTheKernelsEntitlementDecision() throws {
  try onEveryISA(raw: elsewhere) { tessera, seen in
    seen.rawResult = CallResult(
      status: UInt64(ErrorCode.notEntitled.rawValue) | 1 << 32, detail: 0x99)
    let protection: Protection = [.read, .write, .execute]
    var mapped: TesseraError?
    do {
      _ = try tessera.memoryMap(
        Handle(raw: 0x31), offset: 0, length: 1 << 16, protection: protection)
    } catch let error as TesseraError { mapped = error } catch {
      Issue.record("unexpected error \(error)")
    }
    #expect(mapped?.code == .notEntitled && mapped?.detail == 0x99)
    #expect(seen.raw.count == 1)
    #expect(seen.raw[0].number == TarwinCall.memoryMap)
    #expect(
      seen.raw[0].words == [
        0x31, 0, 1 << 16, UInt64(protection.rawValue), 0, 0,
      ])

    var protected: TesseraError?
    do {
      try tessera.memoryProtect(base: 0x2000, length: 0x3000, protection: protection)
    } catch let error as TesseraError { protected = error } catch {
      Issue.record("unexpected error \(error)")
    }
    #expect(protected?.code == .notEntitled && protected?.detail == 0x99)
    #expect(seen.raw.count == 2)
    #expect(seen.raw[1].number == TarwinCall.memoryProtect)
    #expect(seen.raw[1].words == [0x2000, 0x3000, UInt64(protection.rawValue)])
  }
}

@Test func aWaitOnAChangedWordReturnsWithoutEnteringTheKernel() throws {
  try onEveryISA(raw: elsewhere) { tessera, seen in
    let word = UnsafeMutablePointer<Atomic<UInt32>>.allocate(capacity: 1)
    defer { word.deallocate() }
    word.initialize(to: Atomic(5))
    refused { try tessera.syncWait32(word, expected: 4, deadline: Deadline.never) }
    #expect(tessera.gate.entries == 0)
    try tessera.syncWait32(word, expected: 5, deadline: 1_000)
    #expect(seen.raw.count == 1)
    #expect(seen.raw[0].words == [UInt64(UInt(bitPattern: word)), 5, 1_000])
  }
}

@Test func anUncontendedOwnerLockMakesNoSystemCall() throws {
  try onEveryISA(raw: elsewhere) { tessera, seen in
    let word = UnsafeMutablePointer<Atomic<UInt32>>.allocate(capacity: 1)
    defer { word.deallocate() }
    word.initialize(to: Atomic(0))
    try OwnerLock.lock(word, thread: 7, kernel: &tessera)
    #expect(!OwnerLock.tryLock(word, thread: 8))
    // Taking it again from the owner would sleep forever: refused.
    refused { try OwnerLock.lock(word, thread: 7, kernel: &tessera) }
    try OwnerLock.unlock(word, thread: 7, kernel: &tessera)
    #expect(OwnerLock.tryLock(word, thread: 8))
    #expect(tessera.gate.entries == 0)
    // Releasing a word another thread owns is refused and changes nothing.
    refused { try OwnerLock.unlock(word, thread: 7, kernel: &tessera) }
    #expect(!OwnerLock.tryLock(word, thread: 9))
  }
}

@Test func ownerLockRefusesThreadIdentifiersOutsideTheOwnerField() throws {
  try onEveryISA(raw: elsewhere) { tessera, _ in
    let word = UnsafeMutablePointer<Atomic<UInt32>>.allocate(capacity: 1)
    defer { word.deallocate() }
    word.initialize(to: Atomic(0))

    // Zero and every identifier with bit 31 set are malformed, never
    // truncated into another thread's identity.
    #expect(!OwnerLock.tryLock(word, thread: 0))
    #expect(!OwnerLock.tryLock(word, thread: OwnerLock.waiters))
    #expect(!OwnerLock.tryLock(word, thread: 7 | OwnerLock.waiters))
    #expect(word.pointee.load(ordering: .sequentiallyConsistent) == 0)
    #expect(refusal { try OwnerLock.lock(word, thread: 0, kernel: &tessera) } == .invalidArgument)
    #expect(
      refusal { try OwnerLock.lock(word, thread: 7 | OwnerLock.waiters, kernel: &tessera) }
        == .invalidArgument)

    // The largest owner-field identifier is valid and distinct from the
    // malformed word with the waiters bit set.
    #expect(OwnerLock.tryLock(word, thread: OwnerLock.ownerMask))
    #expect(word.pointee.load(ordering: .sequentiallyConsistent) == OwnerLock.ownerMask)
    #expect(
      refusal {
        try OwnerLock.unlock(
          word, thread: OwnerLock.ownerMask | OwnerLock.waiters, kernel: &tessera)
      } == .invalidArgument)
    #expect(word.pointee.load(ordering: .sequentiallyConsistent) == OwnerLock.ownerMask)
    try OwnerLock.unlock(word, thread: OwnerLock.ownerMask, kernel: &tessera)
    #expect(word.pointee.load(ordering: .sequentiallyConsistent) == 0)
    #expect(tessera.gate.entries == 0)
  }
}

@Test func aContendedOwnerLockSleepsOnTheOwnerAndWakesOneWaiter() throws {
  try onEveryISA(raw: elsewhere) { tessera, seen in
    let word = UnsafeMutablePointer<Atomic<UInt32>>.allocate(capacity: 1)
    defer { word.deallocate() }
    word.initialize(to: Atomic(0))
    #expect(OwnerLock.tryLock(word, thread: 7))
    // Thread 8 finds the word held and times out waiting for it. The kernel
    // was handed a word whose low bits still name the owner, which is what
    // lets it lend thread 8's scheduling context to thread 7.
    seen.rawResult = CallResult(status: UInt64(ErrorCode.timeout.rawValue) | 1 << 32)
    refused { try OwnerLock.lock(word, thread: 8, deadline: 500, kernel: &tessera) }
    #expect(seen.raw.count == 1)
    #expect(seen.raw[0].number == TarwinCall.syncWait32)
    let expected = UInt32(truncatingIfNeeded: seen.raw[0].words[1])
    #expect(expected & OwnerLock.ownerMask == 7)
    #expect(expected & OwnerLock.waiters != 0)
    // The owner's release now has someone to wake: exactly one waiter.
    seen.rawResult = CallResult(first: 1)
    try OwnerLock.unlock(word, thread: 7, kernel: &tessera)
    #expect(seen.raw.count == 2)
    #expect(seen.raw[1].number == TarwinCall.syncWake)
    #expect(seen.raw[1].words[1] == 1)
    #expect(OwnerLock.tryLock(word, thread: 8))
  }
}



@Test func undefinedFileAndNamespaceWireFlagsAreRefusedBeforeKernelEntry() throws {
  let counts: [UInt64: UInt32] = [
    TarwinCall.fileOpen: 4, TarwinCall.fileAllocate: 6,
    TarwinCall.nodeCreate: 8, TarwinCall.nodeDelete: 6, TarwinCall.nodeRename: 9,
    TarwinCall.nodeSetAttributes: 4, TarwinCall.nodeWatch: 2,
  ]
  try onEveryISA(raw: counts) { tessera, seen in
    let text = bytes("x")
    try text.withUnsafeBytes { name in
      let entries = tessera.gate.entries
      let node = Handle(raw: 0x20), port = Handle(raw: 0x9)
      refused {
        try tessera.fileOpen(node, mode: OpenMode(rawValue: 1 << 6).union(.read), port: port, key: 1)
      }
      refused {
        try tessera.fileAllocate(
          Handle(raw: 0x21), offset: 0, length: 1,
          options: AllocateOptions(rawValue: 1 << 2), port: port, key: 1)
      }
      refused {
        try tessera.nodeCreate(
          directory: node, name: name, kind: .file,
          options: CreateOptions(rawValue: 1 << 2), rights: .same, port: port, key: 1)
      }
      refused {
        try tessera.nodeCreate(
          directory: node, name: name, kind: .file,
          options: [.exclusive, .openExisting], rights: .same, port: port, key: 1)
      }
      refused {
        try tessera.nodeDelete(
          directory: node, name: name, options: DeleteOptions(rawValue: 1 << 2), port: port,
          key: 1)
      }
      refused {
        try tessera.nodeRename(
          fromDirectory: node, fromName: name, toDirectory: node, toName: name,
          options: RenameOptions(rawValue: 1 << 2), port: port, key: 1)
      }
      refused {
        try tessera.nodeSetAttributes(
          node, attributes: NodeAttributes(mask: 1 << 4), port: port, key: 1)
      }
      refused {
        try tessera.nodeSetAttributes(
          node, attributes: NodeAttributes(mask: 1, attributes: 1 << 4), port: port, key: 1)
      }
      refused {
        _ = try tessera.nodeWatch(node, mask: WatchMask(rawValue: (1 << 1) | (1 << 9)))
      }
      refused {
        try tessera.nodeLookup(
          base: node, path: name, rights: Rights(rawValue: 1 << 32), port: port, key: 1)
      }
      refused {
        try tessera.nodeCreate(
          directory: node, name: name, kind: .file, rights: .same, port: port, key: 1)
      }
      refused {
        try tessera.sharedContainerOpen(id: name, rights: .same, port: port, key: 1)
      }
      refused {
        try tessera.sharedContainerOpen(
          id: name, rights: Rights(rawValue: 1 << 32), port: port, key: 1)
      }
      #expect(tessera.gate.entries == entries)
      // Truncate-only is a real open mode: it mutates the file even though
      // it is neither a read nor a write access bit.
      try tessera.fileOpen(node, mode: .truncate, port: port, key: 2)
      #expect(tessera.gate.entries == entries + 1)
      #expect(seen.raw.count == 1)
      #expect(seen.raw[0].number == TarwinCall.fileOpen)
      #expect(seen.raw[0].words[1] == UInt64(OpenMode.truncate.rawValue))
    }
  }
}

@Test func nodeObjectInfoDecodesAndRefusesMalformedRecordsOnEveryISA() throws {
  try onEveryISA(raw: [TarwinCall.objectInfo: 5]) { tessera, seen in
    let node = Handle(raw: 0xD00D)
    var bytesToWrite = UInt64(NodeInfo.byteCount)
    var wire = [UInt8](repeating: 0, count: NodeInfo.byteCount)
    func encode() {
      wire.withUnsafeMutableBytes { out in
        Wire.put(NodeKind.directory.rawValue, out, 0)
        Wire.put(UInt32(0x15), out, 4)
        Wire.put(UInt64(65_536), out, 8)
        Wire.put(UInt64(902), out, 16)
        Wire.put(UInt64(44), out, 24)
        Wire.put(UInt64(100), out, 32)
        Wire.put(UInt64(200), out, 40)
        Wire.put(UInt64(300), out, 48)
        Wire.put(UInt64(400), out, 56)
        Wire.put(Rights.read.rawValue | Rights.traverse.rawValue, out, 64)
        Wire.put(UInt64(0x111), out, 72)
        Wire.put(UInt64(0x222), out, 80)
        Wire.put(UInt64(9_999), out, 88)
        Wire.put(GrantLifetime.persistent.rawValue, out, 96)
        Wire.put(UInt32(0x9), out, 100)
        Wire.put(UInt32(4_096), out, 104)
        Wire.put(UInt32(0), out, 108)
        Wire.put(UInt64(131_072), out, 112)
        Wire.put(UInt64(0), out, 120)
      }
    }
    wire.withUnsafeMutableBytes { out in
      Wire.put(NodeKind.directory.rawValue, out, 0)
      Wire.put(UInt32(0x15), out, 4)
      Wire.put(UInt64(65_536), out, 8)
      Wire.put(UInt64(902), out, 16)
      Wire.put(UInt64(44), out, 24)
      Wire.put(UInt64(100), out, 32)
      Wire.put(UInt64(200), out, 40)
      Wire.put(UInt64(300), out, 48)
      Wire.put(UInt64(400), out, 56)
      Wire.put(Rights.read.rawValue | Rights.traverse.rawValue, out, 64)
      Wire.put(UInt64(0x111), out, 72)
      Wire.put(UInt64(0x222), out, 80)
      Wire.put(UInt64(9_999), out, 88)
      Wire.put(GrantLifetime.persistent.rawValue, out, 96)
      Wire.put(UInt32(0x9), out, 100)
      Wire.put(UInt32(4_096), out, 104)
      Wire.put(UInt64(131_072), out, 112)
    }
    encode()
    seen.rawAnswer = { _, words in
      wire.withUnsafeBytes { raw in
        _ = poke(words[3], from: raw)
      }
      return CallResult(first: bytesToWrite)
    }

    let info = try tessera.nodeObjectInfo(node)
    #expect(info.kind == NodeKind.directory.rawValue)
    #expect(info.flags == 0x15)
    #expect(info.size == 65_536 && info.allocated == 131_072)
    #expect(info.nodeId == 902 && info.volumeId == 44)
    #expect(info.created == 100 && info.modified == 200 && info.accessed == 300 && info.changed == 400)
    #expect(info.rights == [.read, .traverse])
    #expect(info.grantId == GrantId(low: 0x111, high: 0x222) && info.grantExpiry == 9_999)
    #expect(info.lifetime == GrantLifetime.persistent.rawValue)
    #expect(info.attributes == 0x9 && info.blockSize == 4_096)
    #expect(seen.raw.count == 1)
    let words = seen.raw[0].words
    #expect(words[0] == node.raw)
    #expect(words[1] == UInt64(ObjectType.node.rawValue))
    #expect(words[2] == 1)
    #expect(words[4] == UInt64(NodeInfo.byteCount))

    func malformed(_ mutate: (UnsafeMutableRawBufferPointer) -> Void) {
      encode()
      wire.withUnsafeMutableBytes(mutate)
      do {
        _ = try tessera.nodeObjectInfo(node)
        Issue.record("a malformed Node record produced a value")
      } catch let error as TesseraError {
        #expect(error.code == .badState)
      } catch {
        Issue.record("unexpected error \(error)")
      }
    }
    malformed { Wire.put(UInt32(5), $0, 0) }
    malformed { Wire.put(UInt32(1 << 5), $0, 4) }
    malformed { Wire.put(UInt64(1 << 32), $0, 64) }
    malformed { Wire.put(UInt32(3), $0, 96) }
    malformed { Wire.put(UInt32(1 << 4), $0, 100) }
    malformed { Wire.put(UInt32(1), $0, 108) }
    malformed { Wire.put(UInt64(1), $0, 120) }

    encode()
    bytesToWrite = UInt64(NodeInfo.byteCount - 1)
    do {
      _ = try tessera.nodeObjectInfo(node)
      Issue.record("a short Node record produced a value")
    } catch let error as TesseraError {
      #expect(error.code == .badState)
    } catch {
      Issue.record("unexpected error \(error)")
    }
  }
}

@Test func fileObjectInfoDecodesAndRefusesMalformedRecordsOnEveryISA() throws {
  try onEveryISA(raw: [TarwinCall.objectInfo: 5]) { tessera, seen in
    let file = Handle(raw: 0xF11E)
    var bytesToWrite = UInt64(FileInfo.byteCount)
    var wire = [UInt8](repeating: 0, count: FileInfo.byteCount)
    func encode() {
      wire.withUnsafeMutableBytes { out in
        Wire.put(UInt64(12_345), out, 0)
        Wire.put(UInt64(16_384), out, 8)
        Wire.put(UInt64(777), out, 16)
        Wire.put(UInt32(4_096), out, 24)
        Wire.put(OpenMode.read.rawValue | OpenMode.noCache.rawValue, out, 28)
        Wire.put(UInt64(902), out, 32)
        Wire.put(UInt64(44), out, 40)
      }
    }
    encode()
    seen.rawAnswer = { _, words in
      wire.withUnsafeBytes { raw in
        _ = poke(words[3], from: raw)
      }
      return CallResult(first: bytesToWrite)
    }

    let info = try tessera.fileObjectInfo(file)
    #expect(info.size == 12_345 && info.allocated == 16_384 && info.modified == 777)
    #expect(info.blockSize == 4_096)
    #expect(info.mode == [.read, .noCache])
    #expect(info.nodeId == 902 && info.volumeId == 44)
    #expect(seen.raw.count == 1)
    let words = seen.raw[0].words
    #expect(words[0] == file.raw)
    #expect(words[1] == UInt64(ObjectType.file.rawValue))
    #expect(words[2] == 1)
    #expect(words[4] == UInt64(FileInfo.byteCount))

    for badMode in [UInt32(0), UInt32(1 << 6)] {
      wire.withUnsafeMutableBytes { Wire.put(badMode, $0, 28) }
      do {
        _ = try tessera.fileObjectInfo(file)
        Issue.record("a malformed File record produced a value")
      } catch let error as TesseraError {
        #expect(error.code == .badState)
      } catch {
        Issue.record("unexpected error \(error)")
      }
    }

    encode()
    bytesToWrite = UInt64(FileInfo.byteCount - 1)
    do {
      _ = try tessera.fileObjectInfo(file)
      Issue.record("a short File record produced a value")
    } catch let error as TesseraError {
      #expect(error.code == .badState)
    } catch {
      Issue.record("unexpected error \(error)")
    }
  }
}

@Test func versionOneObjectInfoRecordsRefuseMalformedSchema() {
  var failures: [String] = []
  func expectStrict<T>(_ name: String, _ bytes: Int, _ encode: (UnsafeMutableRawBufferPointer) -> Void,
    _ strict: (UnsafeRawBufferPointer) -> T?, mutations: [(String, Int, UInt64, Int)]
  ) {
    var storage = [UInt8](repeating: 0, count: bytes)
    storage.withUnsafeMutableBytes(encode)
    storage.withUnsafeBytes { raw in
      if strict(raw) == nil { failures.append("\(name): valid record refused") }
    }
    for (label, offset, value, width) in mutations {
      storage = [UInt8](repeating: 0, count: bytes)
      storage.withUnsafeMutableBytes { raw in
        encode(raw)
        if width == 1 { raw[offset] = UInt8(truncatingIfNeeded: value) }
        if width == 2 { Wire.put(UInt16(truncatingIfNeeded: value), raw, offset) }
        if width == 4 { Wire.put(UInt32(truncatingIfNeeded: value), raw, offset) }
        if width == 8 { Wire.put(value, raw, offset) }
      }
      storage.withUnsafeBytes { raw in
        if strict(raw) != nil { failures.append("\(name): \(label) accepted") }
      }
    }
  }

  expectStrict("MemoryInfo", MemoryInfo.byteCount, { raw in
    Wire.put(UInt64(4096), raw, 0)
    Wire.put(UInt64(4096), raw, 8)
    Wire.put(MemoryOptions.resizable.rawValue, raw, 16)
    Wire.put(CachePolicy.writeCombining.rawValue, raw, 20)
    Wire.put(UInt64(7), raw, 24)
  }, { MemoryInfo(strictWire: $0) }, mutations: [
    ("overcommitted", 8, 8192, 8), ("undefined option", 16, 1 << 5, 4),
    ("unknown cache policy", 20, 4, 4), ("reserved word", 40, 1, 8),
  ])

  expectStrict("ThreadInfo", ThreadInfo.byteCount, { raw in
    Wire.put(UInt64(1), raw, 0)
    Wire.put(UInt64(2), raw, 8)
    Wire.put(ThreadInfo.State.running.rawValue, raw, 16)
    Wire.put(Qos.default.rawValue, raw, 20)
  }, { ThreadInfo(strictWire: $0) }, mutations: [
    ("unknown state", 16, 4, 4), ("unknown qos", 20, 6, 4), ("reserved word", 40, 1, 8),
  ])

  expectStrict("ProcessInfo", ProcessInfo.byteCount, { raw in
    Wire.put(UInt64(1), raw, 0)
    Wire.put(UInt64(2), raw, 8)
    Wire.put(ProcessInfo.State.running.rawValue, raw, 24)
    raw[28] = 1
  }, { ProcessInfo(strictWire: $0) }, mutations: [
    ("unknown state", 24, 4, 4), ("nonboolean main marker", 28, 2, 1), ("reserved byte", 29, 1, 1),
    ("unknown termination", 80, 5, 4), ("reserved word", 84, 1, 4), ("reserved tail", 88, 1, 8),
  ])

  expectStrict("JobInfo", JobInfo.byteCount, { raw in
    Wire.put(UInt64(1), raw, 0)
    Wire.put(JobInfo.State.active.rawValue, raw, 24)
  }, { JobInfo(strictWire: $0) }, mutations: [
    ("unknown state", 24, 3, 4), ("reserved word", 28, 1, 4),
  ])

  expectStrict("EndpointInfo", EndpointInfo.byteCount, { raw in
    Wire.put(AddressFamily.ipv4.rawValue, raw, 0)
    Wire.put(NetProtocol.tcp.rawValue, raw, 4)
    Wire.put(EndpointInfo.State.unbound.rawValue, raw, 8)
  }, { EndpointInfo(strictWire: $0) }, mutations: [
    ("unknown family", 0, 2, 4), ("unknown protocol", 4, 4, 4), ("unknown state", 8, 6, 4),
    ("reserved word", 12, 1, 4), ("local unknown family", 16, 2, 4),
    ("peer unknown family", 48, 2, 4), ("local reserved", 44, 1, 4), ("peer reserved", 76, 1, 4),
  ])

  expectStrict("StreamInfo", StreamInfo.byteCount, { raw in
    Wire.put(StreamState.running.rawValue, raw, 0)
  }, { StreamInfo(strictWire: $0) }, mutations: [
    ("unknown state", 0, 4, 4)
  ])

  var endpoint = [UInt8](repeating: 0, count: EndpointInfo.byteCount)
  endpoint.withUnsafeMutableBytes { raw in
    Wire.put(AddressFamily.ipv6.rawValue, raw, 0)
    Wire.put(NetProtocol.udp.rawValue, raw, 4)
    Wire.put(EndpointInfo.State.connected.rawValue, raw, 8)
    Wire.put(UInt16(2), raw, 16 + 6)
  }
  endpoint.withUnsafeBytes { raw in
    if EndpointInfo(strictWire: raw) != nil { failures.append("EndpointInfo: unknown address flag accepted") }
  }
  #expect(failures.isEmpty)
}

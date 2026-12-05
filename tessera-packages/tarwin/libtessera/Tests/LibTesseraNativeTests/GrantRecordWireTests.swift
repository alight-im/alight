import LibTesseraNative
import Testing

// GrantRecord uses the section 10.3 wire format directly: Grant.info's output
// is one record and Grant.list's output a vector, neither with a channel
// message header. This writer is the test's independent construction of it.

private struct GrantRecordFields {
  var low: UInt64
  var high: UInt64
  var requestId: UInt64
  var scope: [UInt8]
  var kind: UInt32
  var rights: UInt64
  var lifetime: UInt32
  var issued: UInt64
  var expiresPresence: UInt64
  var expires: UInt64
  var state: UInt32
  var targetProcessId: UInt64
  var auditRef: UInt64

  init(
    grantId: GrantId, requestId: UInt64, scope: String, kind: NodeKind, rights: Rights,
    lifetime: GrantLifetime, issued: UInt64, expires: UInt64?, state: GrantState,
    targetProcessId: UInt64, auditRef: UInt64
  ) {
    low = grantId.low
    high = grantId.high
    self.requestId = requestId
    self.scope = Array(scope.utf8)
    self.kind = kind.rawValue
    self.rights = rights.rawValue
    self.lifetime = lifetime.rawValue
    self.issued = issued
    expiresPresence = expires == nil ? 0 : 1
    self.expires = expires ?? 0
    self.state = state.rawValue
    self.targetProcessId = targetProcessId
    self.auditRef = auditRef
  }
}

private struct GrantWireWriter {
  private(set) var bytes: [UInt8] = []

  mutating func align(_ alignment: Int = 8) {
    while bytes.count % alignment != 0 { bytes.append(0) }
  }

  mutating func put(_ value: UInt64) {
    align()
    for shift in stride(from: 0, through: 56, by: 8) {
      bytes.append(UInt8((value >> UInt64(shift)) & 0xff))
    }
  }

  mutating func put(_ value: UInt32) {
    align(4)
    for shift in stride(from: 0, through: 24, by: 8) {
      bytes.append(UInt8((value >> UInt32(shift)) & 0xff))
    }
  }

  mutating func field(_ value: [UInt8]) {
    put(UInt64(value.count))
    bytes.append(contentsOf: value)
    align()
  }

  mutating func record(_ record: GrantRecordFields) {
    put(record.low)
    put(record.high)
    put(record.requestId)
    field(record.scope)
    put(record.kind)
    put(record.rights)
    put(record.lifetime)
    put(record.issued)
    put(record.expiresPresence)
    if record.expiresPresence == 1 { put(record.expires) }
    put(record.state)
    put(record.targetProcessId)
    put(record.auditRef)
    align()
  }
}

private func grantVector(_ records: [GrantRecordFields]) -> [UInt8] {
  var writer = GrantWireWriter()
  writer.put(UInt64(records.count))
  for record in records { writer.record(record) }
  return writer.bytes
}

private func grantRecordWire(_ record: GrantRecordFields) -> [UInt8] {
  var writer = GrantWireWriter()
  writer.record(record)
  return writer.bytes
}

private func grantContainsBytes(_ outer: UnsafeRawBufferPointer, _ inner: UnsafeRawBufferPointer)
  -> Bool
{
  guard let outerBase = outer.baseAddress, let innerBase = inner.baseAddress else { return false }
  let start = UInt(bitPattern: outerBase)
  let field = UInt(bitPattern: innerBase)
  return field >= start && field + UInt(inner.count) <= start + UInt(outer.count)
}

private func sampleGrant(expires: UInt64?) -> GrantRecordFields {
  GrantRecordFields(
    grantId: GrantId(low: 0x1020_3040_5060_7080, high: 0x90A0_B0C0_D0E0_F001),
    requestId: 77, scope: "Documents/π", kind: .directory,
    rights: [.read, .write, .create, Rights(rawValue: 1 << 40)], lifetime: .persistent,
    issued: 1_000_000, expires: expires, state: .active, targetProcessId: 44,
    auditRef: 0xA0D1_7)
}

@Test func grantListingsDecodeEveryRecordFieldWithoutCopying() throws {
  let first = sampleGrant(expires: 2_000_000)
  var second = sampleGrant(expires: nil)
  second.lifetime = GrantLifetime.once.rawValue
  second.state = GrantState.revoked.rawValue
  second.scope = []
  let wire = grantVector([first, second])
  try wire.withUnsafeBytes { bytes in
    var list = try GrantRecordList(wire: bytes)
    #expect(list.count == 2)

    let firstValue = try list.next()
    let record = try #require(firstValue)
    #expect(record.grantId == GrantId(low: first.low, high: first.high))
    #expect(record.requestId == first.requestId)
    #expect(Array(record.scopeDisplay) == first.scope)
    #expect(grantContainsBytes(bytes, record.scopeDisplay))
    #expect(record.kind == .directory)
    #expect(record.rights.rawValue == first.rights)
    #expect(record.lifetime == .persistent)
    #expect(record.issued == first.issued)
    #expect(record.expires == 2_000_000)
    #expect(record.state == .active)
    #expect(record.targetProcessId == first.targetProcessId)
    #expect(record.auditRef == first.auditRef)

    let secondValue = try list.next()
    let absent = try #require(secondValue)
    #expect(absent.expires == nil)
    #expect(absent.lifetime == .once)
    #expect(absent.state == .revoked)
    #expect(Array(absent.scopeDisplay).isEmpty)
    let end = try list.next()
    #expect(end == nil)
  }
}

@Test func grantInfoDecodesOneExactRecord() throws {
  let wire = grantRecordWire(sampleGrant(expires: nil))
  try wire.withUnsafeBytes { bytes in
    let record = try GrantRecord(wire: bytes)
    #expect(record.grantId.low == 0x1020_3040_5060_7080)
    #expect(record.expires == nil)
    #expect(Array(record.scopeDisplay) == Array("Documents/π".utf8))
  }
}

@Test func emptyGrantListingsHaveNoRecords() throws {
  let wire = grantVector([])
  try wire.withUnsafeBytes { bytes in
    var list = try GrantRecordList(wire: bytes)
    #expect(list.count == 0)
    let end = try list.next()
    #expect(end == nil)
  }
}

@Test func malformedGrantRecordsAreRejected() throws {
  let valid = grantRecordWire(sampleGrant(expires: 9))
  valid.withUnsafeBytes { whole in
    for length in 0..<whole.count {
      #expect(throws: TesseraError.self) {
        _ = try GrantRecord(wire: UnsafeRawBufferPointer(rebasing: whole[..<length]))
      }
    }
  }

  let base = sampleGrant(expires: 9)
  var badKind = base
  badKind.kind = 99
  var badLifetime = base
  badLifetime.lifetime = 99
  var badState = base
  badState.state = 99
  var badPresence = base
  badPresence.expiresPresence = 2
  var badUTF8 = base
  badUTF8.scope = [0xFF]
  var trailing = valid
  trailing.append(0)
  // After the scope field and node kind, bytes 52...55 align the rights word
  // to eight. They are canonical fixed-field padding, not slack.
  var nonzeroAlignmentPadding = valid
  nonzeroAlignmentPadding[52] = 1

  for wire in [
    grantRecordWire(badKind), grantRecordWire(badLifetime), grantRecordWire(badState),
    grantRecordWire(badPresence), grantRecordWire(badUTF8), trailing, nonzeroAlignmentPadding,
  ] {
    _ = wire.withUnsafeBytes { bytes in
      #expect(throws: TesseraError.self) { _ = try GrantRecord(wire: bytes) }
    }
  }
}

@Test func malformedGrantVectorsAreRejectedWhenWalked() throws {
  var lyingCount = grantVector([sampleGrant(expires: nil)])
  for index in 0..<8 { lyingCount[index] = 0xff }
  var bad = sampleGrant(expires: nil)
  bad.state = 99
  for wire in [lyingCount, grantVector([bad])] {
    _ = wire.withUnsafeBytes { bytes in
      #expect(throws: TesseraError.self) {
        var list = try GrantRecordList(wire: bytes)
        while try list.next() != nil {}
      }
    }
  }
}

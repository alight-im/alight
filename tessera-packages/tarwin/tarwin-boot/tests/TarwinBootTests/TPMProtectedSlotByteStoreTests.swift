import TarwinBoot
import Testing

private struct RuntimeSlotTPMPort: TpmPort {
  var data = [UInt8](repeating: 0xaa, count: 128)
  var replies: [[UInt8]]
  var commands: [[UInt8]] = []
  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
  mutating func submit(_ size: UInt64) -> UInt64 {
    commands.append(Array(data[..<Int(size)]))
    let reply = replies.isEmpty ? [] : replies.removeFirst()
    data.replaceSubrange(0..<reply.count, with: reply)
    return UInt64(reply.count)
  }
}

private let runtimeSlotIndex: UInt32 = 0x0180_f003
private let runtimeSlotName = (0..<32).map { UInt8($0 ^ 0x5a) }
private let runtimeSlotPassword: [UInt8] = [0x33, 0x44, 0x55]

private func runtimeSlotPublic() -> [UInt8] {
  [128, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 14, 1, 128, 240, 3, 0, 11, 98, 4, 16, 4, 0, 0, 0, 16, 0, 34, 0, 11]
    + runtimeSlotName
}

private func runtimeSlotReadReply(_ payload: [UInt8]) -> [UInt8] {
  [128, 2, 0, 0, 0, 37, 0, 0, 0, 0, 0, 0, 0, 18, 0, 16] + payload + [0, 0, 0, 0, 0]
}

private let runtimeSlotWriteOK: [UInt8] = [128, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

private func runtimeSlotBytes() -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: protectedSlotFormatBytes)
  let state = ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 1, confirmed: false), b: SlotState(tries: 3, confirmed: true),
    recoveryRequested: true)
  #expect(bytes.withUnsafeMutableBytes { encodeProtectedSlotConfiguration(state, into: $0) })
  return bytes
}

private func makeStore(
  _ port: UnsafeMutablePointer<RuntimeSlotTPMPort>,
  authorization: UnsafeRawBufferPointer
) -> TPMProtectedSlotByteStore<RuntimeSlotTPMPort>? {
  var name = runtimeSlotName
  return name.withUnsafeBytes { nameBytes in
    TPMProtectedSlotByteStore(
      port: port, index: runtimeSlotIndex, name: nameBytes, authorization: authorization)
  }
}

@Test func runtimeTPMProtectedSlotCopiesPinnedNameAndAuthorizationBeforeUse() throws {
  let payload = runtimeSlotBytes()
  var port = RuntimeSlotTPMPort(replies: [runtimeSlotPublic(), runtimeSlotReadReply(payload)])
  var password = runtimeSlotPassword
  var changingName = runtimeSlotName
  let created = changingName.withUnsafeBytes { name in
    password.withUnsafeBytes { authorization in
      TPMProtectedSlotByteStore(
        port: &port, index: runtimeSlotIndex, name: name, authorization: authorization)
    }
  }
  var store = try #require(created)
  changingName[0] ^= 0xff
  password[0] ^= 0xff

  var bytes = InlineArray<16, UInt8>(repeating: 0)
  let read = store.read(into: &bytes)
  #expect(read)
  #expect(port.commands.count == 2)
  #expect(port.commands[1].contains(0x33))
  #expect(!port.commands[1].contains(0xcc))
  #expect((0..<16).allSatisfy { bytes[$0] == payload[$0] })
}

@Test func runtimeTPMProtectedSlotLeavesOutputUntouchedOnFailedRead() throws {
  var badReply = runtimeSlotReadReply(runtimeSlotBytes())
  badReply[12] ^= 1
  var port = RuntimeSlotTPMPort(replies: [runtimeSlotPublic(), badReply])
  var store = try runtimeSlotPassword.withUnsafeBytes {
    try #require(makeStore(&port, authorization: $0))
  }
  var bytes = InlineArray<16, UInt8>(repeating: 0xa5)
  let read = store.read(into: &bytes)
  #expect(!read)
  #expect((0..<16).allSatisfy { bytes[$0] == 0xa5 })
}

@Test func runtimeTPMProtectedSlotWritePublishesEncodedSelectionObject() throws {
  let encoded = runtimeSlotBytes()
  var port = RuntimeSlotTPMPort(replies: [runtimeSlotPublic(), runtimeSlotWriteOK])
  var store = try runtimeSlotPassword.withUnsafeBytes {
    try #require(makeStore(&port, authorization: $0))
  }
  var value = InlineArray<16, UInt8>(repeating: 0)
  for i in 0..<16 { value[i] = encoded[i] }
  let written = store.write(value)
  #expect(written)
  #expect(port.commands.count == 2)
  #expect(Array(port.commands[1].suffix(18)) == encoded + [0, 0])
  #expect(port.data.allSatisfy { $0 == 0 })
}

@Test func runtimeTPMProtectedSlotStoreStaysConstantAsWriteHistoryGrows() throws {
  let payload = runtimeSlotBytes()
  var replies: [[UInt8]] = []
  for _ in 0..<1_024 {
    replies.append(runtimeSlotPublic())
    replies.append(runtimeSlotWriteOK)
    replies.append(runtimeSlotPublic())
    replies.append(runtimeSlotReadReply(payload))
  }
  var port = RuntimeSlotTPMPort(replies: replies)
  let byteStore = try runtimeSlotPassword.withUnsafeBytes {
    try #require(makeStore(&port, authorization: $0))
  }
  var store = EncodedProtectedSlotStore(backend: byteStore)
  let state = ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 1, confirmed: false), b: SlotState(tries: 3, confirmed: true),
    recoveryRequested: true)
  let elapsed = ContinuousClock().measure {
    for _ in 0..<1_024 {
      let written = store.write(state)
      let readBack = store.read()
      #expect(written)
      #expect(readBack == state)
    }
  }
  print("runtime TPM protected slot store: 1024 write/read transitions \(elapsed)")
  // Every transition is one validated write pair plus one validated read
  // pair, regardless of prior slot history. The timing print is host
  // evidence; the exact transport count is the portable scale assertion.
  #expect(port.commands.count == 1_024 * 4)
}

@Test func runtimeTPMProtectedSlotRejectsBadPinnedPolicyBeforeAnyCommand() {
  var port = RuntimeSlotTPMPort(replies: [])
  runtimeSlotName.withUnsafeBytes { name in
    runtimeSlotPassword.withUnsafeBytes { authorization in
      #expect(TPMProtectedSlotByteStore<RuntimeSlotTPMPort>(
        port: &port, index: 0, name: name, authorization: authorization) == nil)
      #expect(TPMProtectedSlotByteStore<RuntimeSlotTPMPort>(
        port: &port, index: runtimeSlotIndex,
        name: UnsafeRawBufferPointer(rebasing: name[..<31]),
        authorization: authorization) == nil)
      let long = [UInt8](repeating: 1, count: 65)
      long.withUnsafeBytes { tooLong in
        #expect(TPMProtectedSlotByteStore<RuntimeSlotTPMPort>(
          port: &port, index: runtimeSlotIndex, name: name, authorization: tooLong) == nil)
      }
    }
  }
  #expect(port.commands.isEmpty)
}

import Testing

@testable import TarwinDebugImage

nonisolated(unsafe) private var saved: UInt8 = 0
func saveByte(_ i: UInt64, _ b: UInt8) { if i == 0 { saved = b } }
func commandByte(_ i: UInt64) -> UInt8 { return saved }
func reg(_ i: UInt64) -> UInt8 { return 171 }
nonisolated(unsafe) private var output: [UInt8] = []
func sendByte(_ b: UInt8) { output.append(b) }
func stopAll() -> Bool { return true }
private func framedTransmittedPayload(_ payload: [UInt8]) -> [UInt8] {
  var sum: UInt64 = 0
  for byte in payload { sum = (sum + UInt64(byte)) & 255 }
  return [36] + payload + [35, digit(sum >> 4), digit(sum & 15)]
}

@Test
func packetReaderDecodesBinaryEscapesWhileCheckummingTransmittedBytes() {
  // Logical bytes A, '#', '}' and 0x04. The first two special bytes use their
  // required escapes; 0x04 exercises an encoded byte whose transmitted form is '$'.
  let transmitted: [UInt8] = [65, 125, 3, 125, 93, 125, 36]
  var scratch = [UInt8](repeating: 0, count: 4096)
  var reader = PacketReader()
  var action = RxAction.more
  for byte in framedTransmittedPayload(transmitted) {
    action = reader.receive(byte, { index, value in scratch[Int(index)] = value })
  }
  #expect(action == .packet)
  #expect(reader.length == 4)
  #expect(Array(scratch[0..<4]) == [65, 35, 125, 4])

  // A checksum over the decoded logical bytes is not the wire checksum: the
  // protocol sums the transmitted escape pair bytes between '$' and '#'.
  var logicalSum: UInt64 = 0
  for byte in [65, 35, 125, 4] as [UInt8] { logicalSum = (logicalSum + UInt64(byte)) & 255 }
  let logicalChecksummed = [36] + transmitted + [35, digit(logicalSum >> 4), digit(logicalSum & 15)]
  var rejectingReader = PacketReader()
  var rejection = RxAction.more
  for byte in logicalChecksummed {
    rejection = rejectingReader.receive(byte, { index, value in scratch[Int(index)] = value })
  }
  #expect(rejection == .reject)
}

@Test
func packetReaderDecodesLLDBThreadExtendedInfoWireSpelling() {
  // LLDB writes the JSON object's final brace and then appends its XOR-0x20
  // continuation byte manually. On the wire those are the two transmitted
  // bytes `}` and `]`; PacketReader must hand the command scanner the one
  // logical closing brace of the JSON object, not the escape machinery.
  let logical = Array("jThreadExtendedInfo:{\"thread\":2}".utf8)
  var transmitted = Array(logical.dropLast())
  transmitted.append(125)       // the final JSON brace is the escape introducer
  transmitted.append(125 ^ 0x20)  // LLDB's manually appended ']'

  var scratch = [UInt8](repeating: 0, count: 4096)
  var reader = PacketReader()
  var action = RxAction.more
  for byte in framedTransmittedPayload(transmitted) {
    action = reader.receive(byte, { index, value in scratch[Int(index)] = value })
  }
  #expect(action == .packet)
  #expect(reader.length == UInt64(logical.count))
  #expect(Array(scratch[0..<logical.count]) == logical)
  if case .thread(2) = scanDebugThreadExtendedInfoRequest(
    reader.length, { scratch[Int($0)] }, start: 20)
  {
    // The decoded packet is exactly the semantic JSON request.
  } else {
    Issue.record("LLDB's escaped extended-thread request did not decode to thread 2")
  }
}

@Test
func overlongPacketsAreRejectedOnceAtTheirOwnChecksumAndResynchronise() {
  var scratch = [UInt8](repeating: 0, count: 4096)
  var writes: UInt64 = 0
  let save: (UInt64, UInt8) -> Void = { index, value in
    #expect(index < 4096)
    scratch[Int(index)] = value
    writes += 1
  }

  // Exactly 4,096 decoded bytes remain a packet: the limit is scratch
  // capacity, not one fewer byte.
  var reader = PacketReader()
  var action = RxAction.more
  for byte in framedTransmittedPayload([UInt8](repeating: 65, count: 4096)) {
    action = reader.receive(byte, save)
  }
  #expect(action == .packet)
  #expect(reader.length == 4096)
  #expect(writes == 4096)

  // A 4,097-byte packet with a correct wire checksum is nevertheless one
  // rejected packet. Its bytes after capacity must not become protocol input,
  // and the next well-formed packet starts exactly after its own checksum.
  reader = PacketReader()
  writes = 0
  var rejections: UInt64 = 0
  var packets: UInt64 = 0
  for byte in framedTransmittedPayload([UInt8](repeating: 65, count: 4097)) {
    switch reader.receive(byte, save) {
    case .reject: rejections += 1
    case .packet: packets += 1
    case .more, .ack: break
    }
  }
  #expect(rejections == 1)
  #expect(packets == 0)
  #expect(writes == 4096)

  action = .more
  for byte in framedTransmittedPayload([103]) {
    action = reader.receive(byte, save)
  }
  #expect(action == .packet)
  #expect(reader.length == 1)

  // Escape expansion does not hide the boundary: a decoded byte beyond
  // capacity is discarded, while both transmitted escape bytes remain in the
  // checksum that keeps the rejection tied to the overlong packet's end.
  reader = PacketReader()
  writes = 0
  rejections = 0
  var escapedPayload = [UInt8](repeating: 65, count: 4095)
  escapedPayload += [125, 66 ^ 0x20, 125, 67 ^ 0x20]
  for byte in framedTransmittedPayload(escapedPayload) {
    if reader.receive(byte, save) == .reject { rejections += 1 }
  }
  #expect(rejections == 1)
  #expect(writes == 4096)
  #expect(scratch[4095] == 66)

  action = .more
  for byte in framedTransmittedPayload([103]) {
    action = reader.receive(byte, save)
  }
  #expect(action == .packet)
}

@Test
func checksumAndAllCpuStopGateRegisterReplies() {
  var reader = PacketReader()
  let bad: [UInt8] = [36, 103, 35, 48]
  for b in bad { #expect(reader.receive(b, saveByte) == RxAction.more) }
  #expect(reader.receive(48, saveByte) == RxAction.reject)
  let good: [UInt8] = [36, 103, 35, 54]
  for b in good { #expect(reader.receive(b, saveByte) == RxAction.more) }
  #expect(reader.receive(55, saveByte) == RxAction.packet)
  var session = RemoteStop()
  #expect(session.connect(false, true, stopAll) == false)
  #expect(!replyStopped(session, 1, commandByte, 1, reg, sendByte))
  #expect(output.count == 0)
  #expect(session.connect(true, true, stopAll) == true)
  #expect(!replyStopped(session, 1, commandByte, 1, reg, sendByte))
  let expected: [UInt8] = [36, 97, 98, 35, 99, 51]
  #expect(output == expected)
}

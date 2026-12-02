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

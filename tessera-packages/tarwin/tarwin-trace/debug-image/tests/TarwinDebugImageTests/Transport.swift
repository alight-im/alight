import Testing

@testable import TarwinDebugImage

private struct TransportMachine {
  var registers: [UInt8]
  var memory: [UInt8]
  var registerReads = 0
  var memoryWrites = 0
  var resumes = 0
}

private func rspPacketBytes(_ payload: [UInt8]) -> [UInt8] {
  var sum: UInt64 = 0
  for byte in payload { sum = (sum + UInt64(byte)) & 255 }
  return [36] + payload + [35, digit(sum >> 4), digit(sum & 15)]
}

private func rspPacket(_ text: String) -> [UInt8] {
  rspPacketBytes(Array(text.utf8))
}

private func unpackTransportReply(_ output: [UInt8]) -> String? {
  guard output.first == 43 else { return nil }
  let packet = Array(output.dropFirst())
  guard packet.count >= 4, packet[0] == 36, packet[packet.count - 3] == 35 else { return nil }
  return String(decoding: packet[1..<(packet.count - 3)], as: UTF8.self)
}

private func feed(
  _ bytes: [UInt8], _ transport: inout DebugTransport, _ machine: inout TransportMachine,
  scratch: inout [UInt8], output: inout [UInt8]
) -> DebugPacketResult? {
  var result: DebugPacketResult? = nil
  for byte in bytes {
    if let completed = transport.receive(
      byte,
      savePacketByte: { index, value in scratch[Int(index)] = value },
      packetByte: { scratch[Int($0)] },
      registerBytes: UInt64(machine.registers.count),
      getRegisterByte: {
        machine.registerReads += 1
        return machine.registers[Int($0)]
      },
      setRegisterByte: { index, value in
        machine.registers[Int(index)] = value
        return true
      },
      readMemory: { address in
        address < machine.memory.count ? machine.memory[Int(address)] : nil
      },
      writeMemory: { address, value in
        guard address < machine.memory.count else { return false }
        machine.memoryWrites += 1
        machine.memory[Int(address)] = value
        return true
      },
      continueAll: { true },
      stepAll: { true },
      resumeAll: { machine.resumes += 1 },
      send: { output.append($0) })
    {
      result = completed
    }
  }
  return result
}

@Test func transportAcknowledgesAndDispatchesOnlyVerifiedStoppedPackets() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [0xab, 0xcd], memory: .init(repeating: 0, count: 16))
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []

  var stopped = 0
  let unverifiedConnect = transport.connect(
    verifiedDebug: false, exclusiveTransport: true, stopAll: { stopped += 1; return true })
  #expect(!unverifiedConnect)
  #expect(stopped == 0)
  let verifiedConnect = transport.connect(
    verifiedDebug: true, exclusiveTransport: true, stopAll: { stopped += 1; return true })
  #expect(verifiedConnect)
  #expect(stopped == 1 && transport.connected)

  let result = feed(rspPacket("g"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .replied)
  #expect(unpackTransportReply(output) == "abcd")
  #expect(machine.registerReads == 2)
}

@Test func transportNegativeAcknowledgesMalformedPacketsWithoutTouchingTheMachine() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [0xab], memory: .init(repeating: 0, count: 16))
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)

  // `$g#00`: the correct checksum for `g` is 0x67.
  let result = feed([36, 103, 35, 48, 48], &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == nil)
  #expect(output == [45])
  #expect(machine.registerReads == 0 && machine.memoryWrites == 0)
}

@Test func transportUnescapesBinaryMemoryWritesBeforeDispatch() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [0], memory: .init(repeating: 0, count: 16))
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)

  // X4,3: followed by logical bytes 0, '#' and '}'. The two special bytes
  // use their wire escapes; the checksum is over every transmitted payload byte.
  let payload = Array("X4,3:".utf8) + [0, 125, 3, 125, 93]
  let result = feed(rspPacketBytes(payload), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .replied)
  #expect(unpackTransportReply(output) == "OK")
  #expect(machine.memory[4] == 0 && machine.memory[5] == 35 && machine.memory[6] == 125)
  #expect(machine.memoryWrites == 3)
}

@Test func detachRepliesBeforeClosingAndResumesExactlyOnce() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [0xab], memory: .init(repeating: 0, count: 16))
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)

  let result = feed(rspPacket("D"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .detached)
  #expect(unpackTransportReply(output) == "OK")
  #expect(machine.resumes == 1 && !transport.connected)

  let afterClose = output.count
  let ignored = feed(rspPacket("g"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(ignored == nil)
  #expect(output.count == afterClose && machine.resumes == 1)
}

@Test func continuedMachineIsInaccessibleUntilTheSynchronousStopEvent() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [0xab, 0xcd], memory: .init(repeating: 0, count: 16))
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)

  // No stop event can belong to the session before it resumes the machine.
  let prematureStop = transport.machineStopped(send: { output.append($0) })
  #expect(!prematureStop)
  #expect(output.isEmpty)

  var result = feed(rspPacket("c"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .resumed)
  #expect(output == [43])  // frame ACK; execution itself has no reply packet

  // A racing register read is acknowledged but receives an empty reply and
  // never touches the running machine.
  let beforeRead = output.count
  result = feed(rspPacket("g"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .replied)
  #expect(machine.registerReads == 0)
  #expect(unpackTransportReply(Array(output[beforeRead...])) == "")

  // The synchronous halt event emits S05 once and reopens stopped-machine
  // access only after the state transition.
  let beforeStop = output.count
  let stopAccepted = transport.machineStopped(send: { output.append($0) })
  #expect(stopAccepted)
  let repeatedStop = transport.machineStopped(send: { output.append($0) })
  #expect(!repeatedStop)
  let stopBytes = Array(output[beforeStop...])
  #expect(stopBytes.count == 7)
  #expect(stopBytes[0] == 36 && stopBytes[1] == 83 && stopBytes[2] == 48 && stopBytes[3] == 53)
  #expect(stopBytes[4] == 35)

  result = feed(rspPacket("g"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .replied)
  #expect(machine.registerReads == 2)
}

@Test func detachWhileRunningClosesAndPerformsExactlyOneCloseoutResume() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [0xab], memory: .init(repeating: 0, count: 16))
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)
  var result = feed(rspPacket("c"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .resumed)

  result = feed(rspPacket("D"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .detached)
  #expect(machine.resumes == 1 && !transport.connected)

  // Repeated transport closeout is inert even when the first close happened
  // in the running state.
  transport.disconnect(resumeAll: { machine.resumes += 1 })
  #expect(machine.resumes == 1)
}

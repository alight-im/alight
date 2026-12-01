import Testing

@testable import TarwinDebugImage

private func packetBytes(_ text: String) -> [UInt8] { Array(text.utf8) }

private func unpack(_ output: [UInt8]) -> String? {
  guard output.count >= 4, output[0] == 36, output[output.count - 3] == 35 else { return nil }
  let payload = Array(output[1..<(output.count - 3)])
  var sum: UInt64 = 0
  for byte in payload { sum = (sum + UInt64(byte)) & 255 }
  let high = nibble(output[output.count - 2])
  let low = nibble(output[output.count - 1])
  guard high < 16, low < 16, high * 16 + low == sum else { return nil }
  return String(decoding: payload, as: UTF8.self)
}

private struct Machine {
  var registers: [UInt8]
  var memory: [UInt8]
  var continued = false
  var stepped = false
}

private func run(
  _ text: String, _ machine: inout Machine, session: RemoteStop
) -> (DebugPacketResult, [UInt8]) {
  let bytes = packetBytes(text)
  var output: [UInt8] = []
  let result = handleDebugPacket(
    session, UInt64(bytes.count), { bytes[Int($0)] },
    registerBytes: UInt64(machine.registers.count),
    getRegisterByte: { machine.registers[Int($0)] },
    setRegisterByte: { index, byte in
      machine.registers[Int(index)] = byte
      return true
    },
    readMemory: { address in
      address < machine.memory.count ? machine.memory[Int(address)] : nil
    },
    writeMemory: { address, byte in
      guard address < machine.memory.count else { return false }
      machine.memory[Int(address)] = byte
      return true
    },
    continueAll: {
      machine.continued = true
      return true
    },
    stepAll: {
      machine.stepped = true
      return true
    },
    send: { output.append($0) })
  return (result, output)
}

private func stoppedSession() -> RemoteStop {
  var session = RemoteStop()
  let connected = session.connect(true, true, { true })
  #expect(connected)
  return session
}

@Test
func remoteProtocolAnswersLldbDiscoveryAndRegisterPackets() {
  var machine = Machine(registers: [0xab, 0xcd], memory: .init(repeating: 0, count: 256))
  let session = stoppedSession()
  var result = run("qSupported", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "PacketSize=1000")
  result = run("qfThreadInfo", &machine, session: session)
  #expect(unpack(result.1) == "m1")
  result = run("qsThreadInfo", &machine, session: session)
  #expect(unpack(result.1) == "l")
  result = run("qC", &machine, session: session)
  #expect(unpack(result.1) == "QC1")
  result = run("qAttached", &machine, session: session)
  #expect(unpack(result.1) == "1")
  result = run("Hg1", &machine, session: session)
  #expect(unpack(result.1) == "OK")
  result = run("g", &machine, session: session)
  #expect(unpack(result.1) == "abcd")
  result = run("G1020", &machine, session: session)
  #expect(unpack(result.1) == "OK" && machine.registers == [0x10, 0x20])
  result = run("G10x0", &machine, session: session)
  #expect(unpack(result.1) == "E01" && machine.registers == [0x10, 0x20])
}

@Test
func remoteProtocolReadsWritesMemoryAndResumesWithoutPartialErrorReplies() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  machine.memory[0x80] = 0x5a
  machine.memory[0x81] = 0xa5
  let session = stoppedSession()
  var result = run("m80,2", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "5aa5")
  result = run("mffff,1", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  #expect(result.1.first == 36 && result.1.count == 7)
  result = run("M90,2:0137", &machine, session: session)
  #expect(unpack(result.1) == "OK")
  #expect(machine.memory[0x90] == 1 && machine.memory[0x91] == 0x37)
  result = run("M90,1:0x", &machine, session: session)
  #expect(unpack(result.1) == "E01" && machine.memory[0x90] == 1)
  result = run("c", &machine, session: session)
  #expect(result.0 == .resumed && result.1.isEmpty && machine.continued)
  result = run("s", &machine, session: session)
  #expect(result.0 == .stepped && result.1.isEmpty && machine.stepped)
  result = run("D", &machine, session: session)
  #expect(result.0 == .detached && unpack(result.1) == "OK")
  result = run("vUnknown", &machine, session: session)
  #expect(unpack(result.1) == "")
}

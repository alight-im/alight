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
  var breakpointResult = true
  var breakpointOperations: [UInt8] = []
  var breakpointTypes: [UInt8] = []
  var breakpointAddresses: [UInt64] = []
  var breakpointKinds: [UInt64] = []
}

private func runBytes(
  _ bytes: [UInt8], _ machine: inout Machine, xml: [UInt8] = [], session: RemoteStop,
  xmlByte: ((UInt64) -> UInt8?)? = nil,
  readMemoryOverride: ((UInt64) -> UInt8?)? = nil
) -> (DebugPacketResult, [UInt8]) {
  var output: [UInt8] = []
  var session = session
  let result = handleDebugPacket(
    &session, UInt64(bytes.count), { bytes[Int($0)] },
    registerBytes: UInt64(machine.registers.count),
    getRegisterByte: { machine.registers[Int($0)] },
    setRegisterByte: { index, byte in
      machine.registers[Int(index)] = byte
      return true
    },
    readMemory: { address in
      if let readMemoryOverride { return readMemoryOverride(address) }
      return address < machine.memory.count ? machine.memory[Int(address)] : nil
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
    setBreakpoint: { type, address, kind in
      machine.breakpointOperations.append(90)
      machine.breakpointTypes.append(type.rawValue)
      machine.breakpointAddresses.append(address)
      machine.breakpointKinds.append(kind)
      return machine.breakpointResult
    },
    clearBreakpoint: { type, address, kind in
      machine.breakpointOperations.append(122)
      machine.breakpointTypes.append(type.rawValue)
      machine.breakpointAddresses.append(address)
      machine.breakpointKinds.append(kind)
      return machine.breakpointResult
    },
    targetXmlBytes: UInt64(xml.count),
    targetXmlByte: { index in
      if let xmlByte { return xmlByte(index) }
      return index < xml.count ? xml[Int(index)] : nil
    },
    send: { output.append($0) })
  return (result, output)
}

private func run(
  _ text: String, _ machine: inout Machine, xml: [UInt8] = [], session: RemoteStop
) -> (DebugPacketResult, [UInt8]) {
  runBytes(packetBytes(text), &machine, xml: xml, session: session)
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
  result = run("qSupported:xmlRegisters=aarch64;multiprocess+", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "PacketSize=1000")
  result = run("qSupportedX", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")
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
func remoteProtocolAdvertisesAndTransfersTheComposedTargetDescriptionInChunks() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let xmlText = "<target><architecture>aarch64</architecture></target>"
  let xml = packetBytes(xmlText)
  let session = stoppedSession()
  var result = run("qSupported:xmlRegisters=aarch64", &machine, xml: xml, session: session)
  #expect(unpack(result.1) == "PacketSize=1000;qXfer:features:read+")
  result = run("qXfer:features:read:target.xml:0,8", &machine, xml: xml, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "m" + String(xmlText.prefix(8)))
  result = run("qXfer:features:read:target.xml:8,100", &machine, xml: xml, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "l" + String(xmlText.dropFirst(8)))
  result = run("qXfer:features:read:target.xml:1000,10", &machine, xml: xml, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "l")
  result = run("qXfer:features:read:target.xml:0,0", &machine, xml: xml, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func targetXmlReadFailureProducesAnEmptyPacketNeverATornPartialPacket() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let xml = packetBytes("<target/>")
  let session = stoppedSession()
  var reads = 0
  let result = runBytes(
    packetBytes("qXfer:features:read:target.xml:0,8"), &machine, xml: xml, session: session,
    xmlByte: { index in
      reads += 1
      return index == 2 ? nil : xml[Int(index)]
    })
  #expect(result.0 == .replied)
  #expect(reads > 0)
  #expect(result.1 == [36, 35, 48, 48])  // a complete empty reply, never "$m..."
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

  // X carries decoded binary bytes rather than hexadecimal text. Zero, '#' and
  // '}' are ordinary memory contents at this layer because PacketReader has
  // already unescaped the wire representation.
  let xWrite = packetBytes("Xa0,3:") + [0, 35, 125]
  result = runBytes(xWrite, &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "OK")
  #expect(machine.memory[0xa0] == 0 && machine.memory[0xa1] == 35 && machine.memory[0xa2] == 125)
  result = runBytes(packetBytes("Xa0,2:") + [1], &machine, session: session)
  #expect(unpack(result.1) == "E01")
  #expect(machine.memory[0xa0] == 0)
  result = runBytes(packetBytes("Xffff,1:") + [1], &machine, session: session)
  #expect(unpack(result.1) == "E01")

  result = run("c", &machine, session: session)
  #expect(result.0 == .resumed && result.1.isEmpty && machine.continued)
  result = run("s", &machine, session: session)
  #expect(result.0 == .stepped && result.1.isEmpty && machine.stepped)
  result = run("D", &machine, session: session)
  #expect(result.0 == .detached && unpack(result.1) == "OK")
  result = run("vUnknown", &machine, session: session)
  #expect(unpack(result.1) == "")
}

@Test
func memoryReadUsesOneCompleteSnapshotBeforeFraming() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  machine.memory[0x80] = 1
  machine.memory[0x81] = 2
  machine.memory[0x82] = 3
  machine.memory[0x83] = 4
  var reads = 0
  let memorySnapshot = machine.memory
  let result = runBytes(
    packetBytes("m80,4"), &machine, session: stoppedSession(),
    readMemoryOverride: { address in
      reads += 1
      // The first pass over four bytes succeeds. Any implementation that then
      // rereads even the first byte after '$' sees a translation failure and
      // has already emitted a partial frame.
      if reads > 4 { return nil }
      return memorySnapshot[Int(address)]
    })
  #expect(result.0 == .replied)
  #expect(unpack(result.1) == "01020304")
  #expect(reads == 4)
}

@Test
func remoteProtocolInstallsAndRemovesOnlyWellFormedBreakpointsWhileStopped() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  let session = stoppedSession()
  var result = run("Z0,1000,4", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "OK")
  #expect(machine.breakpointOperations == [90])
  #expect(machine.breakpointTypes == [DebugBreakpointType.software.rawValue])
  #expect(machine.breakpointAddresses == [0x1000] && machine.breakpointKinds == [4])

  result = run("z2,2000,8", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "OK")
  #expect(machine.breakpointOperations == [90, 122])
  #expect(machine.breakpointTypes.last == DebugBreakpointType.writeWatchpoint.rawValue)
  #expect(machine.breakpointAddresses.last == 0x2000 && machine.breakpointKinds.last == 8)

  result = run("Z0,1000,0", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  result = run("Z5,1000,4", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("Z0,1000", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.breakpointOperations.count == 2)

  machine.breakpointResult = false
  result = run("Z1,3000,4", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.breakpointOperations.count == 3)

  let running = RemoteStop()
  result = run("Z0,1000,4", &machine, session: running)
  #expect(result.0 == .ignored && result.1.isEmpty && machine.breakpointOperations.count == 3)
}

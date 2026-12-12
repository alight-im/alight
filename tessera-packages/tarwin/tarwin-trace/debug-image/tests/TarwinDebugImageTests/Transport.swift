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
  return unpackFramedReply(Array(output.dropFirst()))
}

private func unpackFramedReply(_ packet: [UInt8]) -> String? {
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

@Test func noAcknowledgeNegotiationSuppressesOnlyLaterAcknowledgements() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [0xab, 0xcd], memory: .init(repeating: 0, count: 16))
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  let connected = transport.connect(
    verifiedDebug: true, exclusiveTransport: true, reliableTransport: true, stopAll: { true })
  #expect(connected)
  let beforeNegotiation = transport.noAcknowledge
  #expect(!beforeNegotiation)

  var result = feed(rspPacket("QStartNoAckMode"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .startedNoAcknowledge)
  let negotiated = transport.noAcknowledge
  #expect(negotiated)
  #expect(output.first == 43)
  #expect(unpackTransportReply(output) == "OK")

  // GDB's final acknowledgement of the OK is inert. It is not the start of a
  // packet and produces no output of its own.
  let afterNegotiation = output.count
  result = feed([43], &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == nil)
  #expect(output.count == afterNegotiation)

  output.removeAll()
  result = feed(rspPacket("g"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .replied)
  #expect(output.first == 36)
  #expect(unpackFramedReply(output) == "abcd")
  #expect(machine.registerReads == 2)

  // Framing and checksums still gate dispatch. Without negative
  // acknowledgements a damaged packet is dropped silently rather than
  // retransmitted, which is exact for a reliable ordered transport.
  let beforeDamage = output.count
  result = feed([36, 103, 35, 48, 48], &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == nil)
  #expect(output.count == beforeDamage)
  #expect(machine.registerReads == 2)

  output.removeAll()
  result = feed(rspPacket("D"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .detached)
  #expect(output.first == 36)
  let stillConnected = transport.connected
  let stillNoAcknowledge = transport.noAcknowledge
  #expect(!stillConnected && !stillNoAcknowledge)

  // Acknowledgements are the default of every new connection, including one
  // over the same reliable transport.
  let reconnected = transport.connect(
    verifiedDebug: true, exclusiveTransport: true, reliableTransport: true, stopAll: { true })
  #expect(reconnected)
  output.removeAll()
  result = feed(rspPacket("g"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .replied)
  #expect(output.first == 43)
}

@Test func noAcknowledgeModeIsRefusedOnAnUnreliableTransport() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [0xab], memory: .init(repeating: 0, count: 16))
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)

  var result = feed(rspPacket("QStartNoAckMode"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .replied)
  let refused = transport.noAcknowledge
  #expect(!refused)
  #expect(unpackTransportReply(output) == "")

  output.removeAll()
  result = feed(rspPacket("g"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .replied)
  #expect(output.first == 43)
  #expect(unpackTransportReply(output) == "ab")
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

private func putTransportRegister64(_ value: UInt64, at offset: Int, into registers: inout [UInt8]) {
  for byte in 0..<8 {
    registers[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
  }
}

@Test func synchronousStopPublishesExpeditedRegistersFromTheStoppedThread() {
  var transport = DebugTransport()
  let architecture = DebugTargetArchitecture.x64
  var machine = TransportMachine(
    registers: .init(repeating: 0, count: Int(architecture.registerBytes)),
    memory: .init(repeating: 0, count: 16))
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)
  for (number, value) in [
    (UInt64(6), UInt64(0x1122_3344_5566_7788)),
    (UInt64(7), UInt64(0x2122_3344_5566_7788)),
    (UInt64(16), UInt64(0x3122_3344_5566_7788)),
  ] {
    if let span = architecture.registerSpan(number) {
      putTransportRegister64(value, at: Int(span.offset), into: &machine.registers)
    }
  }

  let result = feed(rspPacket("c"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .resumed)
  let start = output.count
  let published = transport.machineStopped(
    thread: 2,
    cause: .softwareBreakpoint,
    targetArchitecture: architecture,
    registerBytes: architecture.registerBytes,
    getRegisterByte: { machine.registers[Int($0)] },
    registerSpan: { architecture.registerSpan($0) },
    send: { output.append($0) })
  #expect(published)
  let packet = Array(output[start...])
  #expect(packet.first == 36)
  let payload = String(decoding: packet[1..<(packet.count - 3)], as: UTF8.self)
  #expect(payload.hasPrefix("T05swbreak:;"))
  #expect(payload.contains("6:8877665544332211;"))
  #expect(payload.contains("7:8877665544332221;"))
  #expect(payload.contains("10:8877665544332231;"))
  #expect(payload.hasSuffix("thread:2;"))
}

@Test func transportPublishesInterruptAndExactWatchpointStopCauses() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [0xab], memory: .init(repeating: 0, count: 16))
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)

  var result = feed(rspPacket("c"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .resumed)
  result = feed([3], &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .interrupted)
  let interruptStart = output.count
  let interruptPublished = transport.machineStopped(send: { output.append($0) })
  #expect(interruptPublished)
  #expect(Array(output[interruptStart...]) == rspPacket("S02"))

  let queryStart = output.count
  result = feed(rspPacket("qThreadStopInfo1"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .replied)
  #expect(unpackTransportReply(Array(output[queryStart...])) == "S02")

  result = feed(rspPacket("c"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .resumed)
  output.removeAll()
  result = feed(rspPacket("vCtrlC"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .interrupted)
  #expect(output == [43] + rspPacket("OK"))
  output.removeAll()
  let packetInterruptPublished = transport.machineStopped(send: { output.append($0) })
  #expect(packetInterruptPublished)
  #expect(output == rspPacket("S02"))

  result = feed(rspPacket("c"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .resumed)
  let watchStart = output.count
  let watchPublished = transport.machineStopped(
    cause: .writeWatchpoint(0x2000), send: { output.append($0) })
  #expect(watchPublished)
  #expect(Array(output[watchStart...]) == rspPacket("T05watch:2000;"))

  let watchQueryStart = output.count
  result = feed(rspPacket("qThreadStopInfo1"), &transport, &machine, scratch: &scratch, output: &output)
  #expect(result == .replied)
  #expect(unpackTransportReply(Array(output[watchQueryStart...])) == "T05watch:2000;")
}

@Test func exactStopCauseIsReportedOnlyForTheProcessorThatRaisedIt() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [1, 2], memory: [])
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  var runThreads: [UInt64] = []
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)
  func reply(_ text: String) -> String? {
    let before = output.count
    _ = feedThreads(
      rspPacket(text), &transport, &machine, scratch: &scratch, output: &output,
      runThreads: &runThreads)
    return unpackTransportReply(Array(output[before...]))
  }

  let result = feedThreads(
    rspPacket("c"), &transport, &machine, scratch: &scratch, output: &output,
    runThreads: &runThreads)
  #expect(result == .resumed)
  let published = transport.machineStopped(
    thread: 2, cause: .writeWatchpoint(0x2000), send: { output.append($0) })
  #expect(published)

  // The processor the architecture names owns the exact watchpoint evidence,
  // address included. Another processor was only frozen by the all-CPU stop:
  // laundering the same watchpoint into its stop answer would manufacture a
  // second firing that never happened.
  #expect(reply("qThreadStopInfo2") == "T05watch:2000;thread:2;")
  #expect(reply("qThreadStopInfo1") == "T05thread:1;")
  #expect(reply("?") == "T05watch:2000;thread:2;")
}

@Test func unownedExactStopCauseIsSuppressedOnAMultiprocessorTarget() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [1, 2], memory: [])
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  var runThreads: [UInt64] = []
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)
  func reply(_ text: String) -> String? {
    let before = output.count
    _ = feedThreads(
      rspPacket(text), &transport, &machine, scratch: &scratch, output: &output,
      runThreads: &runThreads)
    return unpackTransportReply(Array(output[before...]))
  }

  let result = feedThreads(
    rspPacket("c"), &transport, &machine, scratch: &scratch, output: &output,
    runThreads: &runThreads)
  #expect(result == .resumed)
  // A zero thread is the one-processor shorthand. On a multiprocessor target
  // it cannot name the owner, so no thread may inherit the exact evidence.
  let published = transport.machineStopped(
    thread: 0, cause: .softwareBreakpoint, send: { output.append($0) })
  #expect(published)
  #expect(reply("qThreadStopInfo1") == "T05thread:1;")
  #expect(reply("qThreadStopInfo2") == "T05thread:2;")
  // The machine-wide halt answer still carries the machine's exact cause,
  // but with no invented thread owner.
  #expect(reply("?") == "T05swbreak:;")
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

/// `feed` with a machine of several processors, recording which thread the
/// debugger chose to run.
private func feedThreads(
  _ bytes: [UInt8], _ transport: inout DebugTransport, _ machine: inout TransportMachine,
  scratch: inout [UInt8], output: inout [UInt8], runThreads: inout [UInt64],
  refuseRunThread: UInt64? = nil,
  threadRegisterByte: ((UInt64, UInt64) -> UInt8?)? = nil,
  setThreadRegisterByte: ((UInt64, UInt64, UInt8) -> Bool)? = nil,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil
) -> DebugPacketResult? {
  var result: DebugPacketResult? = nil
  for byte in bytes {
    if let completed = transport.receive(
      byte,
      savePacketByte: { index, value in scratch[Int(index)] = value },
      packetByte: { scratch[Int($0)] },
      registerBytes: UInt64(machine.registers.count),
      getRegisterByte: { machine.registers[Int($0)] },
      setRegisterByte: { _, _ in false },
      threadRegisterByte: threadRegisterByte,
      setThreadRegisterByte: setThreadRegisterByte,
      threadProgramCounter: threadProgramCounter,
      readMemory: { _ in nil },
      writeMemory: { address, value in
        guard address < machine.memory.count else { return false }
        machine.memoryWrites += 1
        machine.memory[Int(address)] = value
        return true
      },
      continueAll: { true },
      stepAll: { true },
      threadCount: 4,
      selectThread: { $0 >= 1 && $0 <= 4 },
      selectRunThread: { thread in
        guard thread != refuseRunThread else { return false }
        runThreads.append(thread)
        return true
      },
      resumeAll: { machine.resumes += 1 },
      send: { output.append($0) })
    {
      result = completed
    }
  }
  return result
}

@Test func theInterruptByteStopsOnlyARunningMachineAndHasNoReplyOfItsOwn() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [1, 2], memory: .init(repeating: 0, count: 16))
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  var runThreads: [UInt64] = []
  // Before a debugger is connected the byte is nobody's.
  #expect(
    feedThreads([3], &transport, &machine, scratch: &scratch, output: &output, runThreads: &runThreads)
      == nil)
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)
  // The machine is already stopped: nothing to interrupt, nothing said.
  #expect(
    feedThreads([3], &transport, &machine, scratch: &scratch, output: &output, runThreads: &runThreads)
      == nil)
  #expect(output.isEmpty)

  // Inside a packet the byte is data: a binary memory write carries it.
  var result = feedThreads(
    rspPacketBytes(Array("X2,2:".utf8) + [3, 3]), &transport, &machine, scratch: &scratch,
    output: &output, runThreads: &runThreads)
  #expect(result == .replied)
  #expect(machine.memory[2] == 3 && machine.memory[3] == 3)

  result = feedThreads(
    rspPacket("c"), &transport, &machine, scratch: &scratch, output: &output, runThreads: &runThreads)
  #expect(result == .resumed)
  let beforeInterrupt = output.count
  result = feedThreads(
    [3], &transport, &machine, scratch: &scratch, output: &output, runThreads: &runThreads)
  #expect(result == .interrupted)
  // The stop reply is the machine's, sent once it has stopped.
  #expect(output.count == beforeInterrupt)
  let stopped = transport.machineStopped(thread: 2, send: { output.append($0) })
  #expect(stopped)
  #expect(output.count > beforeInterrupt)
  // Stopped again, the debugger reads registers.
  let beforeRead = output.count
  result = feedThreads(
    rspPacket("g"), &transport, &machine, scratch: &scratch, output: &output, runThreads: &runThreads)
  #expect(unpackTransportReply(Array(output[beforeRead...])) == "0102")
}

@Test func theDebuggerChoosesTheThreadItStepsApartFromTheOneItReads() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [1, 2], memory: [])
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  var runThreads: [UInt64] = []
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)
  func reply(_ text: String, refusing: UInt64? = nil) -> String? {
    let before = output.count
    _ = feedThreads(
      rspPacket(text), &transport, &machine, scratch: &scratch, output: &output,
      runThreads: &runThreads, refuseRunThread: refusing)
    return unpackTransportReply(Array(output[before...]))
  }
  // Choosing the thread whose registers are read chooses nothing to run.
  #expect(reply("Hg3") == "OK")
  #expect(runThreads.isEmpty)
  // One thread to run, then any or all of them again.
  #expect(reply("Hc3") == "OK")
  #expect(reply("Hc-1") == "OK")
  #expect(reply("Hc0") == "OK")
  #expect(runThreads == [3, 0, 0])
  // A thread the machine does not have, or the composition cannot step,
  // is an error and chooses nothing.
  #expect(reply("Hc5")?.first == "E")
  #expect(reply("Hc2", refusing: 2)?.first == "E")
  #expect(reply("Hcz")?.first == "E")
  #expect(reply("Hc-2")?.first == "E")
  #expect(reply("Hc-1x")?.first == "E")
  #expect(runThreads == [3, 0, 0])
}

@Test func negotiatedStopRepliesCarryTheWholeThreadListAndProgramCounters() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [1, 2], memory: [])
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  var runThreads: [UInt64] = []
  let programCounter: (UInt64) -> UInt64? = { thread in
    thread >= 1 && thread <= 4 ? thread * 0x100 : nil
  }
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)

  let negotiation = feedThreads(
    rspPacket("QListThreadsInStopReply"), &transport, &machine,
    scratch: &scratch, output: &output, runThreads: &runThreads,
    threadProgramCounter: programCounter)
  #expect(negotiation == .replied)
  #expect(unpackTransportReply(output) == "OK")

  let resume = feedThreads(
    rspPacket("c"), &transport, &machine, scratch: &scratch, output: &output,
    runThreads: &runThreads, threadProgramCounter: programCounter)
  #expect(resume == .resumed)
  let beforeStop = output.count
  let stopped = transport.machineStopped(
    thread: 2, threadCount: 4, threadProgramCounter: programCounter,
    send: { output.append($0) })
  #expect(stopped)
  #expect(
    unpackFramedReply(Array(output[beforeStop...]))
      == "T05threads:1,2,3,4;thread-pcs:100,200,300,400;thread:2;")

  let beforeQuery = output.count
  let query = feedThreads(
    rspPacket("?"), &transport, &machine, scratch: &scratch, output: &output,
    runThreads: &runThreads, threadProgramCounter: programCounter)
  #expect(query == .replied)
  #expect(
    unpackTransportReply(Array(output[beforeQuery...]))
      == "T05threads:1,2,3,4;thread-pcs:100,200,300,400;thread:1;")

  let beforeDetach = output.count
  _ = feedThreads(
    rspPacket("D"), &transport, &machine, scratch: &scratch, output: &output,
    runThreads: &runThreads, threadProgramCounter: programCounter)
  #expect(unpackTransportReply(Array(output[beforeDetach...])) == "OK")
  let reconnected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(reconnected)
  let beforeReconnectedQuery = output.count
  _ = feedThreads(
    rspPacket("?"), &transport, &machine, scratch: &scratch, output: &output,
    runThreads: &runThreads, threadProgramCounter: programCounter)
  #expect(unpackTransportReply(Array(output[beforeReconnectedQuery...])) == "T05thread:1;")
}

@Test func threadSuffixNegotiationPersistsForTheTransportConnection() {
  var transport = DebugTransport()
  var machine = TransportMachine(registers: [0xaa, 0xbb], memory: [])
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  var runThreads: [UInt64] = []
  var frames: [[UInt8]] = [[1, 2], [3, 4]]
  let readFrame: (UInt64, UInt64) -> UInt8? = { thread, offset in
    guard thread >= 1, thread <= 2, offset < 2 else { return nil }
    return frames[Int(thread - 1)][Int(offset)]
  }
  let writeFrame: (UInt64, UInt64, UInt8) -> Bool = { thread, offset, byte in
    guard thread >= 1, thread <= 2, offset < 2 else { return false }
    frames[Int(thread - 1)][Int(offset)] = byte
    return true
  }
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)

  func reply(_ text: String) -> String? {
    let before = output.count
    _ = feedThreads(
      rspPacket(text), &transport, &machine, scratch: &scratch, output: &output,
      runThreads: &runThreads,
      threadRegisterByte: readFrame, setThreadRegisterByte: writeFrame)
    return unpackTransportReply(Array(output[before...]))
  }

  #expect(reply("QThreadSuffixSupported") == "OK")
  #expect(reply("g;thread:2;") == "0304")
  #expect(reply("g")?.first == "E")
  #expect(machine.registers == [0xaa, 0xbb])
  #expect(reply("D") == "OK")
  let connectedAfterDetach = transport.connected
  #expect(!connectedAfterDetach)
  let reconnected = transport.connect(verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(reconnected)
  #expect(reply("g;thread:2;") == "")
  #expect(reply("QThreadSuffixSupported") == "OK")
  #expect(reply("g;thread:2;") == "0304")
}

@Test func flashWriteCrossesTheWireExactlyThroughPacketEscaping() {
  // The flash commands end to end through the byte pump: framing, checksum
  // validation and the packet reader's binary unescaping all gate the wire
  // before one byte programs. The payload carries exactly the four bytes the
  // protocol must escape — 0x24, 0x23, 0x7d and 0x2a — so the test proves
  // they cross as data rather than as framing.
  final class WireFlash {
    var eraseCalls: [(UInt64, UInt64)] = []
    var written: [(UInt64, UInt8)] = []
  }
  let flash = WireFlash()
  var transport = DebugTransport()
  var scratch = [UInt8](repeating: 0, count: 4096)
  var output: [UInt8] = []
  let regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
    (start: 0x8000_0000, length: 0x1_0000, type: .flash)
  ]
  let connected = transport.connect(
    verifiedDebug: true, exclusiveTransport: true, stopAll: { true })
  #expect(connected)

  func feedWire(_ bytes: [UInt8]) -> DebugPacketResult? {
    var result: DebugPacketResult? = nil
    for byte in bytes {
      if let completed = transport.receive(
        byte,
        savePacketByte: { index, value in scratch[Int(index)] = value },
        packetByte: { scratch[Int($0)] },
        registerBytes: 1,
        getRegisterByte: { _ in 0 },
        setRegisterByte: { _, _ in true },
        readMemory: { _ in nil },
        writeMemory: { _, _ in false },
        continueAll: { true },
        stepAll: { true },
        memoryMapRegionCount: UInt64(regions.count),
        memoryMapRegion: { index in
          index < UInt64(regions.count) ? regions[Int(index)] : nil
        },
        eraseFlash: { address, length in
          flash.eraseCalls.append((address, length))
          return true
        },
        writeFlashByte: { address, byte in
          flash.written.append((address, byte))
          return true
        },
        resumeAll: {},
        send: { output.append($0) })
      {
        result = completed
      }
    }
    return result
  }

  // vFlashWrite:80000040: followed by the four escaped wire bytes. On the
  // wire each escaped byte is 0x7d followed by the byte XOR 0x20.
  var payload = Array("vFlashWrite:80000040:".utf8)
  for raw: UInt8 in [0x24, 0x23, 0x7d, 0x2a] {
    payload.append(0x7d)
    payload.append(raw ^ 0x20)
  }
  let result = feedWire(rspPacketBytes(payload))
  #expect(result == .replied)
  #expect(unpackTransportReply(output) == "OK")
  #expect(flash.written.count == 4)
  #expect(flash.written[0].0 == 0x8000_0040 && flash.written[0].1 == 0x24)
  #expect(flash.written[1].0 == 0x8000_0041 && flash.written[1].1 == 0x23)
  #expect(flash.written[2].0 == 0x8000_0042 && flash.written[2].1 == 0x7d)
  #expect(flash.written[3].0 == 0x8000_0043 && flash.written[3].1 == 0x2a)

  // Erase over the wire mutates exactly once with the packet's numbers, and
  // vFlashDone answers without touching the machine again.
  output.removeAll()
  let erased = feedWire(rspPacket("vFlashErase:80000000,10000"))
  #expect(erased == .replied)
  #expect(unpackTransportReply(output) == "OK")
  #expect(flash.eraseCalls.count == 1)
  #expect(flash.eraseCalls[0].0 == 0x8000_0000 && flash.eraseCalls[0].1 == 0x1_0000)

  output.removeAll()
  let done = feedWire(rspPacket("vFlashDone"))
  #expect(done == .replied)
  #expect(unpackTransportReply(output) == "OK")
  #expect(flash.eraseCalls.count == 1 && flash.written.count == 4)

  // A checksum-damaged flash packet never reaches the machine: the wire
  // gates before dispatch exactly as for every other packet.
  output.removeAll()
  var damaged = rspPacket("vFlashErase:80000000,10000")
  damaged[damaged.count - 1] = damaged[damaged.count - 1] == 48 ? 49 : 48
  let dropped = feedWire(damaged)
  #expect(dropped == nil)
  #expect(flash.eraseCalls.count == 1)
}

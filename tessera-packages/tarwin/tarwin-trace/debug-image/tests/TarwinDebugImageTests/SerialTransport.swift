import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

import TarwinDebugImage

private final class SerialTransportLineModel: DebugSerialRegisters {
  var scratch: UInt8 = 0
  var lineControl: UInt8 = 0
  var divisor: UInt16 = 0
  var interruptEnable: UInt8 = 0xff
  var modem: UInt8 = 0
  var incoming: [UInt8] = []
  var sent: [UInt8] = []
  var busyPolls = 0
  var records = true

  func load(_ register: UInt8) -> UInt8 {
    switch register {
    case 0:
      if lineControl & 0x80 != 0 { return UInt8(divisor & 0xff) }
      return incoming.isEmpty ? 0 : incoming.removeFirst()
    case 5:
      var status: UInt8 = incoming.isEmpty ? 0 : 1
      if busyPolls > 0 { busyPolls -= 1 } else { status |= 0x20 }
      return status
    case 7: return scratch
    default: return 0
    }
  }

  func store(_ register: UInt8, _ value: UInt8) {
    switch register {
    case 0:
      if lineControl & 0x80 != 0 { divisor = divisor & 0xff00 | UInt16(value) } else if records { sent.append(value) }
    case 1:
      if lineControl & 0x80 != 0 { divisor = divisor & 0xff | UInt16(value) << 8 } else { interruptEnable = value }
    case 3: lineControl = value
    case 4: modem = value
    case 7: scratch = value
    default: break
    }
  }
}

private struct SerialTransportMachine {
  var registers: [UInt8]
  var memory: [UInt8]
  var stops = 0
  var resumes = 0
  var stopAllowed = true
}

private func serialRSPPacket(_ text: String) -> [UInt8] {
  var payload: [UInt8] = []
  for byte in Array(text.utf8) {
    if byte == 36 || byte == 35 || byte == 125 || byte == 42 {  // $ # } *
      payload.append(125)
      payload.append(byte ^ 0x20)
    } else {
      payload.append(byte)
    }
  }
  var sum: UInt8 = 0
  for byte in payload { sum = sum &+ byte }
  let digits = Array("0123456789abcdef".utf8)
  return [36] + payload + [35, digits[Int(sum >> 4)], digits[Int(sum & 15)]]
}

private func unpackSerialFrame(_ packet: [UInt8]) -> String? {
  guard packet.count >= 4, packet[0] == 36, packet[packet.count - 3] == 35 else { return nil }
  return String(decoding: packet[1..<(packet.count - 3)], as: UTF8.self)
}

private func unpackSerialReply(_ output: [UInt8]) -> String? {
  guard output.first == 43 else { return nil }
  return unpackSerialFrame(Array(output.dropFirst()))
}

private final class SerialTransportRig {
  let model = SerialTransportLineModel()
  let line: PolledSerial16550<SerialTransportLineModel>
  var transport = DebugTransport()
  var output = DebugOutputBuffer()
  var scratch = DebugPacketScratch()
  var machine = SerialTransportMachine(registers: [0xab, 0xcd], memory: .init(repeating: 0, count: 32))

  init?(registerBytes: Int = 2) {
    guard let line = PolledSerial16550(registers: model, divisor: 1) else { return nil }
    self.line = line
    // The two-register machine's fixed bytes make a whole-register-set read
    // observable; a larger architecture-sized set starts zeroed beyond them.
    var registers: [UInt8] = .init(repeating: 0, count: registerBytes)
    if registerBytes > 0 { registers[0] = 0xab }
    if registerBytes > 1 { registers[1] = 0xcd }
    machine = SerialTransportMachine(
      registers: registers, memory: .init(repeating: 0, count: 32))
  }

  @discardableResult
  func poll(
    verifiedDebug: Bool = true, exclusiveTransport: Bool = true,
    textOffset: UInt64? = nil, dataOffset: UInt64? = nil,
    targetArchitecture: DebugTargetArchitecture? = nil
  ) -> Bool {
    pollDebugSerialTransport(
      line: line, transport: &transport, output: &output, scratch: &scratch,
      verifiedDebug: verifiedDebug, exclusiveTransport: exclusiveTransport,
      stopAll: {
        self.machine.stops += 1
        return self.machine.stopAllowed
      },
      resumeAll: { self.machine.resumes += 1 },
      registerBytes: UInt64(self.machine.registers.count),
      getRegisterByte: { self.machine.registers[Int($0)] },
      setRegisterByte: { index, value in
        self.machine.registers[Int(index)] = value
        return true
      },
      readMemory: { address in
        address < self.machine.memory.count ? self.machine.memory[Int(address)] : nil
      },
      writeMemory: { address, value in
        guard address < self.machine.memory.count else { return false }
        self.machine.memory[Int(address)] = value
        return true
      },
      continueAll: { true },
      stepAll: { true },
      targetArchitecture: targetArchitecture,
      textOffset: textOffset,
      dataOffset: dataOffset)
  }

  @discardableResult
  func feed(
    _ bytes: [UInt8], verifiedDebug: Bool = true, exclusiveTransport: Bool = true,
    textOffset: UInt64? = nil, dataOffset: UInt64? = nil,
    targetArchitecture: DebugTargetArchitecture? = nil
  ) -> Bool {
    model.incoming.append(contentsOf: bytes)
    var interrupted = false
    for _ in 0..<bytes.count {
      if poll(
        verifiedDebug: verifiedDebug, exclusiveTransport: exclusiveTransport,
        textOffset: textOffset, dataOffset: dataOffset,
        targetArchitecture: targetArchitecture)
      {
        interrupted = true
      }
    }
    return interrupted
  }

  func pollIdle(_ turns: Int) {
    for _ in 0..<turns { _ = poll() }
  }

  func machineStopped(thread: UInt64) -> Bool {
    machineStoppedDebugSerialTransport(
      thread: thread, line: line, transport: &transport, output: &output,
      resumeAll: { self.machine.resumes += 1 })
  }

  func machineStopped(thread: UInt64, targetArchitecture: DebugTargetArchitecture) -> Bool {
    machineStoppedDebugSerialTransport(
      thread: thread, targetArchitecture: targetArchitecture,
      registerBytes: targetArchitecture.registerBytes,
      getRegisterByte: { self.machine.registers[Int($0)] },
      registerSpan: { targetArchitecture.registerSpan($0) },
      line: line, transport: &transport, output: &output,
      resumeAll: { self.machine.resumes += 1 })
  }

  func connected() -> Bool { transport.connected }
  func stopRunning() -> Bool { transport.stop.running }
  func stopStopped() -> Bool { transport.stop.stopped }
  func outputCount() -> UInt64 { output.count }
  func outputOverflowed() -> Bool { output.overflowed }
}

@Test func serialTransportIgnoresNoiseThenConnectsOnAPacketAndCarriesItsReply() throws {
  let rig = try #require(SerialTransportRig())
  _ = rig.feed([43, 65, 90])
  #expect(rig.machine.stops == 0)
  #expect(!rig.connected())
  #expect(rig.model.sent.isEmpty)

  #expect(!rig.feed(serialRSPPacket("g")))
  #expect(rig.machine.stops == 1)
  #expect(rig.connected())
  #expect(unpackSerialReply(rig.model.sent) == "abcd")
}

@Test func serialTransportCarriesTheCompositionLoadOffsetsUnchanged() throws {
  let rig = try #require(SerialTransportRig())
  #expect(
    !rig.feed(
      serialRSPPacket("qOffsets"), textOffset: 0xffff_8000_0000_0000,
      dataOffset: 0xffff_8000_0010_0000))
  #expect(rig.connected())
  rig.pollIdle(64)
  #expect(
    unpackSerialReply(rig.model.sent) == "Text=ffff800000000000;Data=ffff800000100000")
}

@Test func serialTransportKeepsAcknowledgementsAndRefusesNoAcknowledgeMode() throws {
  let rig = try #require(SerialTransportRig())
  _ = rig.feed(serialRSPPacket("qSupported"))
  rig.pollIdle(64)
  #expect(unpackSerialReply(rig.model.sent) == "PacketSize=1000;swbreak+;hwbreak+;binary-upload+;MultiMemRead+;jMultiBreakpoint+;QListThreadsInStopReply+;vContSupported+;qXfer:threads:read+;qXfer:osdata:read+;jThreadsInfo+")

  let beforeNegotiation = rig.model.sent.count
  _ = rig.feed(serialRSPPacket("QStartNoAckMode"))
  rig.pollIdle(32)
  let noAcknowledgeRefused = rig.transport.noAcknowledge
  #expect(!noAcknowledgeRefused)
  #expect(unpackSerialReply(Array(rig.model.sent[beforeNegotiation...])) == "")

  let beforeRead = rig.model.sent.count
  _ = rig.feed(serialRSPPacket("g"))
  rig.pollIdle(32)
  #expect(rig.model.sent[beforeRead] == 43)
  #expect(unpackSerialReply(Array(rig.model.sent[beforeRead...])) == "abcd")
}

@Test func serialTransportCarriesMultiMemoryReadAsOneEscapedReply() throws {
  let rig = try #require(SerialTransportRig())
  rig.machine.memory[4] = 65   // A
  rig.machine.memory[5] = 66   // B
  rig.machine.memory[8] = 125  // }, escaped in binary output
  _ = rig.feed(serialRSPPacket("MultiMemRead:ranges:4,2,8,1;"))
  rig.pollIdle(64)
  #expect(rig.connected())
  #expect(unpackSerialReply(rig.model.sent) == "2,1;AB}]")
}

@Test func serialTransportCarriesMultiBreakpointAsOneEscapedReply() throws {
  let rig = try #require(SerialTransportRig())
  _ = rig.feed(serialRSPPacket("jMultiBreakpoint:{\"breakpoint_requests\":[\"Z0,10,4\"]}"))
  rig.pollIdle(64)
  #expect(rig.connected())
  // The rig supplies no breakpoint backend, so the independent operation is
  // E01; the final JSON brace still crosses as one protocol escape pair.
  #expect(unpackSerialReply(rig.model.sent) == "{\"results\":[\"E01\"]}]")
}

@Test func serialTransportDropsTheFirstByteWhenTheImageOrStopCannotConnect() throws {
  let rig = try #require(SerialTransportRig())
  _ = rig.feed(serialRSPPacket("g"), verifiedDebug: false)
  #expect(rig.machine.stops == 0)
  #expect(!rig.connected())
  #expect(rig.model.sent.isEmpty)

  rig.machine.stopAllowed = false
  _ = rig.feed(serialRSPPacket("g"))
  #expect(rig.machine.stops == 1)
  #expect(!rig.connected())
  #expect(rig.model.sent.isEmpty)

  rig.machine.stopAllowed = true
  _ = rig.feed(serialRSPPacket("g"))
  #expect(rig.connected())
  #expect(unpackSerialReply(rig.model.sent) == "abcd")
}

@Test func serialTransportOutputSurvivesTransmitterBackpressure() throws {
  let rig = try #require(SerialTransportRig())
  rig.model.busyPolls = 20
  _ = rig.feed(serialRSPPacket("g"))
  #expect(rig.connected())
  #expect(rig.outputCount() != 0)
  #expect(rig.model.sent.isEmpty)

  rig.model.busyPolls = 0
  rig.pollIdle(1)
  #expect(rig.outputCount() == 0)
  #expect(unpackSerialReply(rig.model.sent) == "abcd")
}

@Test func serialTransportReportsInterruptAndPublishesOnlyTheMachineStopReply() throws {
  let rig = try #require(SerialTransportRig())
  _ = rig.feed(serialRSPPacket("c"))
  #expect(rig.stopRunning())
  let beforeInterrupt = rig.model.sent.count
  #expect(rig.feed([3]))
  #expect(rig.model.sent.count == beforeInterrupt)

  #expect(rig.machineStopped(thread: 2))
  #expect(rig.stopStopped())
  #expect(rig.model.sent.count > beforeInterrupt)
  let repeated = rig.machineStopped(thread: 2)
  #expect(!repeated)
}

@Test func serialTransportPublishesExpeditedRegistersInTheMachineStopReply() throws {
  let architecture = DebugTargetArchitecture.x64
  let rig = try #require(SerialTransportRig(registerBytes: Int(architecture.registerBytes)))
  for (number, value) in [
    (UInt64(6), UInt64(0x1122_3344_5566_7788)),
    (UInt64(7), UInt64(0x2122_3344_5566_7788)),
    (UInt64(16), UInt64(0x3122_3344_5566_7788)),
  ] {
    if let span = architecture.registerSpan(number) {
      for byte in 0..<8 {
        rig.machine.registers[Int(span.offset) + byte] = UInt8(
          truncatingIfNeeded: value >> UInt64(byte * 8))
      }
    }
  }

  _ = rig.feed(serialRSPPacket("c"), targetArchitecture: architecture)
  #expect(rig.stopRunning())
  rig.pollIdle(8)
  let beforeStop = rig.model.sent.count
  #expect(rig.machineStopped(thread: 2, targetArchitecture: architecture))
  rig.pollIdle(64)
  let payload = unpackSerialFrame(Array(rig.model.sent[beforeStop...])) ?? ""
  #expect(payload.hasPrefix("T05"))
  #expect(payload.contains("6:8877665544332211;"))
  #expect(payload.contains("7:8877665544332221;"))
  #expect(payload.contains("10:8877665544332231;"))
  #expect(payload.hasSuffix("thread:2;"))
}

@Test func serialTransportOutputOverflowAbandonsTheSessionWithoutATruncatedReply() throws {
  let rig = try #require(SerialTransportRig())
  rig.model.busyPolls = 1_000
  for _ in 0..<DebugOutputBuffer.capacity { rig.output.write(120) }
  _ = rig.feed(serialRSPPacket("g"))

  #expect(!rig.connected())
  #expect(rig.machine.resumes == 1)
  #expect(rig.outputCount() == 0)
  #expect(!rig.outputOverflowed())
  #expect(rig.model.sent.isEmpty)
}

/// Heap owner of the noncopyable trap-test board and breakpoint table. The
/// closures passed to transport composition capture this copyable owner, not
/// the board itself, exactly as the kernel image's pinned-memory owner does.
private struct SerialHardwareOperation: Equatable {
  let insert: Bool
  let type: DebugBreakpointType
  let address: UInt64
  let kind: UInt64
}

private final class SerialTrapMachine {
  let boardRegion: UnsafeMutableRawPointer
  let tableRegion: UnsafeMutableRawPointer
  let board: DebugStopBoard
  var table: DebugBreakpointTable

  init() {
    let registerBytes = UInt32(DebugTargetArchitecture.x64.registerBytes)
    let boardBytes = DebugStopBoard.regionBytes(cpus: 1, registerBytes: registerBytes)!
    boardRegion = .allocate(byteCount: Int(boardBytes), alignment: 8)
    board = DebugStopBoard(
      region: boardRegion, bytes: boardBytes, cpus: 1, registerBytes: registerBytes)!
    let tableBytes = DebugBreakpointTable.regionBytes(breakpoints: 2)!
    tableRegion = .allocate(byteCount: Int(tableBytes), alignment: 8)
    table = DebugBreakpointTable(
      region: tableRegion, bytes: tableBytes, breakpoints: 2, architecture: .x64)!
  }

  deinit {
    boardRegion.deallocate()
    tableRegion.deallocate()
  }

  func readRegister(cpu: UInt32, offset: UInt64) -> UInt8 {
    guard cpu == 0, let narrow = UInt32(exactly: offset) else { return 0 }
    return board.registerByte(cpu: 0, offset: narrow) ?? 0
  }

  func writeRegister(cpu: UInt32, offset: UInt64, byte: UInt8) -> Bool {
    guard cpu == 0, let narrow = UInt32(exactly: offset) else { return false }
    return board.setRegisterByte(cpu: 0, offset: narrow, byte)
  }
}

@Test func serialMachineTrapPublishesThroughFixedOutputAndOverflowDisconnects() throws {
  let architecture = DebugTargetArchitecture.x64
  let machine = SerialTrapMachine()
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))

  let model = SerialTransportLineModel()
  let line = try #require(PolledSerial16550(registers: model, divisor: 1))
  var transport = DebugTransport()
  var output = DebugOutputBuffer()
  var scratch = DebugPacketScratch()
  var closeouts = 0
  let closeout = { closeouts += 1 }
  let readRegister = { (cpu: UInt32, offset: UInt64) -> UInt8 in
    machine.readRegister(cpu: cpu, offset: offset)
  }
  let writeRegister = { (cpu: UInt32, offset: UInt64, byte: UInt8) -> Bool in
    machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
  }

  func pollOne() {
    _ = pollDebugSerialTransport(
      line: line, transport: &transport, output: &output, scratch: &scratch,
      verifiedDebug: true, exclusiveTransport: true,
      stopAll: {
        control.stopForConnection(
          board: machine.board, registers: { _ in 0 }, signal: { _ in }, wait: { true })
      },
      resumeAll: closeout,
      registerBytes: architecture.registerBytes,
      getRegisterByte: { readRegister(0, $0) },
      setRegisterByte: { writeRegister(0, $0, $1) },
      readMemory: { _ in 0 }, writeMemory: { _, _ in true },
      continueAll: {
        control.continueMachine(board: machine.board, restoreOwn: { _, _ in }, wait: { true })
      },
      stepAll: { false },
      targetArchitecture: architecture)
  }
  func feedSerial(_ bytes: [UInt8]) {
    model.incoming.append(contentsOf: bytes)
    for _ in bytes { pollOne() }
  }

  feedSerial(serialRSPPacket("c"))
  #expect(transport.stop.running)
  let firstStop = control.stopForConnection(
    board: machine.board, registers: { _ in 0 }, signal: { _ in }, wait: { true })
  #expect(firstStop)

  let trap = machineTrapDebugSerialTransport(
    cpu: 0, programCounter: 0, singleStep: false,
    trapRegisters: { _ in 0 },
    line: line, transport: &transport, control: &control,
    board: machine.board, breakpoints: &machine.table,
    readRegister: readRegister, writeRegister: writeRegister,
    writeMemory: { _, _ in true }, restoreOwn: { _, _ in },
    resumeWait: { true }, closeout: closeout, output: &output)
  #expect(trap == .reported)
  #expect(model.sent.contains(36))
  let connectedAfterTrap = transport.connected
  #expect(connectedAfterTrap)

  // Fill the fixed output before a second stop. The wrapper must erase the
  // partial packet and close the session rather than emit a truncated frame.
  feedSerial(serialRSPPacket("c"))
  #expect(transport.stop.running)
  while !output.overflowed, output.count < DebugOutputBuffer.capacity { output.write(120) }
  let secondStop = control.stopForConnection(
    board: machine.board, registers: { _ in 0 }, signal: { _ in }, wait: { true })
  #expect(secondStop)
  let sentBefore = model.sent.count
  let overflowed = machineTrapDebugSerialTransport(
    cpu: 0, programCounter: 0, singleStep: false,
    trapRegisters: { _ in 0 },
    line: line, transport: &transport, control: &control,
    board: machine.board, breakpoints: &machine.table,
    readRegister: readRegister, writeRegister: writeRegister,
    writeMemory: { _, _ in true }, restoreOwn: { _, _ in },
    resumeWait: { true }, closeout: closeout, output: &output)
  #expect(overflowed == .reported)
  let connectedAfterOverflow = transport.connected
  #expect(!connectedAfterOverflow)
  #expect(output.count == 0)
  #expect(model.sent.count == sentBefore)
  #expect(closeouts != 0)
}

@Test func serialRemoteProtocolReachesHardwareBreakpointComposition() throws {
  let architecture = DebugTargetArchitecture.x64
  let machine = SerialTrapMachine()
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  let model = SerialTransportLineModel()
  let line = try #require(PolledSerial16550(registers: model, divisor: 1))
  var transport = DebugTransport()
  var output = DebugOutputBuffer()
  var scratch = DebugPacketScratch()
  var operations: [SerialHardwareOperation] = []
  let readRegister = { (cpu: UInt32, offset: UInt64) -> UInt8 in
    machine.readRegister(cpu: cpu, offset: offset)
  }
  let writeRegister = { (cpu: UInt32, offset: UInt64, byte: UInt8) -> Bool in
    machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
  }
  func pollOne() {
    _ = pollDebugSerialTransport(
      line: line, transport: &transport, output: &output, scratch: &scratch,
      verifiedDebug: true, exclusiveTransport: true,
      stopAll: {
        control.stopForConnection(
          board: machine.board, registers: { _ in 0 }, signal: { _ in }, wait: { true })
      },
      resumeAll: {},
      registerBytes: architecture.registerBytes,
      getRegisterByte: { readRegister(0, $0) },
      setRegisterByte: { writeRegister(0, $0, $1) },
      readMemory: { _ in 0 }, writeMemory: { _, _ in true },
      continueAll: { false },
      stepAll: { false },
      setBreakpoint: { type, address, kind in
        control.setBreakpoint(
          type, address: address, kind: kind,
          board: machine.board, breakpoints: &machine.table,
          readMemory: { _ in 0 }, writeMemory: { _, _ in true },
          setHardware: { type, address, kind in
            operations.append(SerialHardwareOperation(insert: true, type: type, address: address, kind: kind))
            return true
          })
      },
      clearBreakpoint: { type, address, kind in
        control.clearBreakpoint(
          type, address: address, kind: kind,
          board: machine.board, breakpoints: &machine.table,
          writeMemory: { _, _ in true },
          clearHardware: { type, address, kind in
            operations.append(SerialHardwareOperation(insert: false, type: type, address: address, kind: kind))
            return true
          })
      },
      targetArchitecture: architecture)
  }
  func feedSerial(_ bytes: [UInt8]) {
    model.incoming.append(contentsOf: bytes)
    for _ in bytes { pollOne() }
  }

  feedSerial(serialRSPPacket("g"))
  let stoppedAfterConnect = machine.board.stopped
  #expect(transport.connected && stoppedAfterConnect)
  feedSerial(serialRSPPacket("Z1,ffff800000001000,4"))
  feedSerial(serialRSPPacket("z2,ffff800000002000,8"))

  #expect(
    operations == [
      SerialHardwareOperation(insert: true, type: .hardware, address: 0xffff_8000_0000_1000, kind: 4),
      SerialHardwareOperation(insert: false, type: .writeWatchpoint, address: 0xffff_8000_0000_2000, kind: 8),
    ])
}

@Test func serialMachineTrapForwardsExactHardwareWatchpointEvidence() throws {
  let architecture = DebugTargetArchitecture.x64
  let machine = SerialTrapMachine()
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  let model = SerialTransportLineModel()
  let line = try #require(PolledSerial16550(registers: model, divisor: 1))
  var transport = DebugTransport()
  var output = DebugOutputBuffer()
  var scratch = DebugPacketScratch()
  let readRegister = { (cpu: UInt32, offset: UInt64) -> UInt8 in
    machine.readRegister(cpu: cpu, offset: offset)
  }
  let writeRegister = { (cpu: UInt32, offset: UInt64, byte: UInt8) -> Bool in
    machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
  }
  func pollOne() {
    _ = pollDebugSerialTransport(
      line: line, transport: &transport, output: &output, scratch: &scratch,
      verifiedDebug: true, exclusiveTransport: true,
      stopAll: {
        control.stopForConnection(
          board: machine.board, registers: { _ in 0 }, signal: { _ in }, wait: { true })
      },
      resumeAll: {},
      registerBytes: architecture.registerBytes,
      getRegisterByte: { readRegister(0, $0) },
      setRegisterByte: { writeRegister(0, $0, $1) },
      readMemory: { _ in 0 }, writeMemory: { _, _ in true },
      continueAll: {
        control.continueMachine(board: machine.board, restoreOwn: { _, _ in }, wait: { true })
      },
      stepAll: { false },
      targetArchitecture: architecture)
  }

  let continuePacket = serialRSPPacket("c")
  model.incoming.append(contentsOf: continuePacket)
  for _ in continuePacket { pollOne() }
  #expect(transport.stop.running)
  let stopped = control.stopForConnection(
    board: machine.board, registers: { _ in 0 }, signal: { _ in }, wait: { true })
  #expect(stopped)
  model.sent.removeAll()
  let watched = UInt64(0xffff_8000_0000_5000)

  let trap = machineTrapDebugSerialTransport(
    cpu: 0, programCounter: 0, singleStep: false,
    trapRegisters: { _ in 0 },
    line: line, transport: &transport, control: &control,
    board: machine.board, breakpoints: &machine.table,
    readRegister: readRegister, writeRegister: writeRegister,
    writeMemory: { _, _ in true }, restoreOwn: { _, _ in },
    resumeWait: { true }, closeout: {}, output: &output,
    hardwareTrapCause: { _, _ in .writeWatchpoint(watched) })

  #expect(trap == .reported)
  #expect(
    String(decoding: model.sent, as: UTF8.self).contains(
      "watch:" + String(watched, radix: 16)))
}

private func serialBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Scale benchmark for serial debugger output. One drained byte is a fixed
/// load, UART store and erasing drop; it must not cost more after long output
/// history or when the fixed storage has wrapped.
@Test func serialDebugOutputDrainCostDoesNotGrowWithHistory() {
  func cost(history: Int) -> Double {
    let model = SerialTransportLineModel()
    model.records = false
    guard let line = PolledSerial16550(registers: model, divisor: 1) else {
      Issue.record("serial benchmark line did not initialize")
      return .infinity
    }
    var output = DebugOutputBuffer()
    var byte: UInt8 = 0
    for _ in 0..<history {
      output.write(byte)
      byte &+= 1
      _ = drainDebugSerialOutput(line: line, output: &output, maximumBytes: 1)
    }

    let batch = 1024
    let rounds = 16
    var elapsed: UInt64 = 0
    var drained = 0
    for _ in 0..<rounds {
      for _ in 0..<batch {
        output.write(byte)
        byte &+= 1
      }
      let start = serialBenchmarkNanoseconds()
      drained += Int(drainDebugSerialOutput(line: line, output: &output, maximumBytes: UInt64(batch)))
      elapsed &+= serialBenchmarkNanoseconds() - start
    }
    if drained != batch * rounds {
      Issue.record("drained \(drained), expected \(batch * rounds)")
      return .infinity
    }
    return Double(elapsed) / Double(drained)
  }

  let cold = cost(history: 0)
  let wrapped = cost(history: 20_000)
  print("serial debug output drain: cold \(cold) ns/byte; after 20,000 bytes \(wrapped) ns/byte")
  // Generous shared-machine noise allowance. A scan of output history would
  // exceed it by orders of magnitude; cache effects of an 8 KiB fixed buffer
  // are not algorithmic growth.
  #expect(wrapped <= cold * 8 + 20_000)
}

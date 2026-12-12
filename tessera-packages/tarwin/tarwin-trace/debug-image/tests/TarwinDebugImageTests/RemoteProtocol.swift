import Foundation
import Testing

@testable import TarwinDebugImage

private func packetBytes(_ text: String) -> [UInt8] { Array(text.utf8) }

private func hexEncodedASCII(_ text: String) -> String {
  text.utf8.map { String(format: "%02x", $0) }.joined()
}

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
  readMemoryOverride: ((UInt64) -> UInt8?)? = nil,
  textOffset: UInt64? = nil,
  dataOffset: UInt64? = nil,
  reliableTransport: Bool = false,
  targetArchitecture: DebugTargetArchitecture? = nil,
  threadCount: UInt64 = 1,
  threadRegisterByte: ((UInt64, UInt64) -> UInt8?)? = nil,
  setThreadRegisterByte: ((UInt64, UInt64, UInt8) -> Bool)? = nil,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
  hardwareWatchpointCount: UInt64? = nil,
  sendObserver: ((UInt8) -> Void)? = nil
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
    threadRegisterByte: threadRegisterByte,
    setThreadRegisterByte: setThreadRegisterByte,
    threadProgramCounter: threadProgramCounter,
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
    hardwareWatchpointCount: hardwareWatchpointCount,
    targetXmlBytes: UInt64(xml.count),
    targetXmlByte: { index in
      if let xmlByte { return xmlByte(index) }
      return index < xml.count ? xml[Int(index)] : nil
    },
    targetArchitecture: targetArchitecture,
    threadCount: threadCount,
    registerSpan: { number in
      targetArchitecture?.registerSpan(number)
    },
    textOffset: textOffset,
    dataOffset: dataOffset,
    reliableTransport: reliableTransport,
    send: { byte in
      output.append(byte)
      sendObserver?(byte)
    })
  return (result, output)
}

private func run(
  _ text: String, _ machine: inout Machine, xml: [UInt8] = [], session: RemoteStop,
  threadCount: UInt64 = 1,
  threadRegisterByte: ((UInt64, UInt64) -> UInt8?)? = nil,
  setThreadRegisterByte: ((UInt64, UInt64, UInt8) -> Bool)? = nil,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
  hardwareWatchpointCount: UInt64? = nil
) -> (DebugPacketResult, [UInt8]) {
  runBytes(
    packetBytes(text), &machine, xml: xml, session: session,
    threadCount: threadCount, threadRegisterByte: threadRegisterByte,
    setThreadRegisterByte: setThreadRegisterByte,
    threadProgramCounter: threadProgramCounter,
    hardwareWatchpointCount: hardwareWatchpointCount)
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
  #expect(result.0 == .replied && unpack(result.1) == "PacketSize=1000;swbreak+;hwbreak+;binary-upload+;MultiMemRead+;jMultiBreakpoint+;QListThreadsInStopReply+;vContSupported+;qXfer:threads:read+;qXfer:osdata:read+;jThreadsInfo+")
  result = run("qSupported:xmlRegisters=aarch64;multiprocess+", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "PacketSize=1000;swbreak+;hwbreak+;binary-upload+;MultiMemRead+;jMultiBreakpoint+;QListThreadsInStopReply+;vContSupported+;qXfer:threads:read+;qXfer:osdata:read+;jThreadsInfo+")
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
func remoteProtocolAnswersAttachedInvariantlyAndNeverTheProcessQueryForm() {
  var machine = Machine(registers: [0xab], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  // The debugger never launches the stopped machine: attach evidence is the
  // invariant protocol form `1` regardless of architecture composition.
  var result = run("qAttached", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "1")
  // The pid query form names hosted process inventory the machine does not
  // have, and trailing punctuation is not the exact packet, so both remain
  // unsupported rather than inventing a process identifier.
  result = run("qAttached:1", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("qAttachedX", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")
  // While the machine is running the packet mutates nothing and receives
  // the racing empty reply like every other non-connection packet.
  var running = stoppedSession()
  running.noteResumed()
  result = run("qAttached", &machine, session: running)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func remoteProtocolAnswersLldbHostInfoFromTheExactTargetArchitecture() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  // Without positive target-architecture evidence there is no triple to
  // report; the probe remains the protocol's unsupported empty reply.
  var result = run("qHostInfo", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")

  result = runBytes(
    packetBytes("qHostInfo"), &machine, session: session, targetArchitecture: .aarch64)
  #expect(
    result.0 == .replied
      && unpack(result.1)
        == "triple:616172636836342d756e6b6e6f776e2d6e6f6e65;endian:little;ptrsize:8;")
  result = runBytes(
    packetBytes("qHostInfo"), &machine, session: session, targetArchitecture: .x64)
  #expect(
    unpack(result.1)
      == "triple:7838365f36342d756e6b6e6f776e2d6e6f6e65;endian:little;ptrsize:8;")
  result = runBytes(
    packetBytes("qHostInfo"), &machine, session: session, targetArchitecture: .rv64)
  #expect(
    unpack(result.1)
      == "triple:726973637636342d756e6b6e6f776e2d6e6f6e65;endian:little;ptrsize:8;")
  // Trailing bytes are not the exact LLDB discovery packet.
  result = runBytes(
    packetBytes("qHostInfoX"), &machine, session: session, targetArchitecture: .aarch64)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func remoteProtocolAnswersServerVersionExactly() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  var result = run("qGDBServerVersion", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "name:tarwin-debug-image;version:26.11.1;")
  result = run("qGDBServerVersionX", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func remoteProtocolAnswersThreadExtraInfoWithExactProcessorStopEvidence() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  var session = stoppedSession()
  var result = run("qThreadExtraInfo,1", &machine, session: session, threadCount: 2)
  #expect(result.0 == .replied && unpack(result.1) == hexEncodedASCII("processor 1 stopped: debug halt"))

  session.noteResumed()
  let writeWatchpointStop = session.stopEvent(cause: .writeWatchpoint(0x2000), thread: 2)
  #expect(writeWatchpointStop)
  result = run("qThreadExtraInfo,1", &machine, session: session, threadCount: 2)
  #expect(unpack(result.1) == hexEncodedASCII("processor 1 stopped: debug halt"))
  result = run("qThreadExtraInfo,2", &machine, session: session, threadCount: 2)
  #expect(
    unpack(result.1) == hexEncodedASCII("processor 2 stopped: write watchpoint at 0x2000"))

  for malformed in ["qThreadExtraInfo,0", "qThreadExtraInfo,3", "qThreadExtraInfo,-1",
    "qThreadExtraInfo,1x", "qThreadExtraInfo,"]
  {
    result = run(malformed, &machine, session: session, threadCount: 2)
    #expect(result.0 == .replied && unpack(result.1) == "E01")
  }
}

@Test
func remoteProtocolMonitorCommandsExposeOnlyExactReadOnlyEvidence() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  var session = stoppedSession()

  func monitor(_ command: String) -> String? {
    let result = run(
      "qRcmd," + hexEncodedASCII(command), &machine, session: session, threadCount: 3)
    #expect(result.0 == .replied)
    return unpack(result.1)
  }

  #expect(monitor("help") == hexEncodedASCII("commands:help,version,threads,stopcause\n"))
  #expect(monitor("version") == hexEncodedASCII("tarwin-debug-image 26.11.1\n"))
  #expect(monitor("threads") == hexEncodedASCII("processors:3;selected:1;state:stopped\n"))
  #expect(monitor("stopcause") == hexEncodedASCII("cause:trap;thread:1;\n"))
  #expect(monitor("version ") == hexEncodedASCII("unknown command\n"))

  session.noteResumed()
  let monitorWatchpointStop = session.stopEvent(cause: .writeWatchpoint(0x2000), thread: 2)
  #expect(monitorWatchpointStop)
  #expect(monitor("stopcause") == hexEncodedASCII("cause:watch;thread:2;address:2000;\n"))

  for malformed in ["qRcmd,", "qRcmd,0", "qRcmd,zz"] {
    let result = run(malformed, &machine, session: session, threadCount: 3)
    #expect(result.0 == .replied && unpack(result.1) == "E01")
  }
}

@Test
func remoteProtocolRegisterInfoDescribesTheExactAarch64Layout() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()

  func probe(_ packet: String) -> String? {
    let result = runBytes(
      packetBytes(packet), &machine, session: session, targetArchitecture: .aarch64)
    #expect(result.0 == .replied)
    return unpack(result.1)
  }

  let common = "bitsize:64;offset:0;encoding:uint;format:hex;set:General Purpose Registers;"
  #expect(probe("qRegisterInfo0") == "name:x0;" + common + "gcc:0;dwarf:0;generic:arg1;")
  #expect(
    probe("qRegisterInfo1d")
      == "name:x29;alt-name:fp;bitsize:64;offset:232;encoding:uint;format:hex;"
        + "set:General Purpose Registers;gcc:29;dwarf:29;generic:fp;")
  #expect(
    probe("qRegisterInfo1f")
      == "name:sp;bitsize:64;offset:248;encoding:uint;format:hex;"
        + "set:General Purpose Registers;gcc:31;dwarf:31;generic:sp;")
  #expect(
    probe("qRegisterInfo20")
      == "name:pc;bitsize:64;offset:256;encoding:uint;format:hex;"
        + "set:General Purpose Registers;gcc:32;dwarf:32;generic:pc;")
  #expect(
    probe("qRegisterInfo21")
      == "name:cpsr;bitsize:32;offset:264;encoding:uint;format:hex;"
        + "set:General Purpose Registers;generic:flags;")
  #expect(probe("qRegisterInfo22") == "E45")
}

@Test
func remoteProtocolRegisterInfoDescribesTheExactX64Layout() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()

  func probe(_ packet: String) -> String? {
    let result = runBytes(
      packetBytes(packet), &machine, session: session, targetArchitecture: .x64)
    #expect(result.0 == .replied)
    return unpack(result.1)
  }

  #expect(
    probe("qRegisterInfo0")
      == "name:rax;bitsize:64;offset:0;encoding:uint;format:hex;"
        + "set:General Purpose Registers;gcc:0;dwarf:0;")
  #expect(
    probe("qRegisterInfo5")
      == "name:rdi;bitsize:64;offset:40;encoding:uint;format:hex;"
        + "set:General Purpose Registers;gcc:5;dwarf:5;generic:arg1;")
  #expect(
    probe("qRegisterInfo6")
      == "name:rbp;alt-name:fp;bitsize:64;offset:48;encoding:uint;format:hex;"
        + "set:General Purpose Registers;gcc:6;dwarf:6;generic:fp;")
  #expect(
    probe("qRegisterInfo10")
      == "name:rip;alt-name:pc;bitsize:64;offset:128;encoding:uint;format:hex;"
        + "set:General Purpose Registers;gcc:16;dwarf:16;generic:pc;")
  #expect(
    probe("qRegisterInfo11")
      == "name:eflags;bitsize:32;offset:136;encoding:uint;format:hex;"
        + "set:General Purpose Registers;generic:flags;")
  #expect(
    probe("qRegisterInfo17")
      == "name:gs;bitsize:32;offset:160;encoding:uint;format:hex;"
        + "set:General Purpose Registers;")
  #expect(probe("qRegisterInfo18") == "E45")
}

@Test
func remoteProtocolRegisterInfoDescribesTheExactRv64Layout() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()

  func probe(_ packet: String) -> String? {
    let result = runBytes(
      packetBytes(packet), &machine, session: session, targetArchitecture: .rv64)
    #expect(result.0 == .replied)
    return unpack(result.1)
  }

  #expect(
    probe("qRegisterInfo0")
      == "name:zero;bitsize:64;offset:0;encoding:uint;format:hex;"
        + "set:General Purpose Registers;gcc:0;dwarf:0;")
  #expect(
    probe("qRegisterInfo1")
      == "name:ra;bitsize:64;offset:8;encoding:uint;format:hex;"
        + "set:General Purpose Registers;gcc:1;dwarf:1;generic:ra;")
  #expect(
    probe("qRegisterInfo8")
      == "name:fp;alt-name:s0;bitsize:64;offset:64;encoding:uint;format:hex;"
        + "set:General Purpose Registers;gcc:8;dwarf:8;generic:fp;")
  #expect(
    probe("qRegisterInfoa")
      == "name:a0;bitsize:64;offset:80;encoding:uint;format:hex;"
        + "set:General Purpose Registers;gcc:10;dwarf:10;generic:arg1;")
  #expect(
    probe("qRegisterInfo20")
      == "name:pc;bitsize:64;offset:256;encoding:uint;format:hex;"
        + "set:General Purpose Registers;generic:pc;")
  #expect(probe("qRegisterInfo21") == "E45")
}

@Test
func remoteProtocolRegisterInfoRefusesMalformedOrUnknownLayoutsExactly() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()

  // No positive target architecture means no register metadata at all.
  var result = run("qRegisterInfo0", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")

  for malformed in ["qRegisterInfoX", "qRegisterInfo0x", "qRegisterInfo10000000000000000"] {
    result = runBytes(
      packetBytes(malformed), &machine, session: session, targetArchitecture: .aarch64)
    #expect(result.0 == .replied && unpack(result.1) == "E01")
  }
  result = runBytes(
    packetBytes("qRegisterInfo"), &machine, session: session, targetArchitecture: .aarch64)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = runBytes(
    packetBytes("qRegisterInfo0junk"), &machine, session: session, targetArchitecture: .aarch64)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
}

@Test
func remoteProtocolRegisterInfoOffsetsAreContiguousForEveryArchitecture() {
  for architecture in [DebugTargetArchitecture.aarch64, .x64, .rv64] {
    var expectedOffset: UInt64 = 0
    var number: UInt64 = 0
    while number < architecture.registerCount {
      let span = architecture.registerSpan(number)
      #expect(span?.offset == expectedOffset)
      #expect(span?.bytes == (number < (architecture == .x64 ? 17 : 33) ? 8 : 4))
      expectedOffset += span?.bytes ?? 0
      #expect(architecture.registerInfoName(number) != nil)
      number += 1
    }
    #expect(expectedOffset == architecture.registerBytes)
    #expect(architecture.registerInfoName(architecture.registerCount) == nil)
  }
}

@Test
func remoteProtocolAnswersLoadOffsetsOnlyWhenTheCompositionKnowsThem() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  var result = run("qOffsets", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = runBytes(
    packetBytes("qOffsets"), &machine, session: session,
    textOffset: 0x4000_0000, dataOffset: 0x4000_8000)
  #expect(result.0 == .replied && unpack(result.1) == "Text=40000000;Data=40008000")
  result = runBytes(packetBytes("qOffsets"), &machine, session: session, textOffset: 0)
  #expect(unpack(result.1) == "Text=0")
  result = runBytes(packetBytes("qOffsetsX"), &machine, session: session, textOffset: 1)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func noAcknowledgeModeIsOfferedAndAcceptedOnlyOnAReliableTransport() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  var result = runBytes(
    packetBytes("qSupported"), &machine, session: session, reliableTransport: true)
  #expect(
    result.0 == .replied
      && unpack(result.1) == "PacketSize=1000;swbreak+;hwbreak+;binary-upload+;MultiMemRead+;jMultiBreakpoint+;QListThreadsInStopReply+;vContSupported+;QStartNoAckMode+;qXfer:threads:read+;qXfer:osdata:read+;jThreadsInfo+")

  result = runBytes(packetBytes("QStartNoAckMode"), &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = runBytes(
    packetBytes("QStartNoAckMode"), &machine, session: session, reliableTransport: true)
  #expect(result.0 == .startedNoAcknowledge && unpack(result.1) == "OK")
  result = runBytes(
    packetBytes("QStartNoAckModeX"), &machine, session: session, reliableTransport: true)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func remoteProtocolAdvertisesAndTransfersTheComposedTargetDescriptionInChunks() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let xmlText = "<target><architecture>aarch64</architecture></target>"
  let xml = packetBytes(xmlText)
  let session = stoppedSession()
  var result = run("qSupported:xmlRegisters=aarch64", &machine, xml: xml, session: session)
  #expect(unpack(result.1) == "PacketSize=1000;swbreak+;hwbreak+;binary-upload+;MultiMemRead+;jMultiBreakpoint+;QListThreadsInStopReply+;qXfer:features:read+;vContSupported+;qXfer:threads:read+;qXfer:osdata:read+;jThreadsInfo+")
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
func remoteProtocolAdvertisesAndTransfersTheCanonicalThreadListXml() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  let xmlText =
    "<?xml version=\"1.0\"?><threads>"
    + "<thread id=\"1\"/><thread id=\"2\"/><thread id=\"3\"/>"
    + "</threads>"
  let total = Int(xmlText.utf8.count)

  var result = run("qSupported", &machine, session: session, threadCount: 3)
  #expect(
    result.0 == .replied
      && unpack(result.1)
        == "PacketSize=1000;swbreak+;hwbreak+;binary-upload+;MultiMemRead+;jMultiBreakpoint+;QListThreadsInStopReply+;vContSupported+;qXfer:threads:read+;qXfer:osdata:read+;jThreadsInfo+")

  result = run("qfThreadInfo", &machine, session: session, threadCount: 3)
  #expect(unpack(result.1) == "m1,2,3")
  result = run("qsThreadInfo", &machine, session: session, threadCount: 3)
  #expect(unpack(result.1) == "l")
  result = run("qXfer:threads:read::0,100", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "l" + xmlText)

  // A chunk ending before the document end is explicitly more-data form; the
  // final one-byte chunk carries the document's closing angle bracket.
  result = run(
    "qXfer:threads:read::0,\(String(total - 1, radix: 16))", &machine,
    session: session, threadCount: 3)
  #expect(unpack(result.1) == "m" + xmlText.prefix(total - 1))
  result = run(
    "qXfer:threads:read::\(String(total - 1, radix: 16)),10", &machine,
    session: session, threadCount: 3)
  #expect(unpack(result.1) == "l>")
  result = run(
    "qXfer:threads:read::\(String(total, radix: 16)),10", &machine,
    session: session, threadCount: 3)
  #expect(unpack(result.1) == "l")

  // A nonempty annex, a zero length and trailing or missing fields are not
  // the exact transfer packet. Invalid machine processor counts do not
  // advertise or answer the document at all.
  result = run("qXfer:threads:read:annex:0,10", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("qXfer:threads:read::0,0", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("qXfer:threads:read::0", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("qXfer:threads:read::x,10", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("qXfer:threads:read::0,10x", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("qSupported", &machine, session: session, threadCount: 0)
  #expect(unpack(result.1)?.contains("qXfer:threads:read+") == false)
  result = run("qXfer:threads:read::0,10", &machine, session: session, threadCount: 0)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("qXfer:threads:read::0,10", &machine, session: session, threadCount: 4_097)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func threadListXmlUsesCanonicalHexadecimalProcessorIDsAtTheMachineBoundary() {
  let count = debugThreadListXmlBytes(threadCount: 4_096)
  #expect(count != nil)
  var bytes: [UInt8] = []
  walkDebugThreadListXml(threadCount: 4_096) { bytes.append($0) }
  #expect(UInt64(bytes.count) == count)
  let text = String(decoding: bytes, as: UTF8.self)
  #expect(text.hasPrefix("<?xml version=\"1.0\"?><threads><thread id=\"1\"/>"))
  #expect(text.hasSuffix("<thread id=\"fff\"/><thread id=\"1000\"/></threads>"))
  #expect(text.contains("<thread id=\"0x1\"/>") == false)
  #expect(text.contains("core=") == false)

  // Reassemble the whole boundary-size document through the packet chunk
  // contract. This exercises every `m` continuation rather than only the
  // formatting walker: each nonempty chunk advances exactly its payload byte
  // count, and the first `l` chunk completes the same canonical bytes.
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  var transferred = ""
  var offset: UInt64 = 0
  var chunks = 0
  while chunks < 512 {
    let result = run(
      "qXfer:threads:read::\(String(offset, radix: 16)),100", &machine,
      session: session, threadCount: 4_096)
    guard let payload = unpack(result.1), let marker = payload.first else {
      Issue.record("thread-list chunk was not a complete packet")
      return
    }
    transferred += String(payload.dropFirst())
    chunks += 1
    if marker == "l" { break }
    #expect(marker == "m")
    let advanced = UInt64(payload.count - 1)
    #expect(advanced != 0)
    offset += advanced
  }
  #expect(chunks < 512)
  #expect(transferred == text)
}

@Test
func remoteProtocolAdvertisesAndTransfersExactOsdataInventories() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  let typesText =
    "<?xml version=\"1.0\"?><osdata type=\"types\">"
    + "<item><column name=\"Type\">cpus</column><column name=\"Description\">Listing of all cpus/cores on the system</column><column name=\"Title\">CPUs</column></item>"
    + "</osdata>"
  let cpusText =
    "<?xml version=\"1.0\"?><osdata type=\"cpus\">"
    + "<item><column name=\"processor\">0</column></item>"
    + "<item><column name=\"processor\">1</column></item>"
    + "<item><column name=\"processor\">2</column></item>"
    + "</osdata>"

  // The empty annex is the discovery inventory; naming `types` explicitly is
  // the same document. A small hexadecimal request length proves continuation
  // framing through the same bounded chunk machinery as a large object.
  var result = run("qXfer:osdata:read::0,20", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "m" + typesText.prefix(32))
  result = run("qXfer:osdata:read::20,1000", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "l" + typesText.dropFirst(32))
  result = run("qXfer:osdata:read:types:0,20", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "m" + typesText.prefix(32))

  result = run("qXfer:osdata:read:cpus:0,1000", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "l" + cpusText)

  // Out-of-range transfer is the defined empty final chunk. Unknown inventory
  // names are unsupported, while malformed fields are not machine errors.
  let typesBytes = UInt64(typesText.utf8.count)
  result = run(
    "qXfer:osdata:read:types:\(String(typesBytes, radix: 16)),10", &machine,
    session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "l")
  for packet in [
    "qXfer:osdata:read:processes:0,10",
    "qXfer:osdata:read:files:0,10",
    "qXfer:osdata:read:CPUs:0,10",
    "qXfer:osdata:read:cpus",
    "qXfer:osdata:read:cpus:x,10",
    "qXfer:osdata:read:cpus:0",
    "qXfer:osdata:read:cpus:0,0",
    "qXfer:osdata:read:cpus:0,10x",
  ] {
    result = run(packet, &machine, session: session, threadCount: 3)
    #expect(result.0 == .replied && unpack(result.1) == "")
  }

  // A composition outside the machine's validated processor contract does
  // not advertise or answer discovery or the processor inventory.
  result = run("qSupported", &machine, session: session, threadCount: 0)
  #expect(unpack(result.1)?.contains("qXfer:osdata:read+") == false)
  result = run("qXfer:osdata:read:types:0,10", &machine, session: session, threadCount: 0)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("qXfer:osdata:read:cpus:0,10", &machine, session: session, threadCount: 4_097)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func osdataCpuInventoryUsesCanonicalMachineProcessorNumbersAtTheBoundary() {
  let count = debugOsdataXmlBytes(.cpus, threadCount: 4_096)
  #expect(count != nil)
  var bytes: [UInt8] = []
  walkDebugOsdataXml(.cpus, threadCount: 4_096) { bytes.append($0) }
  #expect(UInt64(bytes.count) == count)
  let text = String(decoding: bytes, as: UTF8.self)
  #expect(text.hasPrefix("<?xml version=\"1.0\"?><osdata type=\"cpus\"><item><column name=\"processor\">0</column></item>"))
  #expect(text.hasSuffix("<item><column name=\"processor\">4094</column></item><item><column name=\"processor\">4095</column></item></osdata>"))
  #expect(text.contains("<column name=\"processor\">4096</column>") == false)
  #expect(text.contains("thread") == false)

  for processorCount in [1, 2, 9, 10, 11, 99, 100, 101, 999, 1_000, 1_001, 4_095, 4_096] as [UInt64] {
    var walked: UInt64 = 0
    walkDebugOsdataXml(.cpus, threadCount: processorCount) { _ in walked &+= 1 }
    #expect(debugOsdataXmlBytes(.cpus, threadCount: processorCount) == walked)
  }
}

@Test
func osdataCpuChunksMatchTheCanonicalDocumentAcrossDigitBoundariesAndEnd() {
  let threadCount: UInt64 = 4_096
  var canonical: [UInt8] = []
  walkDebugOsdataXml(.cpus, threadCount: threadCount) { canonical.append($0) }
  let total = UInt64(canonical.count)
  let text = String(decoding: canonical, as: UTF8.self)
  func offsetOf(_ needle: String) -> UInt64 {
    guard let range = text.range(of: needle) else { return total }
    return UInt64(text[..<range.lowerBound].utf8.count)
  }

  var offsets: [UInt64] = [0, 1, total / 2, total - 1, total]
  for processor in [9, 10, 99, 100, 999, 1_000, 4_095] {
    let start = offsetOf("<item><column name=\"processor\">\(processor)</column></item>")
    offsets.append(contentsOf: [start - 1, start, start + 1, start + 17])
  }
  var unique: [UInt64] = []
  for offset in offsets where offset <= total && !unique.contains(offset) {
    unique.append(offset)
  }

  for offset in unique {
    var wire: [UInt8] = []
    #expect(replyOsdataXml(.cpus, offset, 256, threadCount: threadCount) { wire.append($0) })
    guard let payload = unpack(wire) else {
      Issue.record("osdata chunk reply did not unpack")
      return
    }
    let available = total - offset
    let count = min(UInt64(256), available)
    let expected = String(decoding: canonical[Int(offset)..<Int(offset + count)], as: UTF8.self)
    #expect(payload == (count < available ? "m" : "l") + expected)
  }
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
func legacyContinueAndStepAtWriteTheDescribedProgramCounterBeforeRunning() {
  let architecture = DebugTargetArchitecture.x64
  var machine = Machine(
    registers: .init(repeating: 0, count: Int(architecture.registerBytes)),
    memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  let pcOffset = Int(architecture.registerSpan(architecture.programCounter)!.offset)

  var result = runBytes(
    packetBytes("c1234"), &machine, session: session, targetArchitecture: architecture)
  #expect(result.0 == .resumed && machine.continued)
  #expect(machine.registers[pcOffset] == 0x34 && machine.registers[pcOffset + 1] == 0x12)
  #expect(machine.registers[pcOffset + 7] == 0)

  machine.continued = false
  machine.stepped = false
  result = runBytes(
    packetBytes("sffff"), &machine, session: session, targetArchitecture: architecture)
  #expect(result.0 == .stepped && machine.stepped && !machine.continued)
  #expect(machine.registers[pcOffset] == 0xff && machine.registers[pcOffset + 1] == 0xff)
  #expect(machine.registers[pcOffset + 2] == 0)

  // Malformed input and missing architecture evidence are errors before the
  // machine runs; neither changes the program counter again nor resumes it.
  machine.continued = false
  machine.stepped = false
  let pc = Array(machine.registers[pcOffset..<(pcOffset + 8)])
  result = runBytes(
    packetBytes("c123x"), &machine, session: session, targetArchitecture: architecture)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  result = runBytes(packetBytes("s123"), &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(!machine.continued && !machine.stepped)
  #expect(Array(machine.registers[pcOffset..<(pcOffset + 8)]) == pc)
}

@Test
func memorySearchFindsTheFirstExactBinaryPatternOrRefusesInaccessibleEvidence() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  machine.memory[0x80] = 0xaa
  machine.memory[0x81] = 0xbb
  machine.memory[0x82] = 0xaa
  machine.memory[0x83] = 0xbb
  machine.memory[0x84] = 0xaa
  machine.memory[0x85] = 0xbb
  machine.memory[0x90] = 0
  machine.memory[0x91] = 35
  machine.memory[0x92] = 125
  let session = stoppedSession()

  var result = runBytes(
    packetBytes("qSearch:memory:80;10;") + [0xaa, 0xbb], &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "1,80")
  result = runBytes(
    packetBytes("qSearch:memory:81;10;") + [0xaa, 0xbb], &machine, session: session)
  #expect(unpack(result.1) == "1,82")
  result = runBytes(
    packetBytes("qSearch:memory:80;10;") + [0xbb, 0xbb], &machine, session: session)
  #expect(unpack(result.1) == "0")

  // The pattern is decoded binary data, not hexadecimal text. Zero, '#' and
  // '}' compare as themselves at this layer.
  let binarySearch = packetBytes("qSearch:memory:88;20;") + [0, 35, 125]
  result = runBytes(binarySearch, &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "1,90")

  // A pattern that cannot fit in the range is absence evidence without any
  // memory access; an unreadable byte inside a possible occurrence is an
  // error rather than proof of absence.
  var reads = 0
  result = runBytes(
    packetBytes("qSearch:memory:80;2;") + [0xaa, 0xbb, 0xaa, 0xbb], &machine,
    session: session,
    readMemoryOverride: { address in
      reads += 1
      return machine.memory[Int(address)]
    })
  #expect(unpack(result.1) == "0" && reads == 0)
  result = run("qSearch:memory:f0;20;aabb", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("qSearch:memory:ffffffffffffffff;2;aa", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("qSearch:memory:80;10;", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("qSearch:memory:80,10,aa", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("qSearch:memory:zz;10;aa", &machine, session: session)
  #expect(unpack(result.1) == "E01")
}

@Test
func memorySearchTwoWayScanAgreesWithAscendingCandidateEvidence() {
  func naive(_ pattern: [UInt8], _ memory: [UInt8]) -> UInt64? {
    guard !pattern.isEmpty, memory.count >= pattern.count else { return nil }
    for position in 0...(memory.count - pattern.count) {
      var matched = true
      for index in 0..<pattern.count where memory[position + index] != pattern[index] {
        matched = false
        break
      }
      if matched { return UInt64(1_000 + position) }
    }
    return nil
  }
  func check(_ pattern: [UInt8], _ memory: [UInt8]) {
    let result = debugMemorySearch(
      address: 1_000, length: UInt64(memory.count), patternBytes: UInt64(pattern.count),
      patternByte: { pattern[Int($0)] }, readMemory: { memory[Int($0 - 1_000)] })
    let expected = naive(pattern, memory)
    switch (result, expected) {
    case (.notFound, nil):
      break
    case (.found(let address), .some(let expectedAddress)):
      #expect(address == expectedAddress)
    default:
      Issue.record("two-way memory search disagreed with ascending candidate evidence")
    }
  }

  // Exhaustive short binary cases cover the periodic overlaps that make
  // candidate verification expensive and make shift mistakes skip or repeat
  // occurrences. Longer deterministic ternary cases exercise both branches
  // of the critical factorization without depending on timing.
  for patternLength in 1...5 {
    for patternMask in 0..<(1 << patternLength) {
      let pattern = (0..<patternLength).map {
        (patternMask & (1 << $0)) == 0 ? UInt8(0x61) : UInt8(0x62)
      }
      for memoryLength in patternLength...8 {
        for memoryMask in 0..<(1 << memoryLength) {
          let memory = (0..<memoryLength).map {
            (memoryMask & (1 << $0)) == 0 ? UInt8(0x61) : UInt8(0x62)
          }
          check(pattern, memory)
        }
      }
    }
  }

  var state: UInt64 = 0x243f_6a88_85a3_08d3
  func nextByte() -> UInt8 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return UInt8(0x61 + (state >> 61) % 3)
  }
  for _ in 0..<240 {
    let pattern = (0..<29).map { _ in nextByte() }
    let memory = (0..<173).map { _ in nextByte() }
    check(pattern, memory)
  }
}

@Test
func memorySearchDoesNotRecheckPeriodicCandidatesQuadratically() {
  // A 127-byte partial match at almost every position is the worst shape for
  // candidate-at-a-time verification. The two-way scan proves each shift
  // from comparison evidence instead, so its memory accessor calls remain
  // bounded by the protocol's linear comparison guarantee. Counting reads is
  // machine-independent scale evidence rather than a wall-clock assertion.
  let memory = [UInt8](repeating: 0x61, count: 4_096)
  let pattern = [UInt8](repeating: 0x61, count: 127) + [0x62]
  var reads = 0
  let result = debugMemorySearch(
    address: 0, length: UInt64(memory.count), patternBytes: UInt64(pattern.count),
    patternByte: { pattern[Int($0)] },
    readMemory: { address in
      reads += 1
      return memory[Int(address)]
    })
  #expect(result == .notFound)
  #expect(reads <= 2 * memory.count - pattern.count)
  print("debug memory search repetitive miss reads: \(reads)")
}

@Test
func framedCtrlCPacketInterruptsARunningMachineWithAnOKAcknowledgement() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  var running = stoppedSession()
  running.noteResumed()
  var result = run("vCtrlC", &machine, session: running)
  #expect(result.0 == .interrupted && unpack(result.1) == "OK")

  // While stopped the packet is not an operation on an already stopped CPU
  // and remains unknown rather than queueing a surprise halt after the next
  // resume. Other racing packets still receive the unsupported empty reply.
  result = run("vCtrlC", &machine, session: stoppedSession())
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("vCtrlCx", &machine, session: running)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func memoryChecksumUsesTheRemoteProtocolCrcExactly() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  machine.memory[0x80] = 1
  machine.memory[0x81] = 2
  machine.memory[0x82] = 3
  machine.memory[0x83] = 4
  machine.memory[0x90] = 0x31
  machine.memory[0x91] = 0x32
  machine.memory[0x92] = 0x33
  machine.memory[0x93] = 0x34
  machine.memory[0x94] = 0x35
  machine.memory[0x95] = 0x36
  machine.memory[0x96] = 0x37
  machine.memory[0x97] = 0x38
  machine.memory[0x98] = 0x39
  let session = stoppedSession()

  var result = run("qCRC:80,4", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "C793737cd")
  // The standard 123456789 vector proves bit order exactly. The empty range
  // is the protocol initial pattern, while eight zero bytes distinguish this
  // non-inverted spelling from the kernel dump format's little-endian
  // inverted CRC.
  result = run("qCRC:90,9", &machine, session: session)
  #expect(unpack(result.1) == "C376e6e7")
  result = run("qCRC:a0,0", &machine, session: session)
  #expect(unpack(result.1) == "Cffffffff")
  result = run("qCRC:88,8", &machine, session: session)
  #expect(unpack(result.1) == "C6904bb59")
  // Access failure, a wrapping range and malformed fields are errors; no
  // partial checksum becomes range evidence.
  result = run("qCRC:ff,2", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("qCRC:ffffffffffffffff,2", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("qCRC:", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("qCRC:80", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("qCRC:80,x", &machine, session: session)
  #expect(unpack(result.1) == "E01")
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
func multiMemoryReadBatchesExactRangesIntoOneBinarySnapshot() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  machine.memory[0x80] = 97   // a
  machine.memory[0x81] = 98   // b
  machine.memory[0x82] = 99   // c
  machine.memory[0x83] = 100  // d
  machine.memory[0x90] = 101  // e
  machine.memory[0x91] = 102  // f
  machine.memory[0xa0] = 125  // }, which the binary reply must escape
  let session = stoppedSession()

  var result = run("MultiMemRead:ranges:80,4,90,2,a0,1;", &machine, session: session)
  #expect(result.0 == .replied)
  #expect(unpack(result.1) == "4,2,1;abcdef}]")
  #expect(unescapeRSP(unpack(result.1) ?? "") == "4,2,1;abcdef}")

  result = run("MultiMemRead:ranges:80,0;", &machine, session: session)
  #expect(unpack(result.1) == "0;")
  result = run("MultiMemRead:ranges:ffffffffffffffff,0;", &machine, session: session)
  #expect(unpack(result.1) == "0;")
  result = run("qSupported", &machine, session: session)
  #expect(unpack(result.1)?.contains("MultiMemRead+") == true)
}

@Test
func multiMemoryReadUsesPrefixesAndNeverRereadsAfterFraming() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  var reads: [UInt64] = []
  var bytes: [UInt64: UInt8] = [0x90: 65, 0x91: 66, 0xa0: 67, 0xa1: 68]
  var framed = false
  var readsAfterFraming = 0
  let result = runBytes(
    packetBytes("MultiMemRead:ranges:90,4,a0,2;"), &machine,
    session: stoppedSession(),
    readMemoryOverride: { address in
      if framed { readsAfterFraming += 1 }
      reads.append(address)
      return bytes[address]
    },
    sendObserver: { byte in
      if byte == 36 && !framed {  // $
        framed = true
        bytes[0x90] = 88   // X
        bytes[0x91] = 89   // Y
        bytes[0xa0] = 90   // Z
      }
    })
  // The first range stops at its first inaccessible byte and therefore
  // contributes only its proved prefix. The later range is independent, and
  // the six accesses are the whole implementation: output is not reread or
  // reconstructed after framing begins.
  #expect(result.0 == .replied)
  #expect(unpack(result.1) == "2,2;ABCD")
  #expect(reads == [0x90, 0x91, 0x92, 0xa0, 0xa1])
  #expect(readsAfterFraming == 0)
}

@Test
func multiMemoryReadValidatesTheWholeListBeforeAnyMemoryAccess() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let malformed = [
    "MultiMemRead:ranges:;",
    "MultiMemRead:ranges:80,1",
    "MultiMemRead:ranges:80,1;x",
    "MultiMemRead:ranges:80;",
    "MultiMemRead:ranges:80,x;",
    "MultiMemRead:ranges:ffffffffffffffff,2;",
    "MultiMemRead:ranges:10000000000000000,0;",
    "MultiMemRead:ranges:0,10000000000000000;",
  ]
  for packet in malformed {
    var reads = 0
    let result = runBytes(
      packetBytes(packet), &machine, session: stoppedSession(),
      readMemoryOverride: { _ in
        reads += 1
        return 0
      })
    #expect(result.0 == .replied && unpack(result.1) == "E01" && reads == 0)
  }

  let sixtyFive = (0..<65).map { _ in "0,0" }.joined(separator: ",")
  var result = run("MultiMemRead:ranges:\(sixtyFive);", &machine, session: stoppedSession())
  var zeroLengths = (0..<65).map { _ in "0" }.joined(separator: ",")
  #expect(unpack(result.1) == zeroLengths + ";")

  // The shortest spelling of 1,019 ranges exactly fills the stub's 4,096-byte
  // input packet. Fixed reply storage covers that entire wire-visible bound,
  // so there is no smaller artificial range-count refusal.
  let maximum = 1019
  let maximumRanges = (0..<maximum).map { _ in "0,0" }.joined(separator: ",")
  let maximumPacket = "MultiMemRead:ranges:\(maximumRanges);"
  #expect(packetBytes(maximumPacket).count == 4096)
  result = run(maximumPacket, &machine, session: stoppedSession())
  zeroLengths = (0..<maximum).map { _ in "0" }.joined(separator: ",")
  #expect(unpack(result.1) == zeroLengths + ";")
}

@Test
func multiMemoryReadCapsTheFixedBinarySnapshotAsAPartialPrefix() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  var reads = 0
  let result = runBytes(
    packetBytes("MultiMemRead:ranges:0,401;"), &machine,
    session: stoppedSession(),
    readMemoryOverride: { _ in
      reads += 1
      return 120  // x
    })
  #expect(result.0 == .replied)
  let payload = unpack(result.1) ?? ""
  #expect(payload.hasPrefix("400;"))
  #expect(payload.count == 4 + 1024)
  #expect(reads == 1024)

  // Once the fixed snapshot is exactly full a later range is not probed at
  // all: its zero length is evidence about the reply budget, not a claim that
  // its memory was inaccessible.
  reads = 0
  let full = runBytes(
    packetBytes("MultiMemRead:ranges:0,400,0,1;"), &machine,
    session: stoppedSession(),
    readMemoryOverride: { _ in
      reads += 1
      return 120  // x
    })
  let fullPayload = unpack(full.1) ?? ""
  #expect(full.0 == .replied)
  #expect(fullPayload.hasPrefix("400,0;"))
  #expect(fullPayload.count == 6 + 1024)
  #expect(reads == 1024)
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

@Test
func multiBreakpointExecutesTheProvenSequenceInOrderWithIndependentResults() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  let session = stoppedSession()

  var result = run(
    "jMultiBreakpoint:{\"breakpoint_requests\":[\"Z0,1000,4\",\"z0,1000,4\",\"Z2,2000,8\"]}",
    &machine, session: session)
  #expect(result.0 == .replied)
  #expect(unescapeRSP(unpack(result.1) ?? "") == "{\"results\":[\"OK\",\"OK\",\"OK\"]}")
  #expect(machine.breakpointOperations == [90, 122, 90])
  #expect(machine.breakpointTypes == [0, 0, 2])
  #expect(machine.breakpointAddresses == [0x1000, 0x1000, 0x2000])
  #expect(machine.breakpointKinds == [4, 4, 8])

  // A malformed or unsupported request contributes its own E01 and does not
  // stop later requests in the non-atomic sequence.
  machine.breakpointOperations.removeAll()
  machine.breakpointTypes.removeAll()
  machine.breakpointAddresses.removeAll()
  machine.breakpointKinds.removeAll()
  result = run(
    "jMultiBreakpoint:{\"breakpoint_requests\":[\"Z5,1000,4\",\"z0,1000\",\"Z1,3000,4\"]}",
    &machine, session: session)
  #expect(unescapeRSP(unpack(result.1) ?? "") == "{\"results\":[\"E01\",\"E01\",\"OK\"]}")
  #expect(machine.breakpointOperations == [90])
  #expect(machine.breakpointTypes == [1])
  #expect(machine.breakpointAddresses == [0x3000] && machine.breakpointKinds == [4])

  // A refused machine operation is also only that element's result.
  machine.breakpointResult = false
  result = run(
    "jMultiBreakpoint:{\"breakpoint_requests\":[\"Z0,1000,4\"]}",
    &machine, session: session)
  #expect(unescapeRSP(unpack(result.1) ?? "") == "{\"results\":[\"E01\"]}")
}

@Test
func multiBreakpointValidatesTheWholeJsonEnvelopeBeforeAnyMachineMutation() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  let session = stoppedSession()

  // JSON whitespace is insignificant at the object and array grammar
  // positions; an empty sequence is exact and valid.
  var result = run(
    "jMultiBreakpoint:{ \"breakpoint_requests\" : [ ] }",
    &machine, session: session)
  #expect(result.0 == .replied)
  #expect(unescapeRSP(unpack(result.1) ?? "") == "{\"results\":[]}")
  #expect(machine.breakpointOperations.isEmpty)

  // Key escapes decode before member-name comparison as well.
  result = run(
    "jMultiBreakpoint:{\"breakpoint\\u005frequests\":[]}",
    &machine, session: session)
  #expect(unescapeRSP(unpack(result.1) ?? "") == "{\"results\":[]}")

  // JSON string escapes are decoded before the operation grammar is read.
  // An escaped quote is valid JSON but not a z/Z separator and fails
  // independently; an escaped comma is exactly the grammar's comma.
  result = run(
    "jMultiBreakpoint:{\"breakpoint_requests\":[\"Z0\\\"1000,4\",\"Z0,1000,4\"]}",
    &machine, session: session)
  #expect(unescapeRSP(unpack(result.1) ?? "") == "{\"results\":[\"E01\",\"OK\"]}")
  #expect(machine.breakpointOperations == [90])
  machine.breakpointOperations.removeAll()
  result = run(
    "jMultiBreakpoint:{\"breakpoint_requests\":[\"Z0\\u002c1000,4\"]}",
    &machine, session: session)
  #expect(unescapeRSP(unpack(result.1) ?? "") == "{\"results\":[\"OK\"]}")
  #expect(machine.breakpointOperations == [90])
  machine.breakpointOperations.removeAll()

  // An unpaired UTF-16 surrogate is still a complete JSON string under RFC
  // 8259. Its non-ASCII contents cannot spell a z/Z operation, so the batch
  // envelope remains valid while that independent operation is E01.
  result = run(
    "jMultiBreakpoint:{\"breakpoint_requests\":[\"Z0\\uD8341000,4\"]}",
    &machine, session: session)
  #expect(unescapeRSP(unpack(result.1) ?? "") == "{\"results\":[\"E01\"]}")
  #expect(machine.breakpointOperations.isEmpty)

  // Trailing object members, a missing array close, non-string elements and
  // trailing bytes are malformed packets. No prefix request executes before
  // that malformed evidence is answered.
  for malformed in [
    "jMultiBreakpoint:{\"breakpoint_requests\":[\"Z0,1000,4\"],\"extra\":[]}",
    "jMultiBreakpoint:{\"breakpoint_requests\":[\"Z0,1000,4\"]",
    "jMultiBreakpoint:{\"breakpoint_requests\":[\"Z0,1000,4\",0]}",
    "jMultiBreakpoint:{\"breakpoint_requests\":[]}x",
  ] {
    result = run(malformed, &machine, session: session)
    #expect(result.0 == .replied && unpack(result.1) == "E01")
  }
  #expect(machine.breakpointOperations.isEmpty)

  result = run("qSupported", &machine, session: session)
  #expect(unpack(result.1)?.contains("jMultiBreakpoint+") == true)
}

// MARK: - Processors as threads

/// A stopped machine of `cpus` processors, each with its own registers.
private struct ThreadedMachine {
  var registers: [[UInt8]]
  var selected: UInt64 = 1
  var runThread: UInt64 = 0
  var continued = false
  var stepped = false
  var session = RemoteStop()
  let spans: [(offset: UInt64, bytes: UInt64)] = [(0, 8), (8, 4)]

  init(cpus: Int) {
    registers = (0..<cpus).map { cpu in (0..<12).map { UInt8(truncatingIfNeeded: cpu * 16 + $0) } }
    _ = session.connect(true, true) { true }
  }

  mutating func send(_ text: String) -> String? {
    let bytes = packetBytes(text)
    var output: [UInt8] = []
    var registers = self.registers
    var selected = self.selected
    var runThread = self.runThread
    var continued = self.continued
    var stepped = self.stepped
    let spans = self.spans
    let count = UInt64(registers.count)
    _ = handleDebugPacket(
      &session, UInt64(bytes.count), { bytes[Int($0)] },
      registerBytes: 12,
      getRegisterByte: { registers[Int(selected - 1)][Int($0)] },
      setRegisterByte: { index, byte in
        registers[Int(selected - 1)][Int(index)] = byte
        return true
      },
      threadRegisterByte: { thread, offset in
        guard thread >= 1, thread <= count, offset < 12 else { return nil }
        return registers[Int(thread - 1)][Int(offset)]
      },
      setThreadRegisterByte: { thread, offset, byte in
        guard thread >= 1, thread <= count, offset < 12 else { return false }
        registers[Int(thread - 1)][Int(offset)] = byte
        return true
      },
      readMemory: { _ in nil }, writeMemory: { _, _ in false },
      continueAll: {
        continued = true
        return true
      },
      stepAll: {
        stepped = true
        return true
      },
      threadCount: count, currentThread: selected,
      selectThread: { thread in
        guard thread >= 1, thread <= count else { return false }
        selected = thread
        return true
      },
      registerSpan: { $0 < 2 ? spans[Int($0)] : nil },
      selectRunThread: { thread in
        guard thread <= count else { return false }
        runThread = thread
        return true
      },
      send: { output.append($0) })
    self.registers = registers
    self.selected = selected
    self.runThread = runThread
    self.continued = continued
    self.stepped = stepped
    return unpack(output)
  }
}

@Test func everyProcessorIsAThreadTheDebuggerCanSelect() {
  var machine = ThreadedMachine(cpus: 4)
  #expect(machine.send("qfThreadInfo") == "m1,2,3,4")
  #expect(machine.send("qsThreadInfo") == "l")
  #expect(machine.send("?") == "T05thread:1;")
  #expect(machine.send("qC") == "QC1")

  // Each thread shows its own processor's registers.
  var seen: [String] = []
  for thread in 1...4 {
    #expect(machine.send("Hg\(thread)") == "OK")
    #expect(machine.send("qC") == "QC\(thread)")
    #expect(machine.send("T\(thread)") == "OK")
    seen.append(machine.send("g") ?? "")
  }
  #expect(Set(seen).count == 4)
  #expect(seen[2] == machine.registers[2].map { String(format: "%02x", $0) }.joined())

  // Threads the machine does not have are refused and select nothing.
  #expect(machine.send("Hg5") == "E01")
  #expect(machine.send("T5") == "E01")
  #expect(machine.send("T0") == "E01")
  #expect(machine.send("Hgzz") == "E01")
  #expect(machine.send("qC") == "QC4")
  // "Any thread" and "all threads" keep the selection.
  #expect(machine.send("Hg0") == "OK")
  #expect(machine.send("Hg-1") == "OK")
  #expect(machine.send("Hc-1") == "OK")
  #expect(machine.send("qC") == "QC4")

  // No other minus spelling is a thread designator. Malformed selection
  // packets are errors and leave both selections untouched.
  #expect(machine.send("Hc3") == "OK")
  #expect(machine.runThread == 3)
  for malformed in ["Hg-", "Hg-0", "Hg-2", "Hg-1x", "Hc-", "Hc-0", "Hc-2", "Hc-1x"] {
    #expect(machine.send(malformed) == "E01")
  }
  #expect(machine.selected == 4)
  #expect(machine.runThread == 3)
  #expect(machine.send("qC") == "QC4")
}

@Test func aLongThreadListIsServedInBoundedPages() {
  var machine = ThreadedMachine(cpus: 600)
  var listed: [String] = []
  var reply = machine.send("qfThreadInfo") ?? ""
  var pages = 0
  while reply.hasPrefix("m") {
    listed += reply.dropFirst().split(separator: ",").map(String.init)
    pages += 1
    reply = machine.send("qsThreadInfo") ?? ""
  }
  #expect(reply == "l")
  #expect(pages > 1)
  #expect(listed == (1...600).map { String($0, radix: 16) })
  // Asking again after the end starts nothing over by itself.
  #expect(machine.send("qsThreadInfo") == "l")
}

@Test func oneRegisterOfTheSelectedThreadIsReadAndWritten() {
  var machine = ThreadedMachine(cpus: 2)
  #expect(machine.send("Hg2") == "OK")
  #expect(machine.send("p0") == "1011121314151617")
  #expect(machine.send("p1") == "18191a1b")
  #expect(machine.send("P1=a1b2c3d4") == "OK")
  #expect(machine.send("p1") == "a1b2c3d4")
  // The other processor's registers are untouched.
  #expect(machine.registers[0] == (0..<12).map { UInt8($0) })
  // A write of the wrong width, or with a bad digit, changes nothing.
  #expect(machine.send("P1=a1b2") == "E01")
  #expect(machine.send("P1=a1b2c3zz") == "E01")
  #expect(machine.send("p1") == "a1b2c3d4")
  // A register the description does not have is unsupported, not an error
  // the debugger would retry.
  #expect(machine.send("p2") == "")
  #expect(machine.send("P2=00") == "")
}


@Test func vContContinuesOrStepsTheNamedProcessorOnlyInAllStopForm() {
  var machine = ThreadedMachine(cpus: 4)
  #expect(machine.send("vCont?") == "vCont;c;s;r")
  machine.continued = false
  #expect(machine.send("vCont;c") == nil)
  #expect(machine.continued)
  #expect(machine.session.running)

  // Once the synchronous stop is reported, a step action names its processor
  // directly rather than depending on a separate Hc packet.
  let stoppedForStep = machine.session.stopEvent()
  #expect(stoppedForStep)
  machine.stepped = false
  #expect(machine.send("vCont;s:3") == nil)
  #expect(machine.stepped && machine.runThread == 3)
  #expect(machine.session.running)

  // No partial processor model is invented: lists, per-thread continue actions
  // and malformed forms are unsupported while the exact all-stop forms remain.
  let stoppedForRefusals = machine.session.stopEvent()
  #expect(stoppedForRefusals)
  machine.stepped = false
  machine.continued = false
  #expect(machine.send("vCont;c:2") == "")
  #expect(machine.send("vCont;c:0") == "")
  #expect(machine.send("vCont;c;s:2") == "")
  #expect(machine.send("vCont;s:5") == "E01")
  #expect(machine.send("vCont;s:zz") == "E01")
  #expect(machine.send("vCont;s") == "")
  #expect(machine.send("vCont;s:-1") == "")
  #expect(!machine.continued && !machine.stepped)
  #expect(machine.send("vCont;s:0") == nil)
  #expect(machine.stepped && machine.runThread == 0)

  // The all-thread continue designator is the same whole-machine transition.
  let stoppedForContinueAll = machine.session.stopEvent()
  #expect(stoppedForContinueAll)
  machine.continued = false
  #expect(machine.send("vCont;c:-1") == nil)
  #expect(machine.continued && machine.session.running)

  // A range step is the protocol's explicitly permitted degenerate single
  // step. Its bounds are exact packet evidence, but the operation itself is
  // the one named processor step the board can perform. An empty range is
  // exactly equivalent to a step by the protocol.
  var stoppedForRange = machine.session.stopEvent()
  #expect(stoppedForRange)
  machine.stepped = false
  #expect(machine.send("vCont;r1000,2000:2") == nil)
  #expect(machine.stepped && machine.runThread == 2)
  stoppedForRange = machine.session.stopEvent()
  #expect(stoppedForRange)
  machine.stepped = false
  #expect(machine.send("vCont;r1000,1000:0") == nil)
  #expect(machine.stepped && machine.runThread == 0)

  stoppedForRange = machine.session.stopEvent()
  #expect(stoppedForRange)
  machine.stepped = false
  #expect(machine.send("vCont;r1000,2000") == "")
  #expect(machine.send("vCont;r1000,2000:-1") == "")
  #expect(machine.send("vCont;r1000,fff:2") == "E01")
  #expect(machine.send("vCont;r1000;2000:2") == "E01")
  #expect(machine.send("vCont;r,2000:2") == "E01")
  #expect(machine.send("vCont;r1000,2000:5") == "E01")
  #expect(machine.send("vCont;r1000,2000:2;c") == "")
  #expect(!machine.stepped)
}

@Test func aSingleProcessorStubAnswersAsBefore() {
  var machine = Machine(registers: [1, 2], memory: [])
  var session = RemoteStop()
  _ = session.connect(true, true) { true }
  #expect(unpack(runBytes(packetBytes("?"), &machine, session: session).1) == "S05")
  #expect(unpack(runBytes(packetBytes("qfThreadInfo"), &machine, session: session).1) == "m1")
  #expect(unpack(runBytes(packetBytes("qC"), &machine, session: session).1) == "QC1")
  #expect(unpack(runBytes(packetBytes("Hg1"), &machine, session: session).1) == "OK")
  #expect(unpack(runBytes(packetBytes("p0"), &machine, session: session).1) == "")
}

private func putRegister64(_ value: UInt64, at offset: Int, into registers: inout [UInt8]) {
  for byte in 0..<8 {
    registers[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
  }
}

@Test func stopRepliesCarryTheArchitectureExpeditedRegisterEvidence() {
  let cases: [(DebugTargetArchitecture, [UInt64], [UInt64])] = [
    (.aarch64, [29, 31, 32], [0x1122_3344_5566_7788, 0x2122_3344_5566_7788, 0x3122_3344_5566_7788]),
    (.x64, [6, 7, 16], [0x4122_3344_5566_7788, 0x5122_3344_5566_7788, 0x6122_3344_5566_7788]),
    (.rv64, [8, 2, 32], [0x7122_3344_5566_7788, 0x8122_3344_5566_7788, 0x9122_3344_5566_7788]),
  ]
  for (architecture, numbers, values) in cases {
    var machine = Machine(
      registers: .init(repeating: 0, count: Int(architecture.registerBytes)), memory: [])
    for index in 0..<3 {
      let span = architecture.registerSpan(numbers[index])
      #expect(span?.bytes == 8)
      if let span {
        putRegister64(values[index], at: Int(span.offset), into: &machine.registers)
      }
    }
    let result = runBytes(
      packetBytes("?"), &machine, session: stoppedSession(),
      targetArchitecture: architecture)
    #expect(result.0 == .replied)
    let payload = unpack(result.1) ?? ""
    #expect(payload.hasPrefix("T05"))
    for index in 0..<3 {
      if let span = architecture.registerSpan(numbers[index]) {
        let number = String(numbers[index], radix: 16)
        let bytes = machine.registers[Int(span.offset)..<Int(span.offset + span.bytes)]
        let wire = bytes.map { String(format: "%02x", $0) }.joined()
        #expect(payload.contains("\(number):\(wire);"))
      }
    }
  }
}

@Test func aThreadStopInfoAnswerDoesNotAttributeTheSelectedRegistersToAnotherThread() {
  let architecture = DebugTargetArchitecture.x64
  var selectedRegisters = [UInt8](repeating: 0, count: Int(architecture.registerBytes))
  if let span = architecture.registerSpan(16) {
    putRegister64(0x1122_3344_5566_7788, at: Int(span.offset), into: &selectedRegisters)
  }
  var session = RemoteStop()
  #expect(session.connect(true, true) { true })

  func runThreadPacket(_ text: String, threadCount: UInt64) -> String? {
    let bytes = packetBytes(text)
    var output: [UInt8] = []
    _ = handleDebugPacket(
      &session, UInt64(bytes.count), { bytes[Int($0)] },
      registerBytes: architecture.registerBytes,
      getRegisterByte: { selectedRegisters[Int($0)] },
      setRegisterByte: { _, _ in false },
      readMemory: { _ in nil }, writeMemory: { _, _ in false },
      continueAll: { true }, stepAll: { true },
      targetArchitecture: architecture,
      threadCount: threadCount, currentThread: 1,
      selectThread: { _ in true },
      registerSpan: { architecture.registerSpan($0) },
      send: { output.append($0) })
    return unpack(output)
  }

  #expect(runThreadPacket("?", threadCount: 2)?.contains("10:") == true)
  let other = runThreadPacket("qThreadStopInfo2", threadCount: 2)
  #expect(other == "T05thread:2;")
  #expect(other?.contains("10:") == false)
}

@Test func anUndescribedExpeditedRegisterIsOmittedRatherThanInvented() {
  var output: [UInt8] = []
  replyStop(
    thread: 0, targetArchitecture: .x64,
    registerBytes: DebugTargetArchitecture.x64.registerBytes,
    getRegisterByte: { _ in 0xaa },
    registerSpan: { number in
      number == 6 ? (offset: 0, bytes: 8) : nil
    }) { output.append($0) }
  #expect(unpack(output) == "T056:aaaaaaaaaaaaaaaa;")

  output.removeAll()
  replyStop(
    thread: 0, targetArchitecture: .x64,
    registerBytes: 8,
    getRegisterByte: { _ in 0xaa },
    registerSpan: { number in
      number == 6 ? (offset: 0, bytes: 8) : nil
    }) { output.append($0) }
  #expect(unpack(output) == "S05")
}

@Test func stopReplyEncodesEveryExactCauseField() {
  let cases: [(DebugStopCause, String)] = [
    (.softwareBreakpoint, "T05swbreak:;thread:2;"),
    (.hardwareBreakpoint, "T05hwbreak:;thread:2;"),
    (.writeWatchpoint(0x2000), "T05watch:2000;thread:2;"),
    (.readWatchpoint(0x2001), "T05rwatch:2001;thread:2;"),
    (.accessWatchpoint(0x2002), "T05awatch:2002;thread:2;"),
  ]
  for (cause, expected) in cases {
    var output: [UInt8] = []
    replyStop(thread: 2, cause: cause) { output.append($0) }
    #expect(unpack(output) == expected)
  }
}

@Test func stopRepliesCarryTheExactCauseAndThreadStopInfo() {
  var machine = ThreadedMachine(cpus: 2)
  #expect(machine.send("?") == "T05thread:1;")

  _ = machine.send("c")
  #expect(machine.session.running)
  let softwareStop = machine.session.stopEvent(cause: .softwareBreakpoint, thread: 1)
  #expect(softwareStop)
  #expect(machine.send("?") == "T05swbreak:;thread:1;")
  #expect(machine.send("qThreadStopInfo2") == "T05thread:2;")
  #expect(machine.send("qThreadStopInfo1") == "T05swbreak:;thread:1;")
  #expect(machine.send("qThreadStopInfo3") == "E01")
  #expect(machine.send("qThreadStopInfo0") == "E01")

  _ = machine.send("c")
  let writeStop = machine.session.stopEvent(cause: .writeWatchpoint(0x2000), thread: 2)
  #expect(writeStop)
  #expect(machine.send("qThreadStopInfo2") == "T05watch:2000;thread:2;")
  #expect(machine.send("qThreadStopInfo1") == "T05thread:1;")

  _ = machine.send("c")
  let accessStop = machine.session.stopEvent(cause: .accessWatchpoint(0x3000), thread: 1)
  #expect(accessStop)
  #expect(machine.send("qThreadStopInfo1") == "T05awatch:3000;thread:1;")
  #expect(machine.send("qThreadStopInfo2") == "T05thread:2;")

  _ = machine.send("c")
  let interruptStop = machine.session.stopEvent(cause: .interrupt)
  #expect(interruptStop)
  #expect(machine.send("?") == "T02thread:1;")
}

/// Validates the frame and checksum of a reply whose payload may carry binary
/// bytes, then unescapes the protocol's output encoding back to memory bytes.
private func unpackBinary(_ output: [UInt8]) -> [UInt8]? {
  guard output.count >= 4, output[0] == 36, output[output.count - 3] == 35 else { return nil }
  let payload = Array(output[1..<(output.count - 3)])
  var sum: UInt64 = 0
  for byte in payload { sum = (sum + UInt64(byte)) & 255 }
  let high = nibble(output[output.count - 2])
  let low = nibble(output[output.count - 1])
  guard high < 16, low < 16, high * 16 + low == sum else { return nil }
  var bytes: [UInt8] = []
  var index = 0
  while index < payload.count {
    if payload[index] == 125 {  // }
      guard index + 1 < payload.count else { return nil }
      bytes.append(payload[index + 1] ^ 0x20)
      index += 2
    } else {
      bytes.append(payload[index])
      index += 1
    }
  }
  return bytes
}

@Test
func binaryMemoryReadCarriesEachByteOnceWithProtocolEscapes() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  let contents: [UInt8] = [0x24, 0x23, 0x7d, 0x2a, 0x00, 0xff, 0x41, 0x20]
  for (index, byte) in contents.enumerated() { machine.memory[0x80 + index] = byte }
  let result = run("x80,8", &machine, session: stoppedSession())
  #expect(result.0 == .replied)
  #expect(unpackBinary(result.1) == contents)
  // The payload's wire form is one byte per memory byte plus one extra byte
  // for each of the four escaped values: the hex form would have cost two
  // wire bytes for every memory byte, escaped or not.
  let payloadBytes = result.1.count - 4
  #expect(payloadBytes == contents.count + 4)
  // No raw '$' or '#' may appear inside the payload whatever memory held.
  let payload = Array(result.1[1..<(result.1.count - 3)])
  #expect(!payload.contains(36) && !payload.contains(35))
}

@Test
func binaryMemoryReadAnswersExactlyTheReadTheHexFormPerforms() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  for index in 0..<64 {
    machine.memory[index] = UInt8(truncatingIfNeeded: index * 31 + index / 8)
  }
  let session = stoppedSession()
  let binary = run("x0,40", &machine, session: session)
  let hex = run("m0,40", &machine, session: session)
  #expect(binary.0 == .replied && hex.0 == .replied)
  let content = unpackBinary(binary.1)
  #expect(content == Array(machine.memory[0..<0x40]))
  let hexText = unpack(hex.1) ?? ""
  var decoded: [UInt8] = []
  var position = hexText.startIndex
  while position < hexText.endIndex {
    let next = hexText.index(position, offsetBy: 2)
    decoded.append(UInt8(hexText[position..<next], radix: 16) ?? 0)
    position = next
  }
  #expect(content == decoded)
}

@Test
func binaryMemoryReadUsesOneCompleteSnapshotBeforeFraming() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  machine.memory[0x80] = 1
  machine.memory[0x81] = 2
  machine.memory[0x82] = 3
  machine.memory[0x83] = 4
  var reads = 0
  let memorySnapshot = machine.memory
  let result = runBytes(
    packetBytes("x80,4"), &machine, session: stoppedSession(),
    readMemoryOverride: { address in
      reads += 1
      if reads > 4 { return nil }
      return memorySnapshot[Int(address)]
    })
  #expect(result.0 == .replied)
  #expect(unpackBinary(result.1) == [1, 2, 3, 4])
  #expect(reads == 4)
}

@Test
func binaryMemoryReadRefusesMalformedOutOfRangeAndFailingReads() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 256))
  machine.memory[0x80] = 0x5a
  let session = stoppedSession()
  var result = run("x80,1", &machine, session: session)
  #expect(result.0 == .replied && unpackBinary(result.1) == [0x5a])
  result = run("xffff,1", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  #expect(result.1.first == 36 && result.1.count == 7)
  result = run("x80,0", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("x80,401", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("x80,2x", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("x,1", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  result = run("xffffffffffffffff,2", &machine, session: session)
  #expect(unpack(result.1) == "E01")
  #expect(machine.memory[0x80] == 0x5a)
}

@Test
func threadSuffixesAddressExplicitFramesWithoutChangingSelection() {
  var machine = Machine(registers: [0xaa, 0xbb], memory: .init(repeating: 0, count: 16))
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

  var result = run(
    "QThreadSuffixSupported", &machine, session: stoppedSession(),
    threadRegisterByte: readFrame, setThreadRegisterByte: writeFrame)
  #expect(result.0 == .replied && unpack(result.1) == "OK")
  result = run(
    "qSupported", &machine, session: stoppedSession(), threadCount: 2,
    threadRegisterByte: readFrame, setThreadRegisterByte: writeFrame)
  #expect(unpack(result.1)?.contains("QThreadSuffixSupported+") == true)
  result = run(
    "QThreadSuffixSupported", &machine, session: stoppedSession(),
    threadRegisterByte: readFrame)
  #expect(result.0 == .replied && unpack(result.1) == "")

  var session = stoppedSession()
  session.threadSuffixEnabled = true
  result = run(
    "g;thread:1;", &machine, session: session, threadCount: 2,
    threadRegisterByte: readFrame, setThreadRegisterByte: writeFrame)
  #expect(unpack(result.1) == "0102")
  result = run(
    "g;thread:2;", &machine, session: session, threadCount: 2,
    threadRegisterByte: readFrame, setThreadRegisterByte: writeFrame)
  #expect(unpack(result.1) == "0304")
  result = run(
    "G0506;thread:2;", &machine, session: session, threadCount: 2,
    threadRegisterByte: readFrame, setThreadRegisterByte: writeFrame)
  #expect(unpack(result.1) == "OK")
  #expect(frames[0] == [1, 2])
  #expect(frames[1] == [5, 6])
  #expect(machine.registers == [0xaa, 0xbb])

  for malformed in ["g", "g;thread:0;", "g;thread:3;", "g;thread:2", "g;thread:2;x"] {
    result = run(
      malformed, &machine, session: session, threadCount: 2,
      threadRegisterByte: readFrame, setThreadRegisterByte: writeFrame)
    #expect(unpack(result.1) == "E01")
  }
  let partialFrame: (UInt64, UInt64) -> UInt8? = { thread, offset in
    guard !(thread == 1 && offset == 1) else { return nil }
    return readFrame(thread, offset)
  }
  result = run(
    "g;thread:1;", &machine, session: session, threadCount: 2,
    threadRegisterByte: partialFrame, setThreadRegisterByte: writeFrame)
  #expect(unpack(result.1) == "E01")
}

@Test
func threadSuffixesApplyToSingleRegisterPacketsInArchitectureLayout() {
  let architecture: DebugTargetArchitecture = .x64
  let byteCount = Int(architecture.registerBytes)
  var machine = Machine(
    registers: .init(repeating: 0xaa, count: byteCount), memory: .init(repeating: 0, count: 16))
  var frames: [[UInt8]] = [
    .init(repeating: 0x11, count: byteCount),
    .init(repeating: 0x22, count: byteCount),
  ]
  let readFrame: (UInt64, UInt64) -> UInt8? = { thread, offset in
    guard thread >= 1, thread <= 2, offset < UInt64(byteCount) else { return nil }
    return frames[Int(thread - 1)][Int(offset)]
  }
  let writeFrame: (UInt64, UInt64, UInt8) -> Bool = { thread, offset, byte in
    guard thread >= 1, thread <= 2, offset < UInt64(byteCount) else { return false }
    frames[Int(thread - 1)][Int(offset)] = byte
    return true
  }
  guard let span = architecture.registerSpan(architecture.programCounter) else {
    Issue.record("x64 must describe its program counter")
    return
  }
  for index in 0..<Int(span.bytes) {
    frames[1][Int(span.offset) + index] = UInt8(index + 1)
  }

  var session = stoppedSession()
  session.threadSuffixEnabled = true
  let number = String(architecture.programCounter, radix: 16)
  var result = runBytes(
    packetBytes("p\(number);thread:2;"), &machine, session: session,
    targetArchitecture: architecture, threadCount: 2,
    threadRegisterByte: readFrame, setThreadRegisterByte: writeFrame)
  #expect(unpack(result.1) == "0102030405060708")

  let written = "8070605040302010"
  result = runBytes(
    packetBytes("P\(number)=\(written);thread:2;"), &machine, session: session,
    targetArchitecture: architecture, threadCount: 2,
    threadRegisterByte: readFrame, setThreadRegisterByte: writeFrame)
  #expect(unpack(result.1) == "OK")
  let expected: [UInt8] = [0x80, 0x70, 0x60, 0x50, 0x40, 0x30, 0x20, 0x10]
  for index in 0..<Int(span.bytes) {
    #expect(frames[1][Int(span.offset) + index] == expected[index])
  }
  #expect(frames[0][Int(span.offset)] == 0x11)
  #expect(machine.registers[Int(span.offset)] == 0xaa)

  result = runBytes(
    packetBytes("qThreadStopInfo2"), &machine, session: session,
    targetArchitecture: architecture, threadCount: 2,
    threadRegisterByte: readFrame, setThreadRegisterByte: writeFrame)
  let repeatedTwos = String(repeating: "22", count: 8)
  #expect(
    unpack(result.1)
      == "T056:\(repeatedTwos);7:\(repeatedTwos);10:8070605040302010;thread:2;")

  let partialFrame: (UInt64, UInt64) -> UInt8? = { thread, offset in
    guard offset != span.offset else { return nil }
    return readFrame(thread, offset)
  }
  result = runBytes(
    packetBytes("p\(number);thread:2;"), &machine, session: session,
    targetArchitecture: architecture, threadCount: 2,
    threadRegisterByte: partialFrame, setThreadRegisterByte: writeFrame)
  #expect(unpack(result.1) == "E01")
  result = runBytes(
    packetBytes("qThreadStopInfo2"), &machine, session: session,
    targetArchitecture: architecture, threadCount: 2,
    threadRegisterByte: partialFrame, setThreadRegisterByte: writeFrame)
  #expect(unpack(result.1) == "T05thread:2;")
  result = runBytes(
    packetBytes("qThreadStopInfo1"), &machine, session: session,
    targetArchitecture: architecture, threadCount: 2,
    threadRegisterByte: partialFrame, setThreadRegisterByte: writeFrame)
  let repeatedSelectedBytes = String(repeating: "aa", count: 8)
  #expect(
    unpack(result.1)
      == "T056:\(repeatedSelectedBytes);7:\(repeatedSelectedBytes);10:\(repeatedSelectedBytes);thread:1;")
}

@Test
func stopRepliesEnumerateThreadsAndParallelProgramCounters() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  var result = run(
    "QListThreadsInStopReply", &machine, session: stoppedSession(), threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "OK")
  result = run(
    "QListThreadsInStopReply", &machine, session: stoppedSession(), threadCount: 395)
  #expect(result.0 == .replied && unpack(result.1) == "OK")
  result = run(
    "QListThreadsInStopReply", &machine, session: stoppedSession(), threadCount: 396)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run(
    "QListThreadsInStopReply", &machine, session: stoppedSession(), threadCount: 4096)
  #expect(result.0 == .replied && unpack(result.1) == "")

  var session = stoppedSession()
  session.listThreadsInStopReply = true
  result = run(
    "?", &machine, session: session, threadCount: 3,
    threadProgramCounter: { thread in
      switch thread {
      case 1: return 0x1000
      case 2: return 0x2000
      case 3: return 0x3000
      default: return nil
      }
    })
  #expect(
    unpack(result.1)
      == "T05threads:1,2,3;thread-pcs:1000,2000,3000;thread:1;")

  result = run("?", &machine, session: session, threadCount: 3)
  #expect(unpack(result.1) == "T05threads:1,2,3;thread:1;")
  result = run(
    "?", &machine, session: session, threadCount: 3,
    threadProgramCounter: { thread in thread == 2 ? nil : 0x1000 })
  #expect(unpack(result.1) == "T05threads:1,2,3;thread:1;")

  var directOutput: [UInt8] = []
  replyStop(thread: 0, listThreads: true) { directOutput.append($0) }
  #expect(unpack(directOutput) == "T05threads:1;thread:1;")
  directOutput.removeAll()
  replyStop(
    thread: 0, listThreads: true, threadProgramCounter: { thread in thread == 1 ? 0x40 : nil }
  ) { directOutput.append($0) }
  #expect(unpack(directOutput) == "T05threads:1;thread-pcs:40;thread:1;")
}


@Test
func registerSaveRestoreRoundTripsTheSelectedFrameAndConsumesTheIdentifier() {
  var machine = ThreadedMachine(cpus: 2)
  #expect(machine.send("Hg2") == "OK")
  let original = machine.registers[1]
  #expect(machine.send("QSaveRegisterState") == "1")

  machine.registers[1] = .init(repeating: 0xff, count: 12)
  #expect(machine.send("QRestoreRegisterState:1") == "OK")
  #expect(machine.registers[1] == original)
  #expect(machine.registers[0] == (0..<12).map { UInt8($0) })
  #expect(machine.send("QRestoreRegisterState:1") == "E01")
}

@Test
func registerSaveIdentifiersRemainMonotonicAcrossTheFixedSlotCapacity() {
  var machine = ThreadedMachine(cpus: 1)
  #expect(machine.send("QSaveRegisterState") == "1")
  #expect(machine.send("QSaveRegisterState") == "2")
  #expect(machine.send("QSaveRegisterState") == "3")
  #expect(machine.send("QSaveRegisterState") == "4")
  #expect(machine.send("QSaveRegisterState") == "E01")

  #expect(machine.send("QRestoreRegisterState:2") == "OK")
  #expect(machine.send("QSaveRegisterState") == "5")
  #expect(machine.send("QRestoreRegisterState:2") == "E01")
  #expect(machine.send("QRestoreRegisterState:5") == "OK")
}

@Test
func registerSaveRestoreUsesTheExactSuffixedProcessorFrame() {
  var machine = ThreadedMachine(cpus: 2)
  #expect(machine.send("QThreadSuffixSupported") == "OK")
  #expect(machine.send("QSaveRegisterState") == "E01")
  #expect(machine.send("QSaveRegisterState;thread:2;") == "1")
  let first = machine.registers[0]
  let second = machine.registers[1]

  machine.registers[0] = .init(repeating: 0xaa, count: 12)
  machine.registers[1] = .init(repeating: 0xbb, count: 12)
  #expect(machine.send("QRestoreRegisterState:1;thread:1;") == "E01")
  #expect(machine.registers[0] == .init(repeating: 0xaa, count: 12))
  #expect(machine.send("QRestoreRegisterState:1;thread:2;") == "OK")
  #expect(machine.registers[0] == .init(repeating: 0xaa, count: 12))
  #expect(machine.registers[1] == second)
  #expect(first != second)

  // The save captures the frame as it is at the save, so thread 1's
  // original bytes are restored into the machine before it is taken.
  machine.registers[0] = first
  #expect(machine.send("QSaveRegisterState;thread:1;") == "2")
  machine.registers[0] = .init(repeating: 0xcc, count: 12)
  #expect(machine.send("QRestoreRegisterState:2;thread:2;") == "E01")
  #expect(machine.send("QRestoreRegisterState:2;thread:1;") == "OK")
  #expect(machine.registers[0] == first)
}

@Test
func malformedRegisterSavePacketsAreErrorsWithoutCreatingOrConsumingState() {
  var machine = ThreadedMachine(cpus: 1)
  #expect(machine.send("QSaveRegisterStatex") == "E01")
  #expect(machine.send("QRestoreRegisterState:") == "E01")
  #expect(machine.send("QRestoreRegisterState:0") == "E01")
  #expect(machine.send("QRestoreRegisterState:x") == "E01")
  #expect(machine.send("QRestoreRegisterState:4294967296") == "E01")
  #expect(machine.send("QRestoreRegisterState:1x") == "E01")

  #expect(machine.send("QSaveRegisterState") == "1")
  #expect(machine.send("QRestoreRegisterState:01") == "OK")
  #expect(machine.send("QRestoreRegisterState:01") == "E01")
}

@Test
func registerSavesResetAtTheDebuggerConnectionBoundary() {
  var machine = ThreadedMachine(cpus: 1)
  #expect(machine.send("QSaveRegisterState") == "1")
  machine.session.disconnect {}
  #expect(machine.session.connect(true, true) { true })
  #expect(machine.send("QRestoreRegisterState:1") == "E01")
  #expect(machine.send("QSaveRegisterState") == "1")
}

@Test
func aFailedRegisterRestoreKeepsItsSaveForRepair() {
  var session = RemoteStop()
  let frame: [UInt8] = [0xaa, 0xbb, 0xcc]
  let id = session.saveRegisters(thread: 1, byteCount: 3) { frame[Int($0)] }
  #expect(id == 1)

  var accepted: [UInt8] = []
  let failed = session.restoreRegisters(id: 1, thread: 1) { offset, byte in
    guard offset != 1 else { return false }
    accepted.append(byte)
    return true
  }
  #expect(!failed)
  #expect(accepted == [0xaa])

  accepted.removeAll()
  let restored = session.restoreRegisters(id: 1, thread: 1) { _, byte in
    accepted.append(byte)
    return true
  }
  #expect(restored)
  #expect(accepted == frame)
  #expect(!session.restoreRegisters(id: 1, thread: 1) { _, _ in true })
}


@Test
func watchpointSupportInfoReportsOnlyExplicitMachineCapability() {
  var machine = Machine(registers: [0, 0], memory: .init(repeating: 0, count: 8))
  let session = stoppedSession()

  // The colonless form is LLDB's packet-recognition probe, not a capability
  // value; it is answered even before an architecture exposes a count.
  var result = run("qWatchpointSupportInfo", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "OK")

  result = run("qWatchpointSupportInfo:", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")

  result = run(
    "qWatchpointSupportInfo:", &machine, session: session, hardwareWatchpointCount: 2)
  #expect(result.0 == .replied && unpack(result.1) == "num:2;")

  result = run(
    "qWatchpointSupportInfo:", &machine, session: session, hardwareWatchpointCount: 0)
  #expect(result.0 == .replied && unpack(result.1) == "num:0;")

  result = run(
    "qWatchpointSupportInfo:trailing", &machine, session: session,
    hardwareWatchpointCount: 2)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
}


@Test
func errorStringsAreConnectionStateAndDecorateExactMachineFailures() {
  var machine = ThreadedMachine(cpus: 1)
  #expect(machine.send("m0,1") == "E01")
  #expect(machine.send("QEnableErrorStringsx") == "")
  #expect(machine.send("QEnableErrorStrings") == "OK")

  #expect(machine.send("m0,1") == "E01;" + hexEncodedASCII("memory read failed"))
  #expect(machine.send("M0,1:00") == "E01;" + hexEncodedASCII("memory write failed"))
  #expect(machine.send("Z1,0,1") == "E01;" + hexEncodedASCII("breakpoint operation failed"))
  #expect(machine.send("qCRC:x") == "E01")

  machine.session.disconnect {}
  #expect(machine.session.connect(true, true) { true })
  #expect(machine.send("m0,1") == "E01")
}


private func unescapeRSP(_ payload: String) -> String {
  var out: [UInt8] = []
  let bytes = Array(payload.utf8)
  var index = 0
  while index < bytes.count {
    if bytes[index] == 125, index + 1 < bytes.count {  // }
      out.append(bytes[index + 1] ^ 0x20)
      index += 2
    } else {
      out.append(bytes[index])
      index += 1
    }
  }
  return String(decoding: out, as: UTF8.self)
}

@Test
func processInfoAnswersTheExactMachineEvidenceOnlyWithArchitectureEvidence() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  // Without positive target-architecture evidence there are no process facts
  // to report; the probe remains the protocol's unsupported empty reply.
  var result = run("qProcessInfo", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")

  result = runBytes(
    packetBytes("qProcessInfo"), &machine, session: session, targetArchitecture: .aarch64)
  #expect(
    result.0 == .replied
      && unpack(result.1)
        == "triple:616172636836342d756e6b6e6f776e2d6e6f6e65;endian:little;ptrsize:8;")
  result = runBytes(
    packetBytes("qProcessInfo"), &machine, session: session, targetArchitecture: .x64)
  #expect(
    unpack(result.1)
      == "triple:7838365f36342d756e6b6e6f776e2d6e6f6e65;endian:little;ptrsize:8;")
  result = runBytes(
    packetBytes("qProcessInfo"), &machine, session: session, targetArchitecture: .rv64)
  #expect(
    unpack(result.1)
      == "triple:726973637636342d756e6b6e6f776e2d6e6f6e65;endian:little;ptrsize:8;")
  // The machine is not a hosted process: no pid, user or name keys exist.
  result = runBytes(
    packetBytes("qProcessInfo"), &machine, session: session, targetArchitecture: .aarch64)
  #expect(unpack(result.1)?.contains("pid") == false)
  // Trailing bytes are not the exact LLDB discovery packet.
  result = runBytes(
    packetBytes("qProcessInfoX"), &machine, session: session, targetArchitecture: .aarch64)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func threadsInfoAnswersTheCanonicalJsonInventoryOnlyWhenItFitsOnePacket() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()

  var result = run("jThreadsInfo", &machine, session: session, threadCount: 1)
  #expect(result.0 == .replied && unescapeRSP(unpack(result.1) ?? "") == "[{\"tid\":1}]")
  result = run("jThreadsInfo", &machine, session: session, threadCount: 3)
  #expect(unescapeRSP(unpack(result.1) ?? "") == "[{\"tid\":1},{\"tid\":2},{\"tid\":3}]")

  // Every entry's closing brace is one protocol escape pair on the wire.
  result = run("jThreadsInfo", &machine, session: session, threadCount: 1)
  #expect(unpack(result.1) == "[{\"tid\":1}]]")

  // Decimal JSON numbers: processor ten is never the hex spelling of sixteen.
  result = run("jThreadsInfo", &machine, session: session, threadCount: 16)
  #expect(
    unescapeRSP(unpack(result.1) ?? "").contains("{\"tid\":10},")
      && !unescapeRSP(unpack(result.1) ?? "").contains("{\"tid\":a}"))

  // Invalid processor counts and a count whose document cannot cross as one
  // untorn packet make the packet unsupported rather than torn or partial.
  result = run("jThreadsInfo", &machine, session: session, threadCount: 0)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("jThreadsInfo", &machine, session: session, threadCount: 4_096)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = run("qSupported", &machine, session: session, threadCount: 4_096)
  #expect(unpack(result.1)?.contains("jThreadsInfo+") == false)
  result = run("qSupported", &machine, session: session, threadCount: 0)
  #expect(unpack(result.1)?.contains("jThreadsInfo+") == false)

  // Trailing bytes are not the exact inventory packet.
  result = run("jThreadsInfoX", &machine, session: session, threadCount: 1)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func threadExtendedInfoAnswersExactPerProcessorStopEvidence() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  var session = stoppedSession()
  session.stopCause = .writeWatchpoint(0x1234)
  session.stopThread = 2

  // LLDB's bare-colon capability probe is exactly OK; without it the client
  // never sends the JSON request form at all.
  var result = run(
    "jThreadExtendedInfo:", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied && unpack(result.1) == "OK")

  // The exact cause belongs to processor two. Other processors are generic
  // debug halts, and only processor one is the helper's selected thread.
  result = run(
    "jThreadExtendedInfo:{\"thread\":2}", &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied)
  #expect(
    unescapeRSP(unpack(result.1) ?? "")
      == "{\"tid\":2,\"processor\":2,\"selected\":false,\"stop_cause\":\"write_watchpoint\",\"watch_address\":4660}")
  result = run(
    "jThreadExtendedInfo:{\"thread\":1}", &machine, session: session, threadCount: 3)
  #expect(
    unescapeRSP(unpack(result.1) ?? "")
      == "{\"tid\":1,\"processor\":1,\"selected\":true,\"stop_cause\":\"trap\"}")

  // Documented extension keys are ignored after complete JSON validation,
  // including the scalar library offsets LLDB may send and nested extension
  // values whose braces and brackets occur inside strings as well as in the
  // container grammar. Whitespace and escaped key spelling remain semantic
  // JSON rather than wire spelling.
  result = run(
    "jThreadExtendedInfo:{ \"plo_pthread_tsd_base_offset\" : 0, \"plo_pthread_tsd_base_address_offset\" : 0, \"plo_pthread_tsd_entry_size\" : 0, \"dti_queue_index\" : 0, \"dti_voucher_index\" : 0, \"dti_qos_class_index\" : 0, \"thre\\u0061d\" : 2, \"note\" : \"ignored\", \"flag\" : true, \"nothing\" : null, \"offset\" : -12.5e+2, \"unicode\" : \"é𝄞\\uD834\\uDD1E\", \"nested\" : { \"array\" : [ 1, { \"text\" : \"}]\" } ], \"empty\" : [] } }",
    &machine, session: session, threadCount: 3)
  #expect(result.0 == .replied)
  #expect(
    unescapeRSP(unpack(result.1) ?? "")
      == "{\"tid\":2,\"processor\":2,\"selected\":false,\"stop_cause\":\"write_watchpoint\",\"watch_address\":4660}")

  // RFC 8259 admits even an unpaired UTF-16 surrogate escape in a string.
  // It is not interoperable Unicode, but this ignored extension value is not
  // decoded; rejecting the whole object would be stricter than LLDB's JSON
  // vocabulary rather than more exact. Both halves therefore validate as
  // complete strings and have no effect on the machine answer.
  for unicodeBoundary in [
    "jThreadExtendedInfo:{\"offsets\":\"\\uD834\",\"thread\":1}",
    "jThreadExtendedInfo:{\"offsets\":\"\\uDD1E\",\"thread\":1}",
  ] {
    result = run(unicodeBoundary, &machine, session: session, threadCount: 3)
    #expect(
      unescapeRSP(unpack(result.1) ?? "")
        == "{\"tid\":1,\"processor\":1,\"selected\":true,\"stop_cause\":\"trap\"}")
  }

  session.stopCause = .interrupt
  session.stopThread = 0
  result = run(
    "jThreadExtendedInfo:{\"thread\":3}", &machine, session: session, threadCount: 3)
  #expect(
    unescapeRSP(unpack(result.1) ?? "")
      == "{\"tid\":3,\"processor\":3,\"selected\":false,\"stop_cause\":\"interrupt\"}")
}

@Test
func threadExtendedInfoNestedExtensionValidationIsIterativeAndExact() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  let nestedArrays = String(repeating: "[", count: 96) + String(repeating: "]", count: 96)
  var result = run(
    "jThreadExtendedInfo:{\"ignored\":" + nestedArrays + ",\"thread\":1}",
    &machine, session: session, threadCount: 1)
  #expect(result.0 == .replied)
  #expect(
    unescapeRSP(unpack(result.1) ?? "")
      == "{\"tid\":1,\"processor\":1,\"selected\":true,\"stop_cause\":\"trap\"}")

  // Mixed object and array states are exact as well: empty containers may
  // close immediately, object member values may themselves be containers, and
  // scalar leaves inside either container kind end exactly at comma or close.
  for nested in [
    "{\"ignored\":[{\"a\":[]},{}],\"thread\":1}",
    "{\"ignored\":{\"a\":[{\"b\":{}}]},\"thread\":1}",
    "{\"ignored\":[[null,{\"a\":[true,false,-0.5e+2]}]],\"thread\":1}",
  ] {
    result = run(
      "jThreadExtendedInfo:" + nested, &machine, session: session, threadCount: 1)
    #expect(
      unescapeRSP(unpack(result.1) ?? "")
        == "{\"tid\":1,\"processor\":1,\"selected\":true,\"stop_cause\":\"trap\"}")
  }

  // The exact packet-bound maximum is 2,030 nested empty arrays: the shortest
  // member spelling reaches byte 4,096 exactly, so the fixed container stack
  // cannot be too small for any valid input.
  let maximumRequest =
    "jThreadExtendedInfo:{\"thread\":1,\"\":"
    + String(repeating: "[", count: 2_030) + String(repeating: "]", count: 2_030) + "}"
  #expect(maximumRequest.count == 4_096)
  result = run(maximumRequest, &machine, session: session, threadCount: 1)
  #expect(result.0 == .replied)
  #expect(
    unescapeRSP(unpack(result.1) ?? "")
      == "{\"tid\":1,\"processor\":1,\"selected\":true,\"stop_cause\":\"trap\"}")

  // One missing close is malformed even after ninety-five balanced levels;
  // the parser cannot accept a prefix merely because the thread member later
  // appears where the outer object would have continued.
  result = run(
    "jThreadExtendedInfo:{\"ignored\":"
      + String(repeating: "[", count: 96) + "null" + String(repeating: "]", count: 95)
      + ",\"thread\":1}",
    &machine, session: session, threadCount: 1)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
}

@Test
func threadExtendedInfoRejectsMalformedInputAndUnknownProcessorsExactly() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()

  for malformed in [
    "jThreadExtendedInfo:{",
    "jThreadExtendedInfo:{}",
    "jThreadExtendedInfo:{\"thread\":1,\"thread\":1}",
    "jThreadExtendedInfo:{\"thread\":1.0}",
    "jThreadExtendedInfo:{\"thread\":0}",
    "jThreadExtendedInfo:{\"thread\":-1}",
    "jThreadExtendedInfo:{\"thread\":18446744073709551616}",
    "jThreadExtendedInfo:{\"thread\":1}x",
    "jThreadExtendedInfo:{\"thread\":1",
    "jThreadExtendedInfo:{\"offsets\":{\"nested\":},\"thread\":1}",
    "jThreadExtendedInfo:{\"offsets\":[1,],\"thread\":1}",
    "jThreadExtendedInfo:{\"offsets\":[01],\"thread\":1}",
    "jThreadExtendedInfo:{\"offsets\":[truex],\"thread\":1}",
    "jThreadExtendedInfo:{\"offsets\":{\"nested\" 1},\"thread\":1}",
    "jThreadExtendedInfo:{\"offsets\":[null null],\"thread\":1}",
    "jThreadExtendedInfo:{\"offsets\":{\"unclosed\":[]},\"thread\":1",
    "jThreadExtendedInfo:{\"thread\":4097}",
  ] {
    let result = run(malformed, &machine, session: session, threadCount: 3)
    #expect(result.0 == .replied && unpack(result.1) == "E01")
  }

  // Raw string bytes must be real UTF-8 as well: overlong forms, surrogate
  // range scalars and truncated sequences are malformed JSON even when the
  // string belongs to an ignored extension key.
  for badUTF8 in [
    [UInt8(0xed), 0xa0, 0x80], [UInt8(0xc0), 0x80], [UInt8(0xe2), 0x82],
  ] {
    var bytes = Array("jThreadExtendedInfo:{\"offsets\":\"".utf8)
    bytes.append(contentsOf: badUTF8)
    bytes.append(contentsOf: Array("\",\"thread\":1}".utf8))
    let result = runBytes(bytes, &machine, session: session, threadCount: 3)
    #expect(result.0 == .replied && unpack(result.1) == "E01")
  }

  // A completely invalid processor list cannot make thread one valid.
  let invalidMachine = run(
    "jThreadExtendedInfo:{\"thread\":1}", &machine, session: session, threadCount: 0)
  #expect(invalidMachine.0 == .replied && unpack(invalidMachine.1) == "E01")

  // While the machine is running the packet is connection noise like every
  // other machine-evidence packet: acknowledged empty, never a partial read
  // of racing stop state.
  var running = RemoteStop()
  #expect(running.connect(true, true) { true })
  running.noteResumed()
  let runningResult = run(
    "jThreadExtendedInfo:{\"thread\":1}", &machine, session: running, threadCount: 3)
  #expect(runningResult.0 == .replied && unpack(runningResult.1) == "")
}

@Test
func threadsInfoWireCountMatchesTheEscapedEmissionExactly() {
  for count in [UInt64(1), 2, 9, 10, 99, 100] {
    guard let wire = debugThreadsInfoWireBytes(threadCount: count) else {
      #expect(Bool(false))
      continue
    }
    var bytes: [UInt8] = []
    walkDebugThreadsInfo(threadCount: count) { byte in
      if byte == 36 || byte == 35 || byte == 125 || byte == 42 {
        bytes.append(125)
        bytes.append(byte ^ 0x20)
      } else {
        bytes.append(byte)
      }
    }
    #expect(UInt64(bytes.count) == wire)
  }
  #expect(debugThreadsInfoWireBytes(threadCount: 0) == nil)
  #expect(debugThreadsInfoWireBytes(threadCount: 4_097) == nil)
  #expect(debugThreadsInfoWireBytes(threadCount: 4_096) == nil)
  #expect(debugThreadsInfoWireBytes(threadCount: 64) != nil)
}

@Test
func mustReplyEmptyProbeIsAnsweredWithoutMachineMutation() {
  var machine = Machine(registers: [0], memory: .init(repeating: 0, count: 16))
  let session = stoppedSession()
  var result = run("vMustReplyEmpty", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")
  #expect(!machine.continued && !machine.stepped)
  result = run("vMustReplyEmptyX", &machine, session: session)
  #expect(result.0 == .replied && unpack(result.1) == "")
}


@Test
func registerSaveRestoreFailuresCarryNegotiatedErrorDetail() {
  var machine = ThreadedMachine(cpus: 1)
  // Without negotiation a failed save or restore is the plain numeric error.
  #expect(machine.send("QRestoreRegisterState:9") == "E01")
  #expect(machine.send("QEnableErrorStrings") == "OK")
  #expect(machine.send("QRestoreRegisterState:9") == "E01;" + hexEncodedASCII("register restore failed"))

  // Exhausting the four fixed slots is the same stable save failure.
  #expect(machine.send("QSaveRegisterState") == "1")
  #expect(machine.send("QSaveRegisterState") == "2")
  #expect(machine.send("QSaveRegisterState") == "3")
  #expect(machine.send("QSaveRegisterState") == "4")
  #expect(machine.send("QSaveRegisterState") == "E01;" + hexEncodedASCII("register save failed"))

  // A successful restore consumes its slot, so saving succeeds again.
  #expect(machine.send("QRestoreRegisterState:1") == "OK")
  #expect(machine.send("QSaveRegisterState") == "5")
}


// §28.5 vFlashErase/vFlashWrite/vFlashDone evidence. The harness models one
// machine whose flash accessors record every operation; memory-map regions
// are composition facts supplied per case.
private final class FlashMachine {
  init() {}
  var eraseCalls: [(address: UInt64, length: UInt64)] = []
  var writeCalls: [(address: UInt64, byte: UInt8)] = []
  var eraseResult = true
  var writeResult = true
}

private func runFlash(
  _ bytes: [UInt8],
  session: RemoteStop,
  regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)],
  machine: FlashMachine,
  supplyAccessors: Bool = true
) -> (DebugPacketResult, [UInt8]) {
  var output: [UInt8] = []
  var session = session
  let erase: ((UInt64, UInt64) -> Bool)? = supplyAccessors ? { address, length in
    machine.eraseCalls.append((address, length))
    return machine.eraseResult
  } : nil
  let write: ((UInt64, UInt8) -> Bool)? = supplyAccessors ? { address, byte in
    machine.writeCalls.append((address, byte))
    return machine.writeResult
  } : nil
  let result = handleDebugPacket(
    &session, UInt64(bytes.count), { bytes[Int($0)] },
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
    eraseFlash: erase,
    writeFlashByte: write,
    send: { output.append($0) })
  return (result, output)
}

private func runFlash(
  _ text: String,
  session: RemoteStop,
  regions: [(start: UInt64, length: UInt64, type: DebugMemoryType)],
  machine: FlashMachine,
  supplyAccessors: Bool = true
) -> (DebugPacketResult, [UInt8]) {
  runFlash(
    packetBytes(text), session: session, regions: regions, machine: machine,
    supplyAccessors: supplyAccessors)
}

private let flashTestRegions: [(start: UInt64, length: UInt64, type: DebugMemoryType)] = [
  (start: 0x0000, length: 0x1000, type: .ram),
  (start: 0x8000_0000, length: 0x0001_0000, type: .flash),
  (start: 0x8001_0000, length: 0x0001_0000, type: .flash),
  (start: 0xc000_0000, length: 0x1000, type: .rom),
]

@Test
func flashCommandsAreUnsupportedWithoutBothCompositionAccessors() {
  let machine = FlashMachine()
  let session = stoppedSession()
  // No accessors: the whole feature is absent and every flash packet is the
  // protocol's unsupported empty reply, exactly like any unimplemented
  // packet, never an error that would imply the operation was understood.
  var result = runFlash(
    "vFlashErase:80000000,1000", session: session, regions: flashTestRegions,
    machine: machine, supplyAccessors: false)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = runFlash(
    "vFlashDone", session: session, regions: flashTestRegions,
    machine: machine, supplyAccessors: false)
  #expect(result.0 == .replied && unpack(result.1) == "")
  #expect(machine.eraseCalls.isEmpty && machine.writeCalls.isEmpty)
  // Unknown vFlash forms stay unsupported whether or not the feature exists.
  result = runFlash(
    "vFlashX", session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "")
  result = runFlash(
    "vFlash", session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "")
}

@Test
func flashDoneAnswersExactlyWhenTheFeatureExists() {
  let machine = FlashMachine()
  let session = stoppedSession()
  let result = runFlash(
    "vFlashDone", session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "OK")
  // Trailing bytes are not the exact packet.
  var trailing = runFlash(
    "vFlashDoneX", session: session, regions: flashTestRegions, machine: machine)
  #expect(trailing.0 == .replied && unpack(trailing.1) == "")
}

@Test
func flashEraseRunsOnlyInsideMapProvenFlash() {
  let machine = FlashMachine()
  let session = stoppedSession()
  // A whole valid flash range erases exactly once with the packet's exact
  // numbers, including across abutting flash regions, which are one
  // continuous flash extent to a block operation.
  var result = runFlash(
    "vFlashErase:80000000,20000", session: session, regions: flashTestRegions,
    machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "OK")
  #expect(machine.eraseCalls.count == 1)
  #expect(machine.eraseCalls[0].address == 0x8000_0000 && machine.eraseCalls[0].length == 0x2_0000)

  // A range running one byte past the contiguous flash end refuses the
  // whole operation before any block of the machine changes.
  machine.eraseCalls.removeAll()
  result = runFlash(
    "vFlashErase:8001f000,2000", session: session, regions: flashTestRegions,
    machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.eraseCalls.isEmpty)

  // A hole, rom and a zero length are not flash evidence either.
  result = runFlash(
    "vFlashErase:90000000,1000", session: session, regions: flashTestRegions,
    machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  result = runFlash(
    "vFlashErase:c0000000,100", session: session, regions: flashTestRegions,
    machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  result = runFlash(
    "vFlashErase:80000000,0", session: session, regions: flashTestRegions,
    machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.eraseCalls.isEmpty)

  // A wrapping range is malformed evidence, not a short erase.
  result = runFlash(
    "vFlashErase:fffffffffffffff0,20", session: session, regions: flashTestRegions,
    machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.eraseCalls.isEmpty)

  // Without a valid memory map no range is flash-proven at all.
  result = runFlash(
    "vFlashErase:80000000,1000", session: session, regions: [], machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.eraseCalls.isEmpty)
}

@Test
func flashEraseMalformedFieldsAndMachineFailureAreExactErrors() {
  let machine = FlashMachine()
  let session = stoppedSession()
  var result = runFlash(
    "vFlashErase:80000000", session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  result = runFlash(
    "vFlashErase:80000000,", session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  result = runFlash(
    "vFlashErase:8000000z,1000", session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  result = runFlash(
    "vFlashErase:80000000,1000,0", session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.eraseCalls.isEmpty)

  // The machine's own refusal is the operation's error, never a success.
  machine.eraseResult = false
  result = runFlash(
    "vFlashErase:80000000,1000", session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.eraseCalls.count == 1)
}

@Test
func flashWriteProgramsAscendingBytesInsideProvenFlash() {
  let machine = FlashMachine()
  let session = stoppedSession()
  // Two binary bytes program in ascending order through the composition
  // accessor. The binary payload is already unescaped by the packet reader.
  var payload = packetBytes("vFlashWrite:80000010:")
  payload.append(contentsOf: [0xde, 0xad])
  var result = runFlash(
    payload, session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "OK")
  #expect(machine.writeCalls.count == 2)
  #expect(machine.writeCalls[0].address == 0x8000_0010 && machine.writeCalls[0].byte == 0xde)
  #expect(machine.writeCalls[1].address == 0x8000_0011 && machine.writeCalls[1].byte == 0xad)

  // Zero bytes are the wire operation's successful no-access form and touch
  // nothing.
  machine.writeCalls.removeAll()
  result = runFlash(
    "vFlashWrite:80000010:", session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "OK")
  #expect(machine.writeCalls.isEmpty)

  // Bytes past the flash end refuse the whole write before one byte is
  // programmed.
  payload = packetBytes("vFlashWrite:8001fff0:")
  payload.append(contentsOf: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17])
  result = runFlash(
    payload, session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.writeCalls.isEmpty)

  // Ram is never flash-write evidence.
  payload = packetBytes("vFlashWrite:0:")
  payload.append(0xaa)
  result = runFlash(
    payload, session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.writeCalls.isEmpty)

  // A machine refusal after a written prefix is exact evidence: the prefix
  // is real flash state and the error must not pretend it away.
  machine.writeResult = false
  payload = packetBytes("vFlashWrite:80000020:")
  payload.append(contentsOf: [0x11, 0x22])
  result = runFlash(
    payload, session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.writeCalls.count == 2)

  // Malformed fields mutate nothing.
  machine.writeCalls.removeAll()
  machine.writeResult = true
  result = runFlash(
    "vFlashWrite:80000010", session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  result = runFlash(
    "vFlashWrite::aa", session: session, regions: flashTestRegions, machine: machine)
  #expect(result.0 == .replied && unpack(result.1) == "E01")
  #expect(machine.writeCalls.isEmpty)
}

@Test
func flashFailureDetailsCrossExactlyAfterErrorStringNegotiation() {
  // OB-206's two detail causes join the negotiated error-string vocabulary:
  // before negotiation the same failures are the plain numeric reply, after
  // it they carry the stable hex-encoded detail, and the not-flash refusal
  // reuses the memory-write vocabulary rather than inventing flash causes.
  let machine = FlashMachine()
  machine.eraseResult = false
  machine.writeResult = false
  var session = stoppedSession()

  func run(_ text: String) -> String? {
    let bytes = packetBytes(text)
    var output: [UInt8] = []
    _ = handleDebugPacket(
      &session, UInt64(bytes.count), { bytes[Int($0)] },
      registerBytes: 1,
      getRegisterByte: { _ in 0 },
      setRegisterByte: { _, _ in true },
      readMemory: { _ in nil },
      writeMemory: { _, _ in false },
      continueAll: { true },
      stepAll: { true },
      memoryMapRegionCount: UInt64(flashTestRegions.count),
      memoryMapRegion: { index in
        index < UInt64(flashTestRegions.count) ? flashTestRegions[Int(index)] : nil
      },
      eraseFlash: { address, length in
        machine.eraseCalls.append((address, length))
        return machine.eraseResult
      },
      writeFlashByte: { address, byte in
        machine.writeCalls.append((address, byte))
        return machine.writeResult
      },
      send: { output.append($0) })
    return unpack(output)
  }

  #expect(run("vFlashErase:80000000,1000") == "E01")
  #expect(run("QEnableErrorStrings") == "OK")
  #expect(run("vFlashErase:80000000,1000") == "E01;" + hexEncodedASCII("flash erase failed"))

  // A machine write refusal carries its own detail.
  var writeBytes = packetBytes("vFlashWrite:80000010:")
  writeBytes.append(0xaa)
  var writeOutput: [UInt8] = []
  _ = handleDebugPacket(
    &session, UInt64(writeBytes.count), { writeBytes[Int($0)] },
    registerBytes: 1,
    getRegisterByte: { _ in 0 },
    setRegisterByte: { _, _ in true },
    readMemory: { _ in nil },
    writeMemory: { _, _ in false },
    continueAll: { true },
    stepAll: { true },
    memoryMapRegionCount: UInt64(flashTestRegions.count),
    memoryMapRegion: { index in
      index < UInt64(flashTestRegions.count) ? flashTestRegions[Int(index)] : nil
    },
    eraseFlash: { _, _ in false },
    writeFlashByte: { _, _ in false },
    send: { writeOutput.append($0) })
  #expect(unpack(writeOutput) == "E01;" + hexEncodedASCII("flash write failed"))

  // A range the map does not prove flash is the memory-writability refusal,
  // exactly as the patch commands already report it.
  #expect(run("vFlashErase:0,100") == "E01;" + hexEncodedASCII("memory is not writable"))
}

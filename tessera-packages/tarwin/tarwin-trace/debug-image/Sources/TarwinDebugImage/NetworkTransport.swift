// §28.5 composition boundary between the polled TCP endpoint and the
// transport-independent debugger byte pump. The endpoint, byte pump, packet
// scratch and output scratch remain separate pinned composition values; these
// free functions wire them without capturing machine state or allocating.

/// Fixed packet scratch for one serial or network debug connection. The
/// remote protocol reader is itself bounded to 4,096 bytes, so the
/// composition never sizes or allocates a receive buffer per packet.
public struct DebugPacketScratch: ~Copyable {
  public static let capacity: UInt64 = 4096
  private var bytes = InlineArray<4096, UInt8>(repeating: 0)

  public init() {}

  mutating func save(_ index: UInt64, _ value: UInt8) {
    guard index < Self.capacity else { return }
    bytes[Int(index)] = value
  }

  func byte(_ index: UInt64) -> UInt8 {
    index < Self.capacity ? bytes[Int(index)] : 0
  }
}

/// Receive one Ethernet frame into the verified-debug byte pump. TCP connects
/// exactly through `DebugTransport.connect`, bytes feed the packet parser in
/// stream order, emitted packet bytes enter the endpoint's fixed output stream,
/// and a protocol detach starts the TCP close only after that output has been
/// queued. All machine operations remain caller-supplied composition facts.
/// The result is true exactly when a protocol interrupt byte arrived while the
/// debugger owned a running machine. Stopping that machine is deliberately not
/// done here: the polling processor's stop-board operation is architecture
/// composition, and the later all-CPU stop is published through
/// `machineStoppedDebugNetworkTransport`.
@discardableResult
public func receiveDebugNetworkTransportFrame(
  length: UInt64,
  byte: (UInt64) -> UInt8,
  now: UInt64,
  endpoint: inout DebugNetworkEndpoint,
  transport: inout DebugTransport,
  stream: inout DebugOutputBuffer,
  scratch: inout DebugPacketScratch,
  verifiedDebug: Bool,
  exclusiveTransport: Bool,
  stopAll: () -> Bool,
  resumeAll: () -> Void,
  registerBytes: UInt64,
  getRegisterByte: (UInt64) -> UInt8,
  setRegisterByte: (UInt64, UInt8) -> Bool,
  threadRegisterByte: ((UInt64, UInt64) -> UInt8?)? = nil,
  setThreadRegisterByte: ((UInt64, UInt64, UInt8) -> Bool)? = nil,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
  readMemory: (UInt64) -> UInt8?,
  writeMemory: (UInt64, UInt8) -> Bool,
  memoryTagGranuleBytes: UInt64 = 0,
  memoryTagMaximum: UInt8 = 0,
  isMemoryTagged: ((UInt64) -> Bool)? = nil,
  readMemoryTag: ((UInt64) -> UInt8?)? = nil,
  writeMemoryTag: ((UInt64, UInt8) -> Bool)? = nil,
  continueAll: () -> Bool,
  stepAll: () -> Bool,
  setBreakpoint: (DebugBreakpointType, UInt64, UInt64) -> Bool = { _, _, _ in false },
  clearBreakpoint: (DebugBreakpointType, UInt64, UInt64) -> Bool = { _, _, _ in false },
  hardwareWatchpointCount: UInt64? = nil,
  targetXmlBytes: UInt64 = 0,
  targetXmlByte: (UInt64) -> UInt8? = { _ in nil },
  targetArchitecture: DebugTargetArchitecture? = nil,
  threadCount: UInt64 = 1,
  currentThread: UInt64 = 1,
  selectThread: (UInt64) -> Bool = { $0 == 1 },
  registerSpan: (UInt64) -> (offset: UInt64, bytes: UInt64)? = { _ in nil },
  selectRunThread: (UInt64) -> Bool = { _ in true },
  textOffset: UInt64? = nil,
  dataOffset: UInt64? = nil,
  memoryMapRegionCount: UInt64 = 0,
  memoryMapRegion: (UInt64) -> (start: UInt64, length: UInt64, type: DebugMemoryType)? = {
    _ in nil
  },
  eraseFlash: ((UInt64, UInt64) -> Bool)? = nil,
  writeFlashByte: ((UInt64, UInt8) -> Bool)? = nil,
  emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
) -> Bool {
  var interruptRequested = false
  endpoint.receiveFrame(
    length: length, byte: byte, now: now, stream: &stream,
    connect: {
      transport.connect(
        verifiedDebug: verifiedDebug, exclusiveTransport: exclusiveTransport,
        reliableTransport: true, stopAll: stopAll)
    },
    disconnect: {
      transport.disconnect(resumeAll: resumeAll)
    },
    receiveByte: { input, output in
      let result = transport.receive(
        input,
        savePacketByte: { scratch.save($0, $1) },
        packetByte: { scratch.byte($0) },
        registerBytes: registerBytes,
        getRegisterByte: getRegisterByte,
        setRegisterByte: setRegisterByte,
        threadRegisterByte: threadRegisterByte,
        setThreadRegisterByte: setThreadRegisterByte,
        threadProgramCounter: threadProgramCounter,
        readMemory: readMemory,
        writeMemory: writeMemory,
        memoryTagGranuleBytes: memoryTagGranuleBytes,
        memoryTagMaximum: memoryTagMaximum,
        isMemoryTagged: isMemoryTagged,
        readMemoryTag: readMemoryTag,
        writeMemoryTag: writeMemoryTag,
        continueAll: continueAll,
        stepAll: stepAll,
        setBreakpoint: setBreakpoint,
        clearBreakpoint: clearBreakpoint,
        hardwareWatchpointCount: hardwareWatchpointCount,
        targetXmlBytes: targetXmlBytes,
        targetXmlByte: targetXmlByte,
        targetArchitecture: targetArchitecture,
        threadCount: threadCount,
        currentThread: currentThread,
        selectThread: selectThread,
        registerSpan: registerSpan,
        selectRunThread: selectRunThread,
        textOffset: textOffset,
        dataOffset: dataOffset,
        memoryMapRegionCount: memoryMapRegionCount,
        memoryMapRegion: memoryMapRegion,
        eraseFlash: eraseFlash,
        writeFlashByte: writeFlashByte,
        resumeAll: resumeAll,
        send: { output.write($0) })
      if case .some(.interrupted) = result { interruptRequested = true }
    },
    emitFrame: emitFrame)

  // A detach closes the byte pump inside `receive`. The TCP close is separate:
  // queued output, including detach's OK reply, must drain before the FIN.
  if !transport.connected, endpoint.connected {
    endpoint.close(now: now, stream: &stream, emitFrame: emitFrame)
  }
  return interruptRequested
}

/// Poll retransmission and asynchronously produced output. A TCP failure that
/// disconnects the transport also disconnects the byte pump exactly once.
public func pollDebugNetworkTransport(
  now: UInt64,
  endpoint: inout DebugNetworkEndpoint,
  transport: inout DebugTransport,
  stream: inout DebugOutputBuffer,
  resumeAll: () -> Void,
  emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
) {
  endpoint.poll(
    now: now, stream: &stream,
    disconnect: { transport.disconnect(resumeAll: resumeAll) },
    emitFrame: emitFrame)
}

/// Publish a synchronous all-CPU stop reply into the network stream and pump
/// retransmission/output state. `cause` is the architecture's exact stop
/// evidence when it has one; nil leaves the byte pump to its own interrupt
/// evidence. False means no running debugger session owned the event; no bytes
/// are published then.
public func machineStoppedDebugNetworkTransport(
  thread: UInt64,
  cause: DebugStopCause? = nil,
  now: UInt64,
  endpoint: inout DebugNetworkEndpoint,
  transport: inout DebugTransport,
  stream: inout DebugOutputBuffer,
  threadCount: UInt64 = 1,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
  resumeAll: () -> Void,
  emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
) -> Bool {
  let published = transport.machineStopped(
    thread: thread, cause: cause, threadCount: threadCount,
    threadProgramCounter: threadProgramCounter) { stream.write($0) }
  endpoint.poll(
    now: now, stream: &stream,
    disconnect: { transport.disconnect(resumeAll: resumeAll) },
    emitFrame: emitFrame)
  return published
}

/// Publish one synchronous debug trap through the canonical machine-control
/// trap composition and this network stream, then pump the endpoint's
/// retransmission/output state.
///
/// `closeout` is used only if the endpoint abandons the debugger stream while
/// output is pumped. It must be the machine-control disconnect closeout rather
/// than an unconditional board resume, so breakpoint restoration, active-step
/// deferral and terminal fail-closed state survive transport failure.
/// `hardwareTrapCause` and `clearHardware` forward the architecture backend's
/// exact hardware trap evidence and idempotent machine-wide withdrawal to the
/// canonical trap composition.
@discardableResult
public func machineTrapDebugNetworkTransport(
  cpu: UInt32,
  programCounter: UInt64,
  singleStep: Bool,
  trapRegisters: (UInt32) -> UInt8,
  now: UInt64,
  endpoint: inout DebugNetworkEndpoint,
  transport: inout DebugTransport,
  control: inout DebugMachineControl,
  board: borrowing DebugStopBoard,
  breakpoints: inout DebugBreakpointTable,
  readRegister: (UInt32, UInt64) -> UInt8,
  writeRegister: (UInt32, UInt64, UInt8) -> Bool,
  writeMemory: (UInt64, UInt8) -> Bool,
  restoreOwn: (UInt32, UInt8) -> Void,
  resumeWait: () -> Bool,
  closeout: () -> Void,
  stream: inout DebugOutputBuffer,
  emitFrame: (UInt64, (UInt64) -> UInt8) -> Void,
  hardwareTrapCause: (UInt32, UInt64) -> DebugStopCause? = { _, _ in nil },
  clearHardware: () -> Bool = { true }
) -> DebugMachineTrapOutcome {
  let outcome = debugMachineTrap(
    cpu: cpu, programCounter: programCounter, singleStep: singleStep,
    trapRegisters: trapRegisters,
    transport: &transport, control: &control,
    board: board, breakpoints: &breakpoints,
    readRegister: readRegister, writeRegister: writeRegister,
    writeMemory: writeMemory, restoreOwn: restoreOwn,
    resumeWait: resumeWait, send: { stream.write($0) },
    hardwareTrapCause: hardwareTrapCause, clearHardware: clearHardware)
  endpoint.poll(
    now: now, stream: &stream,
    disconnect: { transport.disconnect(resumeAll: closeout) },
    emitFrame: emitFrame)
  return outcome
}

/// Publish the synchronous all-CPU stop with the stopped thread's captured
/// expedited register evidence in the protocol reply. The accessors must
/// denote exactly the captured set of `thread`; otherwise the composition
/// uses the cause-only form above.
public func machineStoppedDebugNetworkTransport(
  thread: UInt64,
  cause: DebugStopCause? = nil,
  targetArchitecture: DebugTargetArchitecture,
  registerBytes: UInt64,
  getRegisterByte: (UInt64) -> UInt8,
  registerSpan: (UInt64) -> (offset: UInt64, bytes: UInt64)?,
  threadCount: UInt64 = 1,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
  now: UInt64,
  endpoint: inout DebugNetworkEndpoint,
  transport: inout DebugTransport,
  stream: inout DebugOutputBuffer,
  resumeAll: () -> Void,
  emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
) -> Bool {
  let published = transport.machineStopped(
    thread: thread, cause: cause,
    targetArchitecture: targetArchitecture,
    registerBytes: registerBytes,
    getRegisterByte: getRegisterByte,
    registerSpan: registerSpan,
    threadCount: threadCount,
    threadProgramCounter: threadProgramCounter) { stream.write($0) }
  endpoint.poll(
    now: now, stream: &stream,
    disconnect: { transport.disconnect(resumeAll: resumeAll) },
    emitFrame: emitFrame)
  return published
}

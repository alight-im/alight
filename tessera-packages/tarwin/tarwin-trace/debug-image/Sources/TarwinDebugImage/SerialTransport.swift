// §28.5 composition boundary between a polled 16550 serial line and the
// transport-independent debugger byte pump. Serial has no handshake: the
// first remote-protocol packet start or interrupt byte is the connection
// attempt, and `DebugTransport.connect` still decides whether this is a
// verified-debug exclusive transport and captures every CPU before the byte
// is interpreted. Output goes through fixed erasing storage so a byte pump
// never waits on the UART and a transmit failure cannot silently truncate a
// reply in the middle.

/// Drain at most `maximumBytes` of debugger output into the serial line's
/// transmitter. Bytes are erased only after the UART accepts them. The small
/// bound keeps one polling turn bounded; later polls drain the rest.
@discardableResult
public func drainDebugSerialOutput<Registers: DebugSerialRegisters>(
  line: PolledSerial16550<Registers>, output: inout DebugOutputBuffer,
  maximumBytes: UInt64 = 32
) -> UInt64 {
  var sent: UInt64 = 0
  while sent < maximumBytes, output.count != 0, line.sendNow(output.byte(0)) {
    output.dropFirst(1)
    sent += 1
  }
  return sent
}

/// Poll one serial debugger turn: drain pending output, receive at most one
/// input byte, and feed it to the remote-protocol byte pump in order.
///
/// While no session exists, bytes other than `$` and the protocol interrupt
/// byte are line noise and are ignored. `$` or the interrupt byte attempts
/// the connection; the byte is dropped when the image is not verified debug,
/// the transport is not exclusive, or the all-CPU stop fails. Once connected,
/// every byte is the byte pump's. The result is true exactly when an
/// interrupt byte arrived while the debugger owned a running machine. As in
/// the network composition, stopping that machine is the architecture polling
/// loop's stop-board operation, not this function's.
///
/// If fixed output storage overflows, the serial session is abandoned: the
/// machine is resumed through the transport's one closeout operation and the
/// partial reply is erased. A serial line has no reset frame with which a
/// half-written packet could be cancelled, so no truncated reply is emitted.
@discardableResult
public func pollDebugSerialTransport<Registers: DebugSerialRegisters>(
  line: PolledSerial16550<Registers>,
  transport: inout DebugTransport,
  output: inout DebugOutputBuffer,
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
  writeFlashByte: ((UInt64, UInt8) -> Bool)? = nil
) -> Bool {
  drainDebugSerialOutput(line: line, output: &output)
  guard let input = line.receive() else { return false }

  if !transport.connected {
    // RSP has no serial handshake. A packet start is unambiguous; the
    // interrupt byte is the other way a debugger first addresses a running
    // target. ACKs and every other byte mean nothing before a session.
    guard input == 36 || input == 3 else { return false }
    guard
      transport.connect(
        verifiedDebug: verifiedDebug, exclusiveTransport: exclusiveTransport,
        reliableTransport: false, stopAll: stopAll)
    else { return false }
  }

  var interruptRequested = false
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

  if output.overflowed {
    transport.disconnect(resumeAll: resumeAll)
    output.removeAll()
    return interruptRequested
  }
  drainDebugSerialOutput(line: line, output: &output)
  return interruptRequested
}

/// Publish a synchronous all-CPU stop reply into serial output storage and
/// drain what the transmitter can take. `cause` is the architecture's exact
/// stop evidence when it has one; nil leaves the byte pump to its own interrupt
/// evidence. False means no running debugger session owned the event; no bytes
/// are published then. Output overflow uses the same fail-closed session
/// abandonment as input-driven output.
@discardableResult
public func machineStoppedDebugSerialTransport<Registers: DebugSerialRegisters>(
  thread: UInt64,
  cause: DebugStopCause? = nil,
  line: PolledSerial16550<Registers>,
  transport: inout DebugTransport,
  output: inout DebugOutputBuffer,
  threadCount: UInt64 = 1,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
  resumeAll: () -> Void
) -> Bool {
  let published = transport.machineStopped(
    thread: thread, cause: cause, threadCount: threadCount,
    threadProgramCounter: threadProgramCounter) { output.write($0) }
  if output.overflowed {
    transport.disconnect(resumeAll: resumeAll)
    output.removeAll()
    return published
  }
  drainDebugSerialOutput(line: line, output: &output)
  return published
}

/// Publish one synchronous debug trap through the canonical machine-control
/// trap composition and this serial line's fixed output storage.
///
/// This is the serial transport's concrete half of `debugMachineTrap`: the
/// trap supplies machine evidence, the controller owns stopping processor,
/// breakpoint, step and closeout semantics, and this wrapper owns UART output
/// failure. If fixed output storage overflows while a stop packet is being
/// formed, the session is abandoned through `closeout`, the partial packet is
/// erased and no truncated reply is transmitted. `closeout` must be the
/// machine-control disconnect closeout (which may defer or fail closed), not
/// an unconditional board resume that bypasses breakpoint or step state.
/// `hardwareTrapCause` and `clearHardware` are the architecture backend's
/// trap classifier and machine-wide withdrawal; a composition that admits
/// hardware debugging passes the same backend operations to this trap path,
/// breakpoint insertion and disconnect closeout.
@discardableResult
public func machineTrapDebugSerialTransport<Registers: DebugSerialRegisters>(
  cpu: UInt32,
  programCounter: UInt64,
  singleStep: Bool,
  trapRegisters: (UInt32) -> UInt8,
  line: PolledSerial16550<Registers>,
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
  output: inout DebugOutputBuffer,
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
    resumeWait: resumeWait, send: { output.write($0) },
    hardwareTrapCause: hardwareTrapCause, clearHardware: clearHardware)
  if output.overflowed {
    transport.disconnect(resumeAll: closeout)
    output.removeAll()
    return outcome
  }
  drainDebugSerialOutput(line: line, output: &output)
  return outcome
}

/// Publish a synchronous all-CPU stop whose reply carries the stopped
/// thread's expedited frame-pointer, stack-pointer and program-counter
/// evidence. The register accessors must denote exactly the captured set of
/// `thread`; otherwise the composition uses the cause-only form above.
@discardableResult
public func machineStoppedDebugSerialTransport<Registers: DebugSerialRegisters>(
  thread: UInt64,
  cause: DebugStopCause? = nil,
  targetArchitecture: DebugTargetArchitecture,
  registerBytes: UInt64,
  getRegisterByte: (UInt64) -> UInt8,
  registerSpan: (UInt64) -> (offset: UInt64, bytes: UInt64)?,
  threadCount: UInt64 = 1,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
  line: PolledSerial16550<Registers>,
  transport: inout DebugTransport,
  output: inout DebugOutputBuffer,
  resumeAll: () -> Void
) -> Bool {
  let published = transport.machineStopped(
    thread: thread, cause: cause,
    targetArchitecture: targetArchitecture,
    registerBytes: registerBytes,
    getRegisterByte: getRegisterByte,
    registerSpan: registerSpan,
    threadCount: threadCount,
    threadProgramCounter: threadProgramCounter) { output.write($0) }
  if output.overflowed {
    transport.disconnect(resumeAll: resumeAll)
    output.removeAll()
    return published
  }
  drainDebugSerialOutput(line: line, output: &output)
  return published
}

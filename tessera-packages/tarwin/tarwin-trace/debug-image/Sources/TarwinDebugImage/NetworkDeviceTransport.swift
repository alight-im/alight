// §28.5 composition boundary between a polled network device and the TCP
// debugger transport. The device, endpoint, byte pump, frame scratch, packet
// scratch and output storage remain separate pinned values; one bounded poll
// wires them without allocation, interrupts or ownership of machine state.

/// The observable result of one bounded network-device debugger poll.
public enum DebugNetworkDevicePollResult: Equatable, Sendable {
  /// No complete Ethernet frame was waiting. Retransmission and asynchronous
  /// output were still polled.
  case empty
  /// One complete frame was received and did not request a machine stop.
  case receivedFrame
  /// One complete frame carried the remote-protocol interrupt byte while the
  /// debugger owned a running machine. The architecture polling loop owns the
  /// stop operation itself.
  case interruptRequested
  /// The device, its receive contract or one of its transmissions failed. The
  /// connection state, byte pump and output bytes were abandoned rather than
  /// left as a half-usable debugger stream.
  case failed
}

private func abandonDebugNetworkDeviceTransport(
  endpoint: inout DebugNetworkEndpoint,
  transport: inout DebugTransport,
  stream: inout DebugOutputBuffer,
  resumeAll: () -> Void
) {
  endpoint.discardConnection()
  transport.disconnect(resumeAll: resumeAll)
  stream.removeAll()
}

/// Receive at most one Ethernet frame from `device`, pass it through the TCP
/// endpoint and debugger byte pump, then poll retransmission and asynchronous
/// output. Input is handled before retransmission so an acknowledgement already
/// waiting in the ring cannot be answered by a spurious resend.
///
/// `receiveBuffer` is fixed composition scratch at least
/// `device.maximumFrameBytes` long. A device or transmit failure is terminal
/// for the current debugger stream: the endpoint is discarded without trying
/// to emit a reset, the byte pump is closed exactly through its normal
/// resume path and the fixed output storage is erased. Returning `.failed`
/// never means the whole machine has failed; the composition may keep polling
/// a replacement device or report the debug transport absent.
@discardableResult
public func pollDebugNetworkDeviceTransport<Device: PolledNetworkDevice & ~Copyable>(
  now: UInt64,
  device: inout Device,
  receiveBuffer: UnsafeMutableRawBufferPointer,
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
  writeFlashByte: ((UInt64, UInt8) -> Bool)? = nil
) -> DebugNetworkDevicePollResult {
  var transmissionFailed = false
  var interruptRequested = false
  var receivedFrame = false
  var failed = device.failed
  if !failed {
    switch device.receiveFrame(into: receiveBuffer) {
    case .empty:
      break
    case .failed:
      failed = true
    case .frame(let bytes):
      guard bytes <= UInt64(receiveBuffer.count) else {
        failed = true
        break
      }
      receivedFrame = true
      interruptRequested = receiveDebugNetworkTransportFrame(
        length: bytes,
        byte: { index in
          index < UInt64(receiveBuffer.count)
            ? receiveBuffer.load(fromByteOffset: Int(index), as: UInt8.self) : 0
        },
        now: now,
        endpoint: &endpoint,
        transport: &transport,
        stream: &stream,
        scratch: &scratch,
        verifiedDebug: verifiedDebug,
        exclusiveTransport: exclusiveTransport,
        stopAll: stopAll,
        resumeAll: resumeAll,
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
        emitFrame: { length, byte in
          if !device.transmitFrame(length: length, byte: byte) {
            transmissionFailed = true
          }
        })
    }
  }

  if !failed, !transmissionFailed, !device.failed {
    pollDebugNetworkTransport(
      now: now,
      endpoint: &endpoint,
      transport: &transport,
      stream: &stream,
      resumeAll: resumeAll,
      emitFrame: { length, byte in
        if !device.transmitFrame(length: length, byte: byte) {
          transmissionFailed = true
        }
      })
  }

  if failed || transmissionFailed || device.failed {
    abandonDebugNetworkDeviceTransport(
      endpoint: &endpoint, transport: &transport, stream: &stream, resumeAll: resumeAll)
    return .failed
  }
  if interruptRequested { return .interruptRequested }
  return receivedFrame ? .receivedFrame : .empty
}

/// Publish the synchronous all-CPU stop that follows a network interrupt,
/// continue, step or breakpoint through the same polled device. The Boolean
/// result is the byte pump's ownership answer exactly as in
/// `machineStoppedDebugNetworkTransport`. If the device cannot carry the stop
/// reply or its acknowledgement poll, the debugger stream is abandoned with
/// the same fail-closed teardown as a receive-side failure. `cause` is the
/// architecture's exact stop evidence when it has one.
@discardableResult
public func machineStoppedDebugNetworkDeviceTransport<Device: PolledNetworkDevice & ~Copyable>(
  thread: UInt64,
  cause: DebugStopCause? = nil,
  now: UInt64,
  device: inout Device,
  endpoint: inout DebugNetworkEndpoint,
  transport: inout DebugTransport,
  stream: inout DebugOutputBuffer,
  threadCount: UInt64 = 1,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
  resumeAll: () -> Void
) -> Bool {
  var transmissionFailed = false
  let published = machineStoppedDebugNetworkTransport(
    thread: thread,
    cause: cause,
    now: now,
    endpoint: &endpoint,
    transport: &transport,
    stream: &stream,
    threadCount: threadCount,
    threadProgramCounter: threadProgramCounter,
    resumeAll: resumeAll,
    emitFrame: { length, byte in
      if !device.transmitFrame(length: length, byte: byte) {
        transmissionFailed = true
      }
    })
  if transmissionFailed || device.failed {
    abandonDebugNetworkDeviceTransport(
      endpoint: &endpoint, transport: &transport, stream: &stream, resumeAll: resumeAll)
  }
  return published
}

/// Publish one synchronous debug trap through the canonical machine-control
/// trap composition, TCP endpoint and polled network device.
///
/// The outcome is exactly `debugMachineTrap`'s machine-control answer. Device
/// transmission failure does not change that machine answer, but it abandons
/// the debugger stream through the same fail-closed teardown as receive-side
/// failure; `closeout` must therefore be machine-control closeout rather than
/// an unconditional resume. `hardwareTrapCause` and `clearHardware` are the
/// architecture backend operations forwarded unchanged through the network
/// composition to `debugMachineTrap`.
@discardableResult
public func machineTrapDebugNetworkDeviceTransport<Device: PolledNetworkDevice & ~Copyable>(
  cpu: UInt32,
  programCounter: UInt64,
  singleStep: Bool,
  trapRegisters: (UInt32) -> UInt8,
  now: UInt64,
  device: inout Device,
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
  hardwareTrapCause: (UInt32, UInt64) -> DebugStopCause? = { _, _ in nil },
  clearHardware: () -> Bool = { true }
) -> DebugMachineTrapOutcome {
  var transmissionFailed = false
  let outcome = machineTrapDebugNetworkTransport(
    cpu: cpu, programCounter: programCounter, singleStep: singleStep,
    trapRegisters: trapRegisters,
    now: now, endpoint: &endpoint,
    transport: &transport, control: &control,
    board: board, breakpoints: &breakpoints,
    readRegister: readRegister, writeRegister: writeRegister,
    writeMemory: writeMemory, restoreOwn: restoreOwn,
    resumeWait: resumeWait, closeout: closeout,
    stream: &stream,
    emitFrame: { length, byte in
      if !device.transmitFrame(length: length, byte: byte) {
        transmissionFailed = true
      }
    },
    hardwareTrapCause: hardwareTrapCause, clearHardware: clearHardware)
  if transmissionFailed || device.failed {
    abandonDebugNetworkDeviceTransport(
      endpoint: &endpoint, transport: &transport, stream: &stream, resumeAll: closeout)
  }
  return outcome
}

/// Publish the synchronous all-CPU stop through a polled device with the
/// stopped thread's expedited register evidence in the reply. The accessors
/// must denote exactly that thread's captured register set.
@discardableResult
public func machineStoppedDebugNetworkDeviceTransport<Device: PolledNetworkDevice & ~Copyable>(
  thread: UInt64,
  cause: DebugStopCause? = nil,
  targetArchitecture: DebugTargetArchitecture,
  registerBytes: UInt64,
  getRegisterByte: (UInt64) -> UInt8,
  registerSpan: (UInt64) -> (offset: UInt64, bytes: UInt64)?,
  threadCount: UInt64 = 1,
  threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
  now: UInt64,
  device: inout Device,
  endpoint: inout DebugNetworkEndpoint,
  transport: inout DebugTransport,
  stream: inout DebugOutputBuffer,
  resumeAll: () -> Void
) -> Bool {
  var transmissionFailed = false
  let published = machineStoppedDebugNetworkTransport(
    thread: thread,
    cause: cause,
    targetArchitecture: targetArchitecture,
    registerBytes: registerBytes,
    getRegisterByte: getRegisterByte,
    registerSpan: registerSpan,
    threadCount: threadCount,
    threadProgramCounter: threadProgramCounter,
    now: now,
    endpoint: &endpoint,
    transport: &transport,
    stream: &stream,
    resumeAll: resumeAll,
    emitFrame: { length, byte in
      if !device.transmitFrame(length: length, byte: byte) {
        transmissionFailed = true
      }
    })
  if transmissionFailed || device.failed {
    abandonDebugNetworkDeviceTransport(
      endpoint: &endpoint, transport: &transport, stream: &stream, resumeAll: resumeAll)
  }
  return published
}

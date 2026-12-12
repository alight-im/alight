// §28.5 transport-independent debug-stub byte pump. The same framed RSP byte
// stream is carried by the composition's polled serial or network endpoint;
// this object owns the connection's parser and stop session while the endpoint
// and architecture own transport, scratch storage, registers and memory.
public struct DebugTransport: ~Copyable {
  public private(set) var reader = PacketReader()
  public private(set) var stop = RemoteStop()
  public private(set) var connected = false
  /// Whether the current connection has completed QStartNoAckMode
  /// negotiation. Checksum framing remains in force; only the protocol's
  /// positive and negative acknowledgement bytes are suppressed.
  public private(set) var noAcknowledge = false
  /// Whether the composition's transport makes retransmission-free ordered
  /// delivery proof enough for no-acknowledgement mode. TCP does; a serial
  /// line does not.
  private var reliableTransport = false
  /// A protocol interrupt byte received while the machine was running and
  /// whose synchronous all-CPU stop has not yet been published.
  private var interruptRequested = false

  public init() {}

  /// Accept an exclusive verified-debug transport connection. CPUs are frozen
  /// before the connection becomes visible to the byte pump; a partial stop is
  /// no connection at all.
  public mutating func connect(
    verifiedDebug: Bool, exclusiveTransport: Bool, reliableTransport: Bool = false,
    stopAll: () -> Bool
  ) -> Bool {
    if connected { return false }
    if !stop.connect(verifiedDebug, exclusiveTransport, stopAll) { return false }
    connected = true
    self.reliableTransport = reliableTransport
    noAcknowledge = false
    reader = PacketReader()
    return true
  }

  /// Close the transport. A machine left stopped only because of this debugger
  /// is resumed exactly once; repeated closes are inert.
  public mutating func disconnect(resumeAll: () -> Void) {
    if !connected { return }
    connected = false
    reliableTransport = false
    noAcknowledge = false
    interruptRequested = false
    stop.disconnect(resumeAll)
    reader = PacketReader()
  }

  /// Report the synchronous all-CPU stop that follows continue, step or a
  /// breakpoint. The stub publishes the protocol stop reply only after the
  /// session state proves that this event belongs to a machine the debugger
  /// had resumed; after it, stopped-machine packets are honored again. Pass
  /// the exact trap cause whenever the architecture knows it, with `thread`
  /// the processor that raised a breakpoint or watchpoint cause; later
  /// thread-stop answers attribute that cause only to its owner. Nil means
  /// the transport's own evidence: a stop requested by the protocol interrupt
  /// byte, or an otherwise unexplained trap.
  public mutating func machineStopped(
    thread: UInt64 = 0, cause: DebugStopCause? = nil,
    threadCount: UInt64 = 1,
    threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
    send: (UInt8) -> Void
  ) -> Bool {
    publishMachineStopped(
      thread: thread, cause: cause,
      includeExpeditedRegisters: false,
      targetArchitecture: nil, registerBytes: 0,
      getRegisterByte: { _ in 0 }, registerSpan: { _ in nil },
      threadCount: threadCount, threadProgramCounter: threadProgramCounter, send: send)
  }

  /// Report the synchronous stop with the stopped thread's captured register
  /// set available for the reply's expedited fields. The register byte and
  /// span accessors must denote exactly the captured set of `thread`, in the
  /// same layout the `g` and `p` packets use. A composition that cannot name
  /// that set uses the cause-only form rather than attributing another CPU's
  /// registers to the stop.
  public mutating func machineStopped(
    thread: UInt64 = 0,
    cause: DebugStopCause? = nil,
    targetArchitecture: DebugTargetArchitecture,
    registerBytes: UInt64,
    getRegisterByte: (UInt64) -> UInt8,
    registerSpan: (UInt64) -> (offset: UInt64, bytes: UInt64)?,
    threadCount: UInt64 = 1,
    threadProgramCounter: ((UInt64) -> UInt64?)? = nil,
    send: (UInt8) -> Void
  ) -> Bool {
    publishMachineStopped(
      thread: thread, cause: cause,
      includeExpeditedRegisters: true,
      targetArchitecture: targetArchitecture, registerBytes: registerBytes,
      getRegisterByte: getRegisterByte, registerSpan: registerSpan,
      threadCount: threadCount, threadProgramCounter: threadProgramCounter, send: send)
  }

  private mutating func publishMachineStopped(
    thread: UInt64,
    cause: DebugStopCause?,
    includeExpeditedRegisters: Bool,
    targetArchitecture: DebugTargetArchitecture?,
    registerBytes: UInt64,
    getRegisterByte: (UInt64) -> UInt8,
    registerSpan: (UInt64) -> (offset: UInt64, bytes: UInt64)?,
    threadCount: UInt64,
    threadProgramCounter: ((UInt64) -> UInt64?)?,
    send: (UInt8) -> Void
  ) -> Bool {
    let exactCause = cause ?? (interruptRequested ? DebugStopCause.interrupt : .trap)
    guard connected, stop.stopEvent(cause: exactCause, thread: thread) else { return false }
    interruptRequested = false
    replyStop(
      thread: thread, cause: exactCause,
      targetArchitecture: includeExpeditedRegisters ? targetArchitecture : nil,
      registerBytes: registerBytes,
      getRegisterByte: getRegisterByte, registerSpan: registerSpan,
      listThreads: stop.listThreadsInStopReply,
      threadCount: threadCount,
      threadProgramCounter: threadProgramCounter, send)
    return true
  }

  /// Consume one byte from the serial or network stream. The scratch callbacks
  /// must denote the same composition-owned 4,096-byte packet buffer for the
  /// whole connection; nothing is allocated or copied outside that buffer.
  /// Before no-acknowledgement negotiation a well-formed packet is
  /// acknowledged before dispatch and a malformed one is negatively
  /// acknowledged without touching machine state. After it, neither byte is
  /// emitted while checksum validation still gates dispatch. A detach closes
  /// the transport after its protocol reply has been emitted.
  public mutating func receive(
    _ byte: UInt8,
    savePacketByte: (UInt64, UInt8) -> Void,
    packetByte: (UInt64) -> UInt8,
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
    resumeAll: () -> Void,
    send: (UInt8) -> Void
  ) -> DebugPacketResult? {
    if !connected { return nil }
    // The interrupt byte, outside a packet, asks a running machine to stop.
    // It has no reply of its own: the stop reply follows `machineStopped`.
    if byte == 3 && reader.state == .idle {
      guard stop.running else { return nil }
      interruptRequested = true
      return .interrupted
    }
    switch reader.receive(byte, savePacketByte) {
    case .more, .ack:
      return nil
    case .reject:
      if !noAcknowledge { send(45) }  // '-'
      return nil
    case .packet:
      if !noAcknowledge { send(43) }  // '+'
      let result = handleDebugPacket(
        &stop, reader.length, packetByte,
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
        reliableTransport: reliableTransport,
        memoryMapRegionCount: memoryMapRegionCount,
        memoryMapRegion: memoryMapRegion,
        eraseFlash: eraseFlash,
        writeFlashByte: writeFlashByte,
        send: send)
      if case .startedNoAcknowledge = result { noAcknowledge = true }
      if case .interrupted = result { interruptRequested = true }
      if case .detached = result { disconnect(resumeAll: resumeAll) }
      return result
    }
  }
}

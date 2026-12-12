// Debug-image-only, polled GDB RSP. Packet input decodes the protocol's
// XOR-0x20 binary escape while validating the checksum over the transmitted
// bytes. Unknown commands receive an empty reply. The platform owns the
// bounded scratch page, verified debug boot state and exclusive transport.
public enum RxState { case idle, data, escape, checkHigh, checkLow }
public enum RxAction { case more, ack, reject, packet }
func nibble(_ b: UInt8) -> UInt64 {
  if b >= 48 && b <= 57 { return UInt64(b) - 48 }
  if b >= 97 && b <= 102 { return UInt64(b) - 87 }
  if b >= 65 && b <= 70 { return UInt64(b) - 55 }
  return 16
}
func digit(_ n: UInt64) -> UInt8 { return UInt8(n < 10 ? n + 48 : n + 87) }
public struct PacketReader {
  public internal(set) var state: RxState = .idle
  /// Decoded payload bytes in scratch, saturated at the fixed 4,096-byte
  /// capacity once an overlong packet has been encountered. `length` is
  /// packet evidence only when the closing checksum returns `.packet`.
  public internal(set) var length: UInt64 = 0
  public internal(set) var checksum: UInt64 = 0
  public internal(set) var high: UInt64 = 0
  /// Whether any decoded payload byte did not fit scratch. The wire frame is
  /// still consumed through its closing checksum so its rejection is exactly
  /// once and cannot desynchronise the byte stream.
  private var overflowed = false

  public init() {}

  public mutating func receive(_ b: UInt8, _ save: (UInt64, UInt8) -> Void) -> RxAction {
    if b == 36 && state != .escape {
      length = 0
      checksum = 0
      overflowed = false
      state = .data
      return .more
    }
    switch state {
    case .idle: return b == 43 ? .ack : .more
    case .data:
      if b == 35 {
        state = .checkHigh
        return .more
      }
      if b == 125 {  // '}' introduces one XOR-0x20 binary byte
        checksum = (checksum + UInt64(b)) & 255
        state = .escape
        return .more
      }
      checksum = (checksum + UInt64(b)) & 255
      if length >= 4096 {
        // Keep consuming the same wire packet. Rejecting here would make its
        // remaining payload bytes look like new protocol input and could even
        // manufacture a later packet out of the damage.
        overflowed = true
      } else {
        save(length, b)
        length += 1
      }

    case .escape:
      state = .data
      // The RSP checksum covers the two transmitted bytes, while packet
      // scratch receives the single decoded byte they represent.
      checksum = (checksum + UInt64(b)) & 255
      if length >= 4096 {
        overflowed = true
      } else {
        save(length, b ^ 0x20)
        length += 1
      }

    case .checkHigh:
      high = nibble(b)
      if high > 15 {
        state = .idle
        overflowed = false
        return .reject
      }
      state = .checkLow

    case .checkLow:
      state = .idle
      let low = nibble(b)
      let wellFormed = low < 16 && high * 16 + low == checksum
      let overlong = overflowed
      overflowed = false
      if wellFormed && !overlong { return .packet }
      return .reject
    }
    return .more
  }
}
public enum RemoteMachineState: UInt8, Sendable {
  case disconnected = 0
  case stopped = 1
  case running = 2
}

/// One saved register frame of a debugger session. The four slots are fixed
/// session memory because expression evaluation can need nested saves while
/// the kernel debugger cannot allocate. A frame is readable only after every
/// byte was captured; a partially read slot remains inactive evidence.
struct DebugRegisterSave {
  var active = false
  var id: UInt32 = 0
  var thread: UInt64 = 0
  var bytes: UInt64 = 0
  var frame: InlineArray<1024, UInt8> = InlineArray(repeating: 0)
}

public struct RemoteStop {
  public internal(set) var state: RemoteMachineState = .disconnected
  /// Why the machine is stopped. The initial synchronous debugger halt is a
  /// trap; every later halt is the exact cause the composition reported.
  public internal(set) var stopCause: DebugStopCause = .trap
  /// The processor that raised a breakpoint or watchpoint stop cause. Zero
  /// means no positive processor was named; on a one-processor target that
  /// is the shorthand for its only processor.
  var stopThread: UInt64 = 0
  /// The next thread a thread-list request names; zero when the list ended.
  var threadCursor: UInt64 = 0
  /// Whether LLDB has negotiated explicit `;thread:<id>;` register-packet
  /// suffixes. The negotiation is connection state and resets with it.
  var threadSuffixEnabled = false
  /// Whether LLDB asked stop replies to carry every live processor thread.
  var listThreadsInStopReply = false
  /// Whether this connection negotiated LLDB's optional hex-encoded error
  /// detail suffix. Plain numeric errors remain valid after negotiation;
  /// details are emitted only where the stub has a stable exact cause.
  var errorStringsEnabled = false
  /// Bounded outstanding `QSaveRegisterState` frames. Save identifiers are
  /// decimal, nonzero and monotonically issued for the connection; restoring
  /// one consumes it only after every byte of the target frame accepted the
  /// write, so a failed machine write never destroys the evidence needed to
  /// retry or diagnose the partial restore.
  var registerSaves: InlineArray<4, DebugRegisterSave> = InlineArray(
    repeating: DebugRegisterSave())
  var nextRegisterSaveID: UInt32 = 0
  public var stopped: Bool { state == .stopped }
  public var running: Bool { state == .running }

  public init() {}

  // Stop-all either captures every CPU or rolls back, before publishing any state.
  public mutating func connect(
    _ verifiedDebug: Bool, _ exclusiveTransport: Bool, _ stopAll: () -> Bool
  ) -> Bool {
    if state != .disconnected || !verifiedDebug || !exclusiveTransport { return false }
    if stopAll() {
      state = .stopped
      stopCause = .trap
      stopThread = 0
      threadSuffixEnabled = false
      listThreadsInStopReply = false
      errorStringsEnabled = false
      clearRegisterSaves()
      return true
    }
    return false
  }

  // A successful continue or step command makes the machine running until the
  // composition reports the later all-CPU stop event. While this state holds,
  // register, memory and breakpoint packet handlers must not touch the machine.
  mutating func noteResumed() {
    if state == .stopped { state = .running }
  }

  /// Record the synchronous all-CPU stop caused by a breakpoint, completion
  /// of a step or another debug halt. False means the machine was not running
  /// under this debugger session, so the event cannot belong to the protocol.
  mutating func stopEvent(cause: DebugStopCause = .trap, thread: UInt64 = 0) -> Bool {
    guard state == .running else { return false }
    state = .stopped
    stopCause = cause
    stopThread = thread
    return true
  }

  /// The processor a machine-wide `?` halt answer may name. Exact trap
  /// evidence chooses its owner when one is known; on a one-processor target
  /// an omitted owner is its only processor. No processor is invented for an
  /// unowned exact cause on a multiprocessor target, while generic or
  /// machine-wide stops keep the debugger's current processor.
  func stopReportThread(currentThread: UInt64, threadCount: UInt64) -> UInt64 {
    switch stopCause {
    case .interrupt, .trap:
      return currentThread
    default:
      if stopThread != 0 { return stopThread }
      return threadCount == 1 ? currentThread : 0
    }
  }

  /// Invalidate every saved frame at a connection boundary. The bytes need
  /// not be erased: inactive slots are unreachable through the protocol and
  /// a later save writes the whole frame before marking its slot active.
  mutating func clearRegisterSaves() {
    var index = 0
    while index < 4 {
      registerSaves[index].active = false
      index += 1
    }
    nextRegisterSaveID = 0
  }

  /// Capture one complete register frame and return its nonzero decimal
  /// save identifier. Nil means the frame is outside the protocol's bounded
  /// size, all fixed slots are occupied or a byte of machine evidence was
  /// inaccessible. In every refusal the session gains no active save.
  mutating func saveRegisters(
    thread: UInt64, byteCount: UInt64, readByte: (UInt64) -> UInt8?
  ) -> UInt32? {
    guard byteCount != 0, byteCount <= 1024 else { return nil }
    var freeIndex = 0
    var foundFree = false
    while freeIndex < 4 {
      if !registerSaves[freeIndex].active {
        foundFree = true
        break
      }
      freeIndex += 1
    }
    guard foundFree else { return nil }

    var id: UInt32 = 0
    var attempts = 0
    while attempts < 5 {
      let candidate = nextRegisterSaveID == UInt32.max ? 1 : nextRegisterSaveID + 1
      var collision = false
      var existing = 0
      while existing < 4 {
        if registerSaves[existing].active && registerSaves[existing].id == candidate {
          collision = true
        }
        existing += 1
      }
      nextRegisterSaveID = candidate
      if !collision {
        id = candidate
        break
      }
      attempts += 1
    }
    guard id != 0 else { return nil }

    var offset: UInt64 = 0
    while offset < byteCount {
      guard let byte = readByte(offset) else { return nil }
      registerSaves[freeIndex].frame[Int(offset)] = byte
      offset += 1
    }
    registerSaves[freeIndex].id = id
    registerSaves[freeIndex].thread = thread
    registerSaves[freeIndex].bytes = byteCount
    registerSaves[freeIndex].active = true
    return id
  }

  /// Restore and consume one saved frame owned by `thread`. A mismatched
  /// processor or unknown identifier changes nothing. A machine write
  /// failure also leaves the save active: bytes already written cannot be
  /// undone, but discarding the remaining evidence would make a partial
  /// machine mutation impossible to repair or even prove.
  mutating func restoreRegisters(
    id: UInt32, thread: UInt64, writeByte: (UInt64, UInt8) -> Bool
  ) -> Bool {
    var index = 0
    while index < 4 {
      if registerSaves[index].active && registerSaves[index].id == id {
        guard registerSaves[index].thread == thread else { return false }
        var offset: UInt64 = 0
        while offset < registerSaves[index].bytes {
          if !writeByte(offset, registerSaves[index].frame[Int(offset)]) { return false }
          offset += 1
        }
        registerSaves[index].active = false
        return true
      }
      index += 1
    }
    return false
  }

  /// The cause that may be reported for one processor. Breakpoint and
  /// watchpoint causes are processor-local evidence: processors merely frozen
  /// by the all-CPU stop are generic debug halts, while a protocol interrupt
  /// is a machine-wide request and remains signal 2 for every processor.
  func stopCause(for thread: UInt64, threadCount: UInt64) -> DebugStopCause {
    switch stopCause {
    case .interrupt, .trap:
      return stopCause
    default:
      if stopThread == 0 { return threadCount == 1 ? stopCause : .trap }
      return thread == stopThread ? stopCause : .trap
    }
  }

  public mutating func disconnect(_ resumeAll: () -> Void) {
    // Detach has one active-session resume operation whether the machine is
    // frozen or believed to be running. The latter can race a step that has
    // already halted but whose stop event has not reached the transport; the
    // composition's resume operation is therefore part of closeout and must
    // be harmless for CPUs that are already running. Repeated closes are inert.
    if state != .disconnected {
      resumeAll()
    }
    state = .disconnected
    stopCause = .trap
    stopThread = 0
    threadSuffixEnabled = false
    listThreadsInStopReply = false
    errorStringsEnabled = false
    clearRegisterSaves()
  }
}
public struct Reply {
  public internal(set) var sum: UInt64 = 0

  public init() {}

  public mutating func byte(_ b: UInt8, _ send: (UInt8) -> Void) {
    sum = (sum + UInt64(b)) & 255
    send(b)
  }
  public mutating func hex(_ b: UInt8, _ send: (UInt8) -> Void) {
    byte(digit(UInt64(b) >> 4), send)
    byte(digit(UInt64(b) & 15), send)
  }
  public func finish(_ send: (UInt8) -> Void) {
    send(35)
    send(digit(sum >> 4))
    send(digit(sum & 15))
  }
}

// getRegisterByte exposes only the captured architecture register set in GDB's
// target byte order. No write or arbitrary live-memory accessor exists here.
public func replyStopped(
  _ session: RemoteStop, _ n: UInt64, _ get: (UInt64) -> UInt8, _ registerBytes: UInt64,
  _ getRegisterByte: (UInt64) -> UInt8, _ send: (UInt8) -> Void
) -> Bool {
  if !session.stopped || n == 0 || n > 4096 { return false }
  var out = Reply()
  send(36)
  let cmd = get(0)
  if cmd == 63 && n == 1 {
    out.byte(83, send)
    out.byte(48, send)
    out.byte(53, send)
  } else if cmd == 103 && n == 1 {
    if registerBytes == 0 || registerBytes > 2048 {
      out.byte(69, send)
      out.byte(48, send)
      out.byte(49, send)
    } else {
      var index: UInt64 = 0
      while index < registerBytes {
        out.hex(getRegisterByte(index), send)
        index += 1
      }
    }
  } else if cmd == 68 && n == 1 {
    out.byte(79, send)
    out.byte(75, send)
  }
  out.finish(send)
  return cmd == 68 && n == 1
}

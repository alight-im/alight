/// One consistent semantic snapshot behind version-one LibTessera
/// `ThreadInfo`. The execution registry owns every field except the process
/// identifier, which the process lifecycle supplies from immutable launch
/// identity. Producing this value is therefore a projection of an already
/// consistent generationed snapshot, never a second sample of scheduler,
/// object or termination state.
public struct ThreadInformation: Equatable, Sendable {
  public let threadId: UInt64
  public let processId: UInt64
  public let state: ThreadExecutionVisibleState
  /// LibTessera `Qos`, whose version-one values are zero through five. The
  /// record uses the public wire width even though execution state stores
  /// the same class in one byte.
  public let qos: UInt32
  public let exitCode: Int64
  public let cpuTime: UInt64

  public init(
    threadId: UInt64,
    processId: UInt64,
    state: ThreadExecutionVisibleState,
    qos: UInt32,
    exitCode: Int64,
    cpuTime: UInt64
  ) {
    self.threadId = threadId
    self.processId = processId
    self.state = state
    self.qos = qos
    self.exitCode = exitCode
    self.cpuTime = cpuTime
  }

  /// Project one exact execution-registry snapshot using the immutable
  /// process identity of its owner. The snapshot's realtime reservation is
  /// deliberately not a separate field: version-one object information
  /// exposes only the resulting deadline QoS class, which the same execution
  /// edge keeps in `requestedQoS`.
  public init(snapshot: ThreadExecutionSnapshot, processId: UInt64) {
    self.init(
      threadId: snapshot.token.id,
      processId: processId,
      state: snapshot.visibleState,
      qos: UInt32(snapshot.requestedQoS),
      exitCode: snapshot.exitCode,
      cpuTime: snapshot.cpuTime)
  }
}

/// Canonical version-one object-information wire encoding for threads
/// (LibTessera §7.2). As with process and job information, this codec owns
/// byte order, field placement, enumeration validation and reserved-zero
/// validation only. It never samples execution state itself, so a wire
/// answer cannot disagree internally merely because serialization crossed a
/// scheduling or termination edge.
public enum ThreadInformationWire {
  /// Exact size of the version-one LibTessera `ThreadInfo` record.
  public static let byteCount = 48

  /// Write `information` as one canonical little-endian version-one record.
  /// Refusal happens before byte one is written when the caller-pinned output
  /// cannot hold the complete record or when the semantic snapshot carries a
  /// QoS value outside the closed version-one domain. The parser correctly
  /// rejects such a value as malformed; the writer must never manufacture it.
  @discardableResult
  public static func write(
    _ information: ThreadInformation,
    into output: UnsafeMutableRawBufferPointer
  ) -> ThreadInformationWireWriteOutcome {
    guard output.count >= byteCount else { return .outputTooSmall }
    guard information.qos <= 5 else { return .invalidQoS(information.qos) }
    storeUInt64(information.threadId, into: output, at: 0)
    storeUInt64(information.processId, into: output, at: 8)
    storeUInt32(UInt32(information.state.rawValue), into: output, at: 16)
    storeUInt32(information.qos, into: output, at: 20)
    storeUInt64(UInt64(bitPattern: information.exitCode), into: output, at: 24)
    storeUInt64(information.cpuTime, into: output, at: 32)
    storeUInt64(0, into: output, at: 40)
    return .written
  }

  /// Parse one complete version-one record. A short input, unknown public
  /// execution state, unknown QoS class or nonzero reserved space is malformed
  /// input, never a partially populated semantic snapshot. Inputs longer than
  /// one record are accepted for the same reason as the process and job
  /// codecs: object-information callers may pass a larger receiving buffer,
  /// while the first 48 bytes remain the complete version-one record.
  public static func parse(
    _ bytes: UnsafeRawBufferPointer
  ) -> ThreadInformationWireAssessment {
    guard bytes.count >= byteCount else { return .refused(.shortInput) }
    guard loadUInt64(bytes, at: 40) == 0 else { return .refused(.nonzeroReserved) }
    let stateValue = loadUInt32(bytes, at: 16)
    guard let state = ThreadExecutionVisibleState(rawValue: UInt8(stateValue)),
      UInt32(state.rawValue) == stateValue
    else { return .refused(.unknownState(stateValue)) }
    let qos = loadUInt32(bytes, at: 20)
    guard qos <= 5 else { return .refused(.unknownQoS(qos)) }
    return .valid(
      ThreadInformation(
        threadId: loadUInt64(bytes, at: 0),
        processId: loadUInt64(bytes, at: 8),
        state: state,
        qos: qos,
        exitCode: Int64(bitPattern: loadUInt64(bytes, at: 24)),
        cpuTime: loadUInt64(bytes, at: 32)))
  }

  private static func loadUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | UInt32(bytes[offset + 1]) << 8
      | UInt32(bytes[offset + 2]) << 16
      | UInt32(bytes[offset + 3]) << 24
  }

  private static func loadUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    UInt64(loadUInt32(bytes, at: offset))
      | UInt64(loadUInt32(bytes, at: offset + 4)) << 32
  }

  private static func storeUInt32(
    _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    output[offset] = UInt8(truncatingIfNeeded: value)
    output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func storeUInt64(
    _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    storeUInt32(UInt32(truncatingIfNeeded: value), into: output, at: offset)
    storeUInt32(UInt32(truncatingIfNeeded: value >> 32), into: output, at: offset + 4)
  }
}

public enum ThreadInformationWireWriteOutcome: Equatable, Sendable {
  case written
  case outputTooSmall
  case invalidQoS(UInt32)
}

public enum ThreadInformationWireIssue: Equatable, Sendable {
  case shortInput
  case unknownState(UInt32)
  case unknownQoS(UInt32)
  case nonzeroReserved
}

public enum ThreadInformationWireAssessment: Equatable, Sendable {
  case valid(ThreadInformation)
  case refused(ThreadInformationWireIssue)
}

public enum ThreadInformationPublicationOutcome: Equatable, Sendable {
  case written
  case unknownThread
  case outputTooSmall
  case invalidQoS(UInt32)
}

extension ProcessExecutionLifecycle {
  /// Write the exact generationed thread-information snapshot owned by this
  /// lifecycle. Token lookup, process identity projection and serialization
  /// are composed here so an object-information answer cannot accidentally
  /// combine a valid record from one generation with identity or bytes from
  /// another. Refusal mutates no output byte at the wire layer.
  public func writeThreadInformation(
    of token: ThreadExecutionToken,
    into output: UnsafeMutableRawBufferPointer
  ) -> ThreadInformationPublicationOutcome {
    guard let information = threadInformation(of: token) else { return .unknownThread }
    switch ThreadInformationWire.write(information, into: output) {
    case .written: return .written
    case .outputTooSmall: return .outputTooSmall
    case .invalidQoS(let qos): return .invalidQoS(qos)
    }
  }
}

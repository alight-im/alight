public enum TIRRuntimeFault {
  public static let forwardEdgeIntegrity: UInt32 = 12
  public static let returnAddressIntegrity: UInt32 = 13
  public static let stackProtector: UInt32 = 14
  public static let stackOverflowGuard: UInt32 = 21
  public static let tagCheck: UInt32 = 32
}

public enum SynchronousFaultKind: Equatable, Sendable {
  case unmappedPage
  case permission
  case alignment
  case undefinedInstruction
  case breakpoint
  case tirTrap(code: UInt16)
  case pointerAuthentication
  case controlFlow
  case forwardEdgeIntegrity
  case returnAddressIntegrity
  case stackProtector
  case stackOverflowGuard
  case tagCheck
  case shadowStack

  public var runtimeCode: UInt32? {
    switch self {
    case .tirTrap(let code): UInt32(code)
    case .forwardEdgeIntegrity: TIRRuntimeFault.forwardEdgeIntegrity
    case .returnAddressIntegrity: TIRRuntimeFault.returnAddressIntegrity
    case .stackProtector: TIRRuntimeFault.stackProtector
    case .stackOverflowGuard: TIRRuntimeFault.stackOverflowGuard
    case .tagCheck: TIRRuntimeFault.tagCheck
    case .shadowStack: TIRRuntimeFault.returnAddressIntegrity
    case .unmappedPage, .permission, .alignment, .undefinedInstruction, .breakpoint,
      .pointerAuthentication, .controlFlow: nil
    }
  }
}

/// The buffers belong to the thread's pinned trap frame and backtrace storage.
/// They remain valid for the synchronous routing walk and are copied by the
/// channel sender before that storage can be reused.
public struct ExceptionMessage {
  public let kind: SynchronousFaultKind
  public let runtimeCode: UInt32?
  public let faultingAddress: UInt64
  public let registers: UnsafeBufferPointer<UInt64>
  public let backtrace: UnsafeBufferPointer<UInt64>

  @unsafe public init?(
    kind: SynchronousFaultKind,
    faultingAddress: UInt64,
    registers: UnsafeBufferPointer<UInt64>,
    backtrace: UnsafeBufferPointer<UInt64>
  ) {
    guard !registers.isEmpty else { return nil }
    if case .tirTrap(let code) = kind, code == 0 { return nil }
    self.kind = kind
    runtimeCode = kind.runtimeCode
    self.faultingAddress = faultingAddress
    self.registers = registers
    self.backtrace = backtrace
  }
}

public enum ExceptionHandlerResult: Equatable, Sendable {
  case unavailable
  case resumeThread
  case terminateThread
}

public enum ExceptionResolution: Equatable, Sendable {
  case threadResumed(channel: UInt64)
  case threadTerminated(channel: UInt64)
  case processTerminated(recordCrashReport: Bool)
}

public enum ExceptionRouter {
  private static func attempt(
    _ channel: UInt64?,
    message: ExceptionMessage,
    deliver: (UInt64, ExceptionMessage) -> ExceptionHandlerResult
  ) -> ExceptionResolution? {
    guard let channel, channel != 0 else { return nil }
    switch deliver(channel, message) {
    case .unavailable: return nil
    case .resumeThread: return .threadResumed(channel: channel)
    case .terminateThread: return .threadTerminated(channel: channel)
    }
  }

  /// Ancestors are nearest-first: parent, grandparent and so on to the root job.
  /// A zero channel is absent. Delivery must not reenter the router.
  public static func route(
    _ message: ExceptionMessage,
    threadChannel: UInt64?,
    processChannel: UInt64?,
    ancestorJobChannels: UnsafeBufferPointer<UInt64>,
    systemCrashHandler: UInt64?,
    deliver: (UInt64, ExceptionMessage) -> ExceptionHandlerResult
  ) -> ExceptionResolution {
    if let result = attempt(threadChannel, message: message, deliver: deliver) { return result }
    if let result = attempt(processChannel, message: message, deliver: deliver) { return result }
    for index in ancestorJobChannels.indices {
      if let result = attempt(ancestorJobChannels[index], message: message, deliver: deliver) {
        return result
      }
    }
    if let result = attempt(systemCrashHandler, message: message, deliver: deliver) { return result }
    return .processTerminated(recordCrashReport: true)
  }

  /// Route with ancestor job lanes streamed directly from the job table. This
  /// is the kernel hot path because it never copies a variable-depth ancestry
  /// into scratch storage and never passes the pinned-message delivery closure
  /// through another caller-supplied non-escaping closure. The job walk still
  /// stops at the first lane that handles the fault.
  static func routeThroughJobTable(
    _ message: ExceptionMessage,
    threadChannel: UInt64?,
    processChannel: UInt64?,
    jobTable: borrowing JobTable,
    owningJob: UInt64,
    systemCrashHandler: UInt64?,
    deliver: (UInt64, ExceptionMessage) -> ExceptionHandlerResult
  ) -> ExceptionResolution {
    if let result = attempt(threadChannel, message: message, deliver: deliver) { return result }
    if let result = attempt(processChannel, message: message, deliver: deliver) { return result }
    var handled: ExceptionResolution?
    _ = jobTable.forEachExceptionChannel(of: owningJob) { channel in
      guard handled == nil else { return false }
      if let result = attempt(channel, message: message, deliver: deliver) {
        handled = result
        return false
      }
      return true
    }
    if let handled { return handled }
    if let result = attempt(systemCrashHandler, message: message, deliver: deliver) { return result }
    return .processTerminated(recordCrashReport: true)
  }
}

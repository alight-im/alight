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
  case tirTrap(code: UInt32)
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
    case .tirTrap(let code): code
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
    func attempt(_ channel: UInt64?) -> ExceptionResolution? {
      guard let channel, channel != 0 else { return nil }
      switch deliver(channel, message) {
      case .unavailable: return nil
      case .resumeThread: return .threadResumed(channel: channel)
      case .terminateThread: return .threadTerminated(channel: channel)
      }
    }
    if let result = attempt(threadChannel) { return result }
    if let result = attempt(processChannel) { return result }
    for index in ancestorJobChannels.indices {
      if let result = attempt(ancestorJobChannels[index]) { return result }
    }
    if let result = attempt(systemCrashHandler) { return result }
    return .processTerminated(recordCrashReport: true)
  }

  /// Collect the owning job's chain from the job table and route through it.
  /// `ancestorScratch` only provides pinned storage for the synchronous walk;
  /// it is not delivered to a handler and does not retain message state. If it
  /// cannot hold the full chain, routing fails closed as an unhandled
  /// exception rather than skipping a nearer job handler through truncation.
  public static func route(
    _ message: ExceptionMessage,
    threadChannel: UInt64?,
    processChannel: UInt64?,
    job: UInt64,
    in jobs: borrowing JobTable,
    ancestorScratch: UnsafeMutableBufferPointer<UInt64>,
    systemCrashHandler: UInt64?,
    deliver: (UInt64, ExceptionMessage) -> ExceptionHandlerResult
  ) -> ExceptionResolution {
    guard let count = jobs.exceptionChannelChain(of: job, into: ancestorScratch) else {
      return .processTerminated(recordCrashReport: true)
    }
    let ancestors = UnsafeBufferPointer(rebasing: ancestorScratch[..<count])
    return route(
      message, threadChannel: threadChannel, processChannel: processChannel,
      ancestorJobChannels: ancestors, systemCrashHandler: systemCrashHandler,
      deliver: deliver)
  }
}

public enum ProcessTerminationReason: UInt8, Equatable, Sendable {
  case lastThreadExited
  case processExit
  case killedWithManage
  case jetsam
}

public struct ProcessResourceSummary: Equatable, Sendable {
  public let handlesToClose: UInt32
  public let memoryBytesToRelease: UInt64
  public let observersToNotify: UInt32
  public let job: UInt64

  public init?(handlesToClose: UInt32, memoryBytesToRelease: UInt64, observersToNotify: UInt32, job: UInt64) {
    guard job != 0 else { return nil }
    self.handlesToClose = handlesToClose
    self.memoryBytesToRelease = memoryBytesToRelease
    self.observersToNotify = observersToNotify
    self.job = job
  }
}

public struct ProcessTerminationEffects: Equatable, Sendable {
  public let reason: ProcessTerminationReason
  public let handlesClosed: UInt32
  public let memoryBytesReleased: UInt64
  public let observersTerminated: UInt32
  public let jobAccountingUpdatedFor: UInt64

  public init(reason: ProcessTerminationReason, resources: ProcessResourceSummary) {
    self.reason = reason
    handlesClosed = resources.handlesToClose
    memoryBytesReleased = resources.memoryBytesToRelease
    observersTerminated = resources.observersToNotify
    jobAccountingUpdatedFor = resources.job
  }
}

/// Once-only termination state for one live process. Authorization and the
/// mechanism that closes objects are outside this value; the contract does
/// not produce partial effects, repeat TERMINATED, or allow kill without the
/// Manage right.
public enum ThreadExitResult: Equatable, Sendable {
  case invalid
  case stillLive
  case terminated(ProcessTerminationEffects)
}

public struct ProcessTerminationContract: Equatable, Sendable {
  public let process: UInt64
  private var liveThreads: UInt32
  private var effects: ProcessTerminationEffects?

  public init?(process: UInt64, initialThreads: UInt32) {
    guard process != 0, initialThreads != 0 else { return nil }
    self.process = process
    liveThreads = initialThreads
  }

  public var isTerminated: Bool { effects != nil }
  public var termination: ProcessTerminationEffects? { effects }

  private mutating func finish(
    _ reason: ProcessTerminationReason, resources: ProcessResourceSummary
  ) -> ProcessTerminationEffects? {
    guard effects == nil else { return nil }
    let value = ProcessTerminationEffects(reason: reason, resources: resources)
    effects = value
    liveThreads = 0
    return value
  }

  public mutating func threadCreated() -> Bool {
    guard effects == nil, liveThreads != .max else { return false }
    liveThreads += 1
    return true
  }

  /// The last exiting thread terminates the process. An earlier exit is
  /// successful but produces no termination effects.
  @discardableResult
  public mutating func threadExited(resources: ProcessResourceSummary) -> ThreadExitResult {
    guard effects == nil, liveThreads != 0 else { return .invalid }
    liveThreads -= 1
    if liveThreads != 0 { return .stillLive }
    guard let value = finish(.lastThreadExited, resources: resources) else { return .invalid }
    return .terminated(value)
  }

  public mutating func exit(resources: ProcessResourceSummary) -> ProcessTerminationEffects? {
    finish(.processExit, resources: resources)
  }

  public mutating func kill(authorizedWithManage: Bool, resources: ProcessResourceSummary) -> ProcessTerminationEffects? {
    guard authorizedWithManage else { return nil }
    return finish(.killedWithManage, resources: resources)
  }

  public mutating func jetsam(resources: ProcessResourceSummary) -> ProcessTerminationEffects? {
    finish(.jetsam, resources: resources)
  }
}

import TarwinCallKernel
import TarwinObject

/// Scheduler and I/O projection of a process standing. These are exactly the
/// fields those consumers use; memory pressure and frozen-memory state are
/// applied by the registry before publication.
public struct LifecycleProcessPolicy: Equatable, Sendable {
  public let ioRank: UInt8
  public let cpuShare: UInt32
  public let maxQos: UInt8
  public let frozen: Bool

  public init(ioRank: UInt8, cpuShare: UInt32, maxQos: UInt8, frozen: Bool) {
    self.ioRank = ioRank
    self.cpuShare = cpuShare
    self.maxQos = maxQos
    self.frozen = frozen
  }

  public init(standing: ProcessStanding) {
    self.init(
      ioRank: standing.ioRank, cpuShare: standing.cpuShare, maxQos: standing.maxQos,
      frozen: standing.gate == .frozen)
  }
}


/// A process created by the task space and admitted to lifecycle composition.
/// The pointer remains the task space's pinned storage; the generationed token
/// is lifecycle's authority for teardown and policy publication.
@unsafe
public struct LifecycleCreatedProcess {
  public let process: UnsafeMutablePointer<ProcessCallState>
  public let token: LifecycleProcessToken
}

@unsafe
public enum LifecycleProcessCreation {
  case created(LifecycleCreatedProcess)
  /// The job's width or accounting refused creation, or the task space had no
  /// process object. Composition discarded the prepared image before returning
  /// this case, so image ownership does not leak across the refused edge.
  case taskSpaceRefused
  /// The task-space object existed, but fixed lifecycle or pressure storage
  /// refused it. Composition terminates the unpublished object before
  /// returning this case, so its creation edge remains exactly once.
  case lifecycleRefused(LifecycleAdmissionFailure)
}

public enum LifecycleTerminationDisposition: Equatable, Sendable {
  /// Lifecycle owned the generation and performed pressure retirement plus
  /// queued exactly-once memory release itself.
  case lifecycleHandled
  /// No lifecycle generation owned the pointer (a process refused at the
  /// admission edge); its prepared image was queued for release here.
  case unadmittedImageReleased
  /// No lifecycle generation owned the pointer and there was no prepared
  /// image to release.
  case unowned
}

public protocol LifecyclePolicyConsumer {
  @_semantics("tarwin.context.any")
  mutating func apply(_ policy: LifecycleProcessPolicy, process: UInt64)
  @_semantics("tarwin.context.any")
  mutating func remove(process: UInt64)
}

extension TaskLifecycleRegistry {
  /// Apply the current task-space standing after a kick, then publish the
  /// scheduler/I/O projection if that standing changed it.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func synchronizeStanding<Consumer: LifecyclePolicyConsumer>(
    of process: UnsafeMutablePointer<ProcessCallState>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, consumer: inout Consumer
  ) -> LifecycleStandingApplication? {
    guard let application = unsafe synchronizeStanding(of: process, tasks: tasks) else { return nil }
    if application.schedulingOrIOChanged || application.previous == nil {
      consumer.apply(LifecycleProcessPolicy(standing: application.current), process: application.process)
    }
    return application
  }

  /// Drain queued standing synchronizations and publish their scheduler/I/O
  /// projections. Publication happens only after the memory-pressure band and
  /// frozen-memory mark were accepted for the same standing, so consumers
  /// never run ahead of the memory state their policy implies.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func drainStandingKicks<Consumer: LifecyclePolicyConsumer>(
    tasks: UnsafeMutablePointer<KernelTaskSpace>, maximum: Int, consumer: inout Consumer
  ) -> LifecycleStandingDrain {
    var result = LifecycleStandingDrain()
    while result.popped < maximum {
      guard let kick = unsafe takeStandingKick() else { break }
      result.popped += 1
      guard let standing = unsafe tasks.pointee.standing(of: kick.process) else {
        result.missing += 1
        continue
      }
      guard let application = unsafe applyStanding(standing, of: kick.token) else {
        result.missing += 1
        continue
      }
      result.applied += 1
      if application.schedulingOrIOChanged || application.previous == nil {
        consumer.apply(
          LifecycleProcessPolicy(standing: application.current), process: application.process)
      }
    }
    result.remaining = hasStandingKicks()
    return result
  }

  /// Create a task-space process and atomically carry it across the lifecycle
  /// admission edge before it can be observed. If lifecycle admission refuses
  /// the object, the edge terminates the still-unpublished process through the
  /// task space. The machine's termination callback then uses
  /// `terminatedReleasingUnadmittedImage`; because lifecycle never owned that
  /// object, the fallback releases its prepared image exactly once.
  @_semantics("tarwin.context.sleepable")
  public mutating func createProcess<M: ProcessLaunchMachine>(
    tasks: UnsafeMutablePointer<KernelTaskSpace>, in job: UnsafePointer<ObjectHeader>,
    image: ProcessImage, initialMemoryFootprint: UInt64 = 0, machine: M
  ) -> LifecycleProcessCreation {
    guard let process = unsafe tasks.pointee.createProcess(
      in: job, threads: image.storage.threads, cells: image.storage.cells, salt: image.salt,
      initialMap: image.map, executableEntitlements: image.executableEntitlements,
      machine: machine)
    else {
      machine.discardProcess(image)
      return unsafe .taskSpaceRefused
    }
    switch unsafe admitCreated(
      process: process, tasks: tasks, initialMemoryFootprint: initialMemoryFootprint)
    {
    case .success(let token):
      return unsafe .created(LifecycleCreatedProcess(process: process, token: token))
    case .failure(let failure):
      _ = unsafe tasks.pointee.terminate(
        process, cause: TaskExit(.killed, code: 0), machine: machine)
      return unsafe .lifecycleRefused(failure)
    }
  }

  /// Termination edge for `CallMachine.terminated(process:)`. An admitted
  /// process is torn down by lifecycle; a process that never crossed admission
  /// has no pressure membership or lifecycle memory-release bit, so this edge
  /// queues its prepared address space directly. `KernelTaskSpace.settle` calls
  /// the machine once for a process, which is the ownership proof that makes
  /// either branch — never both — release the image.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func terminatedReleasingUnadmittedImage(
    process: UnsafeMutablePointer<ProcessCallState>
  ) -> LifecycleTerminationDisposition {
    if unsafe terminated(process: process) { return .lifecycleHandled }
    guard let map = unsafe process.pointee.initialMap else { return .unowned }
    return unsafe memory.pointee.releaseAddressSpace(map) ? .unadmittedImageReleased : .unowned
  }

  /// The consumer form of the termination edge: remove scheduler/I/O policy
  /// only for the generation lifecycle actually owned. Unadmitted creation
  /// edge processes have no policy projection to remove.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func terminatedReleasingUnadmittedImage<Consumer: LifecyclePolicyConsumer>(
    process: UnsafeMutablePointer<ProcessCallState>, consumer: inout Consumer
  ) -> LifecycleTerminationDisposition {
    guard let token = unsafe token(ofProcess: process) else {
      guard let map = unsafe process.pointee.initialMap else { return .unowned }
      return unsafe memory.pointee.releaseAddressSpace(map) ? .unadmittedImageReleased : .unowned
    }
    gate.lock()
    let live = isLive(token)
    let koid = live ? unsafe records[token.slot].koid : 0
    gate.unlock()
    if live, terminated(token) {
      consumer.remove(process: koid)
      return .lifecycleHandled
    }
    guard let map = unsafe process.pointee.initialMap else { return .unowned }
    return unsafe memory.pointee.releaseAddressSpace(map) ? .unadmittedImageReleased : .unowned
  }

  /// Apply memory state first, then publish the scheduler/I/O projection. A
  /// retired process publishes nothing: a stale kick must not resurrect
  /// policy for a koid generation that no longer exists.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func applyStanding<Consumer: LifecyclePolicyConsumer>(
    _ standing: ProcessStanding, of token: LifecycleProcessToken, consumer: inout Consumer
  ) -> LifecycleStandingApplication? {
    guard let application = applyStanding(standing, of: token) else { return nil }
    if application.schedulingOrIOChanged || application.previous == nil {
      consumer.apply(LifecycleProcessPolicy(standing: application.current), process: application.process)
    }
    return application
  }

  /// Remove scheduler/I/O policy only after lifecycle teardown accepts this
  /// generation. Duplicate termination cannot remove a future occupant's
  /// policy.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func terminated<Consumer: LifecyclePolicyConsumer>(
    _ token: LifecycleProcessToken, consumer: inout Consumer
  ) -> Bool {
    gate.lock()
    let live = isLive(token)
    let process = live ? unsafe records[token.slot].koid : 0
    gate.unlock()
    guard live, terminated(token) else { return false }
    consumer.remove(process: process)
    return true
  }

  /// The process-pointer form used at `CallMachine.terminated(process:)`.
  /// Policy removal is generation-checked by the registry teardown itself;
  /// a repeated callback cannot remove a future process's projection.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func terminated<Consumer: LifecyclePolicyConsumer>(
    process: UnsafeMutablePointer<ProcessCallState>, consumer: inout Consumer
  ) -> Bool {
    guard let token = unsafe token(ofProcess: process) else { return false }
    return terminated(token, consumer: &consumer)
  }
}

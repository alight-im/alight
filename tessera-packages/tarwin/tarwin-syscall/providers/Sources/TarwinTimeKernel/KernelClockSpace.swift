import TarwinCallKernel
import TarwinKernelCalls
import TarwinSync
import TarwinTime

extension LockClass {
  /// `KernelClockState.lock`: the kernel's clocks and their time page. A
  /// leaf of the call kernel's order (classes 16 to 31); the machine's
  /// `clocksChanged` runs under it.
  public static var callClocks: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(27) }
  }
}

/// What the time calls need from the kernel beyond the call context
/// (Tarwin §17.1): the counter the clocks are computed from, the scheduler's
/// account of the running thread, and the timers' replanning.
public protocol TimeCallMachine: TaskUsageMachine {
  /// The counter the time page's parameters are over, as the calling CPU
  /// reads it now.
  @_semantics("tarwin.context.any")
  func clockCounter() -> UInt64
  /// Nanoseconds the calling thread has run (`ThreadCpu`).
  @_semantics("tarwin.context.any")
  func cpuTimeOfCurrentThread() -> UInt64
  /// UTC changed, or the clocks stopped or resumed, and the time page
  /// already shows it. Runs with the clock lock held, on the CPU that made
  /// the change: timers on UTC deadlines are replanned here, before any
  /// other change to the clocks.
  @_semantics("tarwin.context.any")
  func clocksChanged(_ clocks: SystemClocks, counter: UInt64)
}

/// The clocks' mutable state, in pinned kernel storage. Everything is under
/// `lock`.
public struct KernelClockState: ~Copyable {
  let lock = KernelSpinLock(class: .callClocks)
  var published: PublishedClocks
  // What `Time.realtimeDetails` reports of the last setting of UTC.
  var trusted = false
  var lastSet: UInt64 = 0
  var errorBound: UInt64 = 0

  @_semantics("tarwin.context.any")
  init(published: consuming PublishedClocks) { self.published = published }
}

/// The kernel's clocks (Tarwin §17.1) joined to the call kernel: the one
/// writer of the time page every process maps read-only (§10.4), the kernel
/// side of `Time.read`, `Time.resolution` and `Time.realtimeDetails`, and
/// the only path by which UTC is set, the `Clock` resource's (§9.4).
///
/// A read takes no lock: it reads the time page as a process does, and falls
/// back to the clock lock only while an update is being published. Every
/// operation is O(1) and none allocates.
@safe
public struct KernelClockSpace: @unchecked Sendable {
  private let state: UnsafeMutablePointer<KernelClockState>
  private let reader: TimePageReader
  /// The time page, for mapping read-only into every process.
  public let page: UnsafeRawBufferPointer
  /// The period of the counter in nanoseconds, rounded up: the resolution of
  /// every clock, since all five are computed from it.
  public let resolution: UInt64

  /// Start the clocks at `counter` ticks of a counter of `frequency` hertz.
  /// `utc` is the boot-time reading of a real-time clock, if the machine has
  /// one; UTC is unset without it until the time service steps it.
  /// `clockResource` and `powerResource` are the koids of the registered
  /// `Clock` and `Power` resources, the only authorities for changes.
  // Invariant: The caller's promise: `state` is uninitialized pinned storage
  // for one `KernelClockState` and `freshPage` a fresh pinned page, both this
  // space's alone and outliving every copy of it and every mapping of the
  // page. `PublishedClocks` validates the page before anything is written.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    state: UnsafeMutablePointer<KernelClockState>, freshPage: UnsafeMutableRawBufferPointer,
    frequency: UInt64, counter: UInt64, utc: UInt64? = nil, clockResource: UInt64,
    powerResource: UInt64
  ) {
    guard let clock = SystemClocks(frequency: frequency, counter: counter, utc: utc),
      let published = unsafe PublishedClocks(
        freshPage: freshPage, clock: clock, clockResource: clockResource,
        powerResource: powerResource),
      let reader = unsafe TimePageReader(page: UnsafeRawBufferPointer(freshPage))
    else { return nil }
    unsafe state.initialize(to: KernelClockState(published: published))
    unsafe self.state = state
    self.reader = reader
    unsafe page = UnsafeRawBufferPointer(freshPage)
    let period = 1_000_000_000 / frequency
    resolution = period * frequency == 1_000_000_000 ? period : period + 1
  }

  /// The clocks now, or nil while the system is suspending or once the
  /// page's sequence is exhausted.
  // Invariant: `state` is the pinned storage the initializer was promised.
  @_semantics("tarwin.context.any")
  public func read<M: TimeCallMachine>(machine: M) -> SystemTime? {
    if let time = reader.read(counter: { machine.clockCounter() }) { return time }
    let state = unsafe self.state
    return machine.critical {
      unsafe state.pointee.lock.lock()
      let time = unsafe state.pointee.published.snapshot?.read(counter: machine.clockCounter())
      unsafe state.pointee.lock.unlock()
      return time
    }
  }

  /// What `Time.realtimeDetails` answers, or nil while UTC is unset.
  // Invariant: As for `read`.
  @_semantics("tarwin.context.any")
  public func details<M: TimeCallMachine>(machine: M) -> RealtimeDetailsState? {
    let state = unsafe self.state
    return machine.critical {
      unsafe state.pointee.lock.lock()
      var answer: RealtimeDetailsState? = nil
      if let now = unsafe state.pointee.published.snapshot?.read(counter: machine.clockCounter()),
        let utc = now.utc
      {
        answer = unsafe RealtimeDetailsState(
          monotonicOffset: Int64(truncatingIfNeeded: utc &- now.monotonic),
          synchronised: state.pointee.trusted, lastSet: state.pointee.lastSet,
          errorBound: state.pointee.errorBound)
      }
      unsafe state.pointee.lock.unlock()
      return answer
    }
  }

  /// One change to the clocks, authorized by the koid of the resource the
  /// caller proved: `Clock` for UTC, `Power` for suspend and resume. False
  /// when the resource is not that one or the clocks cannot take the change;
  /// nothing changed then. The page shows the change before the machine's
  /// `clocksChanged` runs.
  // Invariant: As for `read`.
  @_semantics("tarwin.context.any")
  public func update<M: TimeCallMachine>(
    _ change: ClockUpdate, authorizedBy resource: UInt64, trusted: Bool = false,
    errorBound: UInt64 = 0, machine: M
  ) -> Bool {
    let state = unsafe self.state
    return machine.critical {
      unsafe state.pointee.lock.lock()
      let counter = machine.clockCounter()
      var monotonic: UInt64 = 0
      let done = unsafe state.pointee.published.update(
        change, counter: counter, authorizedBy: resource
      ) { clocks, counter in
        monotonic = clocks.read(counter: counter)?.monotonic ?? 0
        machine.clocksChanged(clocks, counter: counter)
      }
      if done {
        switch change {
        case .stepUTC, .slewUTC:
          unsafe state.pointee.trusted = trusted
          unsafe state.pointee.errorBound = errorBound
          unsafe state.pointee.lastSet = monotonic
        case .leap, .suspend, .resume: break
        }
      }
      unsafe state.pointee.lock.unlock()
      return done
    }
  }
}

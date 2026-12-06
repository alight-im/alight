import TarwinSched

/// Pinned, private kernel memory holding one thread's saved state of one
/// lazy unit.
public struct LazyVectorArea: Equatable, Sendable {
  public let address: UInt64
  public let count: Int

  @_semantics("tarwin.context.any")
  public init(address: UInt64, count: Int) {
    self.address = address
    self.count = count
  }
}

/// Where a kernel keeps its threads' lazy unit state. The composition owns
/// the memory: it gives a thread an area before it reports the thread's
/// first-use trap to the scheduler (the trap comes from user code, so it
/// can allocate), keeps the area where it is until the thread leaves the
/// scheduler for good, and answers by the thread's identity without scanning,
/// since a switch asks.
public protocol LazyVectorStorage {
  /// The area of `unit` already assigned to `thread`, or nil when the thread
  /// has none. Looking one up is the context-switch path: it may not
  /// allocate, because the switch itself cannot fail or wait for memory.
  @_semantics("tarwin.context.any")
  mutating func area(of unit: ExtendedVectorUnit, thread: UInt64) -> LazyVectorArea?

  /// The area of `unit` for `thread` at the thread's first-use trap,
  /// assigning pinned memory when this unit has none yet. The trap is taken
  /// from user code, so this is the one place the composition may do that
  /// bounded work; nil refuses the unit.
  @_semantics("tarwin.context.any")
  mutating func prepareArea(of unit: ExtendedVectorUnit, thread: UInt64) -> LazyVectorArea?

  /// Release every area assigned to a thread that has left the scheduler for
  /// good, answering the units whose storage was released. Called exactly
  /// once for a thread koid. Migration is not teardown and releases nothing.
  @_semantics("tarwin.context.any")
  mutating func release(thread: UInt64) -> UInt8
}

extension LazyVectorStorage {
  /// Compositions that preassign every thread area need no work in the
  /// first-use path. Fixed-pool storage overrides this hook so context
  /// switches remain lookups while first use can take memory from the pool.
  @_semantics("tarwin.context.any")
  public mutating func prepareArea(
    of unit: ExtendedVectorUnit, thread: UInt64
  ) -> LazyVectorArea? {
    area(of: unit, thread: thread)
  }
}

/// One architecture's lazy units, as the four calls the scheduler makes
/// (`SchedulerMachine.saveExtendedVectors` and the three beside it). The
/// mask is the scheduler's; a port keeps none per thread.
public protocol LazyVectorPort {
  @_semantics("tarwin.context.any")
  mutating func save(thread: UInt64, mask: UInt8)
  @_semantics("tarwin.context.any")
  mutating func restore(thread: UInt64, mask: UInt8)
  @_semantics("tarwin.context.any")
  mutating func enable(_ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8) -> Bool
  /// Release the thread's lazy-unit storage after permanent scheduler
  /// removal. Register access for the thread is already gone or superseded;
  /// this hook is memory teardown only and cannot fail.
  @_semantics("tarwin.context.any")
  mutating func release(thread: UInt64)
}

/// A scheduler machine with lazy units: every call goes to the machine
/// inside except the three about lazy units, which go to the port. A
/// kernel wraps its architecture's machine in this once per CPU.
public struct LazyVectorMachine<Machine: SchedulerMachine & ~Copyable, Port: LazyVectorPort>: SchedulerMachine, ~Copyable {
  public var machine: Machine
  public var port: Port

  @_semantics("tarwin.context.any")
  public init(machine: consuming Machine, port: Port) {
    self.machine = machine
    self.port = port
  }

  @_semantics("tarwin.context.any")
  public mutating func save(thread: UInt64) { machine.save(thread: thread) }

  @_semantics("tarwin.context.any")
  public mutating func restore(thread: UInt64) { machine.restore(thread: thread) }

  @_semantics("tarwin.context.any")
  public mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {
    machine.saveUserFPForKernel(thread: thread, depth: depth)
  }

  @_semantics("tarwin.context.any")
  public mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {
    machine.restoreUserFPForKernel(thread: thread, depth: depth)
  }

  @_semantics("tarwin.context.any")
  public mutating func enterIdle() { machine.enterIdle() }

  @_semantics("tarwin.context.any")
  public mutating func enterIdle(state: Int?) { machine.enterIdle(state: state) }

  @_semantics("tarwin.context.any")
  public mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.endCPUAccounting(executing: executing, charging: charging)
  }

  @_semantics("tarwin.context.any")
  public mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.beginCPUAccounting(executing: executing, charging: charging)
  }

  @_semantics("tarwin.context.any")
  public mutating func schedulerEvent(_ event: SchedulerEvent) { machine.schedulerEvent(event) }

  @_semantics("tarwin.context.any")
  public mutating func schedulerMeasure(_ measure: SchedulerMeasure) {
    machine.schedulerMeasure(measure)
  }

  @_semantics("tarwin.context.any")
  public mutating func settleEnergy() { machine.settleEnergy() }

  @_semantics("tarwin.context.any")
  public mutating func frequencyChanged() { machine.frequencyChanged() }

  @_semantics("tarwin.context.any")
  public mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    machine.frequencyWriteAccepted(cpu: cpu, hz: hz)
  }

  @_semantics("tarwin.context.any")
  public mutating func saveExtendedVectors(thread: UInt64, mask: UInt8) {
    port.save(thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func restoreExtendedVectors(thread: UInt64, mask: UInt8) {
    port.restore(thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func enableExtendedVector(
    _ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8
  ) -> Bool {
    port.enable(unit, thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func releaseExtendedVectors(thread: UInt64) {
    port.release(thread: thread)
  }
}

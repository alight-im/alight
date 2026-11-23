import KCore

// The debug registers of a CPU: instruction breakpoints, data watchpoints
// and single-step. User debugging takes them as the breakpoint exception
// of section 18.4, delivered per section 11.4; a debug image's kernel
// debugger (section 28.5) takes those of kernel code. The registers are
// the CPU's own: the kernel loads them on each CPU, and switches a
// thread's with the thread.

/// Whose code a breakpoint, watchpoint or single-step applies to.
public struct HostedDebugScope: OptionSet, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let user = HostedDebugScope(rawValue: 1)
  public static let kernel = HostedDebugScope(rawValue: 2)

  init(_ origin: HostedExceptionOrigin) { self = origin == .user ? .user : .kernel }
}

/// An instruction breakpoint: execution reaching `address` stops before
/// the instruction there runs.
public struct HostedBreakpoint: Equatable, Sendable {
  public var address: UInt64
  public var scope: HostedDebugScope
  public init(address: UInt64, scope: HostedDebugScope) {
    self.address = address
    self.scope = scope
  }
}

/// Which accesses a watchpoint stops.
public enum HostedWatchKind: UInt8, Equatable, Sendable {
  case read = 0
  case write = 1
  case access = 2
}

/// A data watchpoint over `byteCount` bytes at `address`: 1, 2, 4 or 8
/// bytes at an address aligned to that many, as the hardware's are.
public struct HostedWatchpoint: Equatable, Sendable {
  public var address: UInt64
  public var byteCount: Int
  public var kind: HostedWatchKind
  public var scope: HostedDebugScope
  public init(address: UInt64, byteCount: Int, kind: HostedWatchKind, scope: HostedDebugScope) {
    self.address = address
    self.byteCount = byteCount
    self.kind = kind
    self.scope = scope
  }

  var isValid: Bool {
    (byteCount == 1 || byteCount == 2 || byteCount == 4 || byteCount == 8)
      && address & UInt64(byteCount - 1) == 0 && address <= UInt64.max - UInt64(byteCount - 1)
  }
}

/// What stopped execution.
public enum HostedDebugEvent: Equatable, Sendable {
  /// The instruction at `address` has breakpoint register `index` on it
  /// and has not run.
  case breakpoint(index: Int, address: UInt64)
  /// The access at `address` touches watchpoint register `index` and has
  /// not happened.
  case watchpoint(index: Int, address: UInt64, write: Bool)
  /// One instruction ran since single-step was armed; `address` is the
  /// next.
  case step(address: UInt64)

  public var cause: HostedExceptionCause { .breakpoint }
}

/// Where a debug event went.
public enum HostedDebugDisposition: Equatable, Sendable {
  /// User code stopped: the exception path delivered it as a debug fault
  /// (section 11.4).
  case userFault
  /// Kernel code stopped and the kernel debugger ran.
  case debugger
  /// Kernel code stopped with no kernel debugger to take it.
  case kernelPanic
}

/// The kernel debugger's entry. It runs on the CPU that stopped, with
/// ordinary interrupts masked, and may edit the frame.
public typealias HostedDebugHandler = @Sendable (inout HostedTrapFrame, HostedDebugEvent) -> Void

/// A CPU's debug registers as one value: what the kernel saves and loads
/// with a thread being debugged.
public struct HostedDebugRegisters: Equatable, Sendable {
  var breakpoints: [HostedBreakpoint?]
  var watchpoints: [HostedWatchpoint?]
  /// Whose instructions single-step counts; empty when it is off.
  public internal(set) var singleStep: HostedDebugScope = []
  /// One instruction ran since single-step was armed.
  var stepPending = false
  /// Whether any breakpoint is set, and any watchpoint, so that a CPU
  /// with none checks nothing.
  var breaking = false
  var watching = false

  /// Registers with nothing set.
  public init() {
    breakpoints = Array(repeating: nil, count: HostedMachine.breakpointRegisterCount)
    watchpoints = Array(repeating: nil, count: HostedMachine.watchpointRegisterCount)
  }

  public func breakpoint(_ index: Int) -> HostedBreakpoint? {
    breakpoints.indices.contains(index) ? breakpoints[index] : nil
  }

  public func watchpoint(_ index: Int) -> HostedWatchpoint? {
    watchpoints.indices.contains(index) ? watchpoints[index] : nil
  }

  /// Sets or, with nil, clears breakpoint register `index`. False for a
  /// register the CPU does not have or a breakpoint for nobody's code.
  @discardableResult
  public mutating func setBreakpoint(_ index: Int, _ breakpoint: HostedBreakpoint?) -> Bool {
    guard breakpoints.indices.contains(index) else { return false }
    if let breakpoint, breakpoint.scope.isEmpty { return false }
    breakpoints[index] = breakpoint
    breaking = breakpoints.contains { $0 != nil }
    return true
  }

  /// Sets or, with nil, clears watchpoint register `index`. False for a
  /// register the CPU does not have, a size or alignment the hardware
  /// cannot watch, or a watchpoint for nobody's code.
  @discardableResult
  public mutating func setWatchpoint(_ index: Int, _ watchpoint: HostedWatchpoint?) -> Bool {
    guard watchpoints.indices.contains(index) else { return false }
    if let watchpoint, !watchpoint.isValid || watchpoint.scope.isEmpty { return false }
    watchpoints[index] = watchpoint
    watching = watchpoints.contains { $0 != nil }
    return true
  }

  /// Arms single-step for that code, so that the instruction after the
  /// next one stops; an empty scope turns it off.
  public mutating func setSingleStep(_ scope: HostedDebugScope) {
    singleStep = scope
    stepPending = false
  }

  mutating func fetch(_ address: UInt64, _ scope: HostedDebugScope) -> HostedDebugEvent? {
    let stepping = !singleStep.isDisjoint(with: scope)
    if stepping, stepPending { return .step(address: address) }
    if breaking {
      for index in breakpoints.indices {
        if let breakpoint = breakpoints[index], breakpoint.address == address,
          !breakpoint.scope.isDisjoint(with: scope)
        {
          return .breakpoint(index: index, address: address)
        }
      }
    }
    if stepping { stepPending = true }
    return nil
  }

  func access(
    _ address: UInt64, _ byteCount: Int, _ write: Bool, _ scope: HostedDebugScope
  ) -> HostedDebugEvent? {
    guard watching, byteCount > 0 else { return nil }
    let last = address &+ UInt64(byteCount - 1)
    guard last >= address else { return nil }
    for index in watchpoints.indices {
      guard let watchpoint = watchpoints[index], !watchpoint.scope.isDisjoint(with: scope),
        watchpoint.kind == .access || (watchpoint.kind == .write) == write,
        address <= watchpoint.address + UInt64(watchpoint.byteCount - 1), last >= watchpoint.address
      else { continue }
      return .watchpoint(index: index, address: address, write: write)
    }
    return nil
  }
}

/// The machine's kernel debugger entry.
final class HostedDebugState: @unchecked Sendable {
  let lock = HostMonitor()
  var handler: HostedDebugHandler?
}

extension HostedMachine {
  /// How many breakpoint and watchpoint registers each CPU has.
  public static var breakpointRegisterCount: Int { 6 }
  public static var watchpointRegisterCount: Int { 4 }

  // MARK: Registers of the calling CPU

  /// The calling CPU's debug registers; nil when the caller executes for
  /// no CPU. A CPU comes online with nothing set.
  public var debugRegisters: HostedDebugRegisters? { current()?.debug }

  /// Loads the calling CPU's debug registers, as a thread switch does.
  /// False when the caller executes for no CPU.
  @discardableResult
  public func installDebugRegisters(_ registers: HostedDebugRegisters) -> Bool {
    guard let cpu = current() else { return false }
    cpu.debug = registers
    return true
  }

  /// Sets or clears one breakpoint register of the calling CPU.
  @discardableResult
  public func setBreakpoint(_ index: Int, _ breakpoint: HostedBreakpoint?) -> Bool {
    current()?.debug.setBreakpoint(index, breakpoint) ?? false
  }

  /// Sets or clears one watchpoint register of the calling CPU.
  @discardableResult
  public func setWatchpoint(_ index: Int, _ watchpoint: HostedWatchpoint?) -> Bool {
    current()?.debug.setWatchpoint(index, watchpoint) ?? false
  }

  /// Arms or, with an empty scope, turns off single-step on the calling
  /// CPU.
  @discardableResult
  public func setSingleStep(_ scope: HostedDebugScope) -> Bool {
    guard let cpu = current() else { return false }
    cpu.debug.setSingleStep(scope)
    return true
  }

  // MARK: Execution

  /// An instruction of `origin` about to run at `address` on the calling
  /// CPU. An event means it did not run: a pending single-step first,
  /// then a breakpoint on it. With neither, the instruction runs, and
  /// while single-step is armed for that code the next one stops.
  public func debugFetch(at address: UInt64, origin: HostedExceptionOrigin) -> HostedDebugEvent? {
    guard let cpu = current() else { return nil }
    if !cpu.debug.breaking, cpu.debug.singleStep.isEmpty { return nil }
    return cpu.debug.fetch(address, HostedDebugScope(origin))
  }

  /// A load or store of `byteCount` bytes at `address` about to happen on
  /// the calling CPU; an event means a watchpoint covers part of it and
  /// the access did not happen.
  public func debugAccess(
    at address: UInt64, byteCount: Int, write: Bool, origin: HostedExceptionOrigin
  ) -> HostedDebugEvent? {
    guard let cpu = current() else { return nil }
    return cpu.debug.access(address, byteCount, write, HostedDebugScope(origin))
  }

  // MARK: Taking an event

  /// Installs the kernel debugger's entry (section 28.5); a release
  /// image installs none.
  public func setDebugHandler(_ handler: HostedDebugHandler?) {
    debugger.lock.withLock { debugger.handler = handler }
  }

  /// Takes a debug event on the calling CPU. From user code it is the
  /// breakpoint exception, delivered as a debug fault. From kernel code
  /// it enters the kernel debugger with ordinary interrupts masked; with
  /// none installed it is the kernel fault any other is. Nil when the
  /// caller executes for no CPU.
  @discardableResult
  public func takeDebugEvent(
    _ event: HostedDebugEvent, frame: inout HostedTrapFrame
  ) -> HostedDebugDisposition? {
    guard current() != nil else { return nil }
    if frame.origin == .kernel, let handler = debugger.lock.withLock({ debugger.handler }) {
      let saved = maskInterrupts()
      frame.interruptsMasked = saved != 0
      handler(&frame, event)
      restoreInterrupts(saved)
      return .debugger
    }
    switch takeException(&frame, cause: event.cause) {
    case .userFault: return .userFault
    case nil: return nil
    default: return .kernelPanic
    }
  }
}

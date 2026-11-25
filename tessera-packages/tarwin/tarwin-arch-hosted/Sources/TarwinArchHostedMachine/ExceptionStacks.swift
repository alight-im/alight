import CHostedStack
import KCore

// Section 8.3: "Interrupts and exceptions run on per-CPU stacks of the same
// size" as a thread's kernel stack. A machine given exception stacks
// (`installExceptionStacks`) does that: the interrupt handler and the
// exception handler run on the stack of the CPU that took the interrupt or
// the exception, not on the stack of whatever it interrupted, and a handler
// entered while the CPU is already on that stack nests on it.
//
// A per-CPU stack is overwritten by the CPU's next first-level entry, so
// nothing on it may sleep or switch threads; the hardware ports leave it
// for that work (decisions AA-046, AX-049 and AR-053) and so does this one.
// A handler asks for thread work (`requestThreadWork`); when the outermost
// entry of the CPU returns to user code or to kernel code that had
// interrupts unmasked, the thread-work function runs on the interrupted
// thread's own stack with interrupts masked, and that is where a
// reschedule, a system call or a fault that sleeps happens.
// `switchContext(to:)` is refused on the exception stack.

/// The thread-work function: it runs on the interrupted thread's own
/// kernel stack with ordinary interrupts masked, takes the request
/// (`takeThreadWork`) and may sleep or switch threads. The frame is the
/// interrupted context when an exception was left, nil for an interrupt.
public typealias HostedThreadWorkHandler =
  @Sendable (UnsafeMutablePointer<HostedTrapFrame>?) -> Void

/// A CPU's exception stack and what is on it; touched only by the thread
/// executing for the CPU, except `stack` and `shadow`, which are written
/// under the CPU's monitor while it is offline.
struct HostedCPUExceptionStackState {
  var stack: HostedKernelStack?
  var shadow: HostedShadowStack?
  /// Handlers running on the stack, nested ones included.
  var depth = 0
  /// The thread-work request.
  var threadWork = false
  var entries: UInt64 = 0
  var threadWorkRuns: UInt64 = 0
  var refusedSwitches: UInt64 = 0
}

extension HostedMachine {
  /// Whether this host can move a thread onto another stack at all.
  public static var exceptionStacksSupported: Bool { hosted_stack_switch_supported() != 0 }

  /// Gives every CPU an exception stack of `bytes` (rounded up to whole
  /// pages) with a guard page below and, with `shadowStacks`, a shadow
  /// stack beside it. From then on interrupts and exceptions run on the
  /// stack of the CPU that takes them. False, changing nothing, when a CPU
  /// is online, the machine already has exception stacks, the size is
  /// smaller than the kernel's stack, or the host has no memory for them
  /// or cannot switch stacks.
  public func installExceptionStacks(
    bytes: Int = HostedKernelStack.defaultMappedBytes, shadowStacks: Bool = true
  ) -> Bool {
    guard Self.exceptionStacksSupported else { return false }
    var stacks: [HostedKernelStack] = []
    var shadows: [HostedShadowStack?] = []
    stacks.reserveCapacity(cpuCount)
    for _ in 0..<cpuCount {
      guard let stack = HostedKernelStack(bytes: bytes) else { return false }
      stacks.append(stack)
      guard shadowStacks else {
        shadows.append(nil)
        continue
      }
      // Claimed for good: the stack is its CPU's, never a context's.
      guard let shadow = HostedShadowStack(), shadow.claim() else { return false }
      shadows.append(shadow)
    }
    // Every CPU's monitor, in index order: a CPU coming online takes its
    // own, so none comes online between the check and the installation.
    for cpu in cpus { cpu.monitor.lock() }
    defer { for cpu in cpus { cpu.monitor.unlock() } }
    guard !cpus.contains(where: { $0.online || $0.exceptionStack.stack != nil }) else {
      return false
    }
    for (index, cpu) in cpus.enumerated() {
      cpu.exceptionStack.stack = stacks[index]
      cpu.exceptionStack.shadow = shadows[index]
    }
    return true
  }

  /// A CPU's exception stack; nil on a machine without them or for a CPU
  /// outside it. Its measured depth is what the stack rule of section 8.3
  /// is held to (`withinDepthRule`).
  public func exceptionStack(ofCPU cpu: Int) -> HostedKernelStack? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return cpus[cpu].monitor.withLock { cpus[cpu].exceptionStack.stack }
  }

  /// The shadow stack beside a CPU's exception stack.
  public func exceptionShadowStack(ofCPU cpu: Int) -> HostedShadowStack? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return cpus[cpu].monitor.withLock { cpus[cpu].exceptionStack.shadow }
  }

  /// Installs the thread-work function for every CPU.
  public func setThreadWorkHandler(_ handler: HostedThreadWorkHandler?) {
    exceptionTable.monitor.lock()
    exceptionTable.threadWork = handler
    _ = exceptionTable.generation.wrappingAddRelease(1)
    exceptionTable.monitor.unlock()
  }

  /// True while the caller runs on its CPU's exception stack.
  public var isOnExceptionStack: Bool { (current()?.exceptionStack.depth ?? 0) > 0 }

  /// Asks the exit path to run the thread-work function on the current
  /// thread's kernel stack before the calling CPU next returns to user
  /// code or to kernel code that had interrupts unmasked. A request made
  /// while one is pending is the same request. False when the caller
  /// executes for no CPU or the machine has no exception stacks.
  @discardableResult
  public func requestThreadWork() -> Bool {
    guard let cpu = current(), cpu.exceptionStack.stack != nil else { return false }
    cpu.exceptionStack.threadWork = true
    return true
  }

  /// Takes the calling CPU's thread-work request: true when one was
  /// pending. The thread-work function calls it before it looks for work,
  /// so a request made afterwards is seen by the next exit.
  public func takeThreadWork() -> Bool {
    guard let cpu = current(), cpu.exceptionStack.threadWork else { return false }
    cpu.exceptionStack.threadWork = false
    return true
  }

  /// Whether the calling CPU has a thread-work request pending.
  public var threadWorkPending: Bool { current()?.exceptionStack.threadWork ?? false }

  /// First-level entries onto the calling CPU's exception stack.
  public var exceptionStackEntryCount: UInt64 { current()?.exceptionStack.entries ?? 0 }

  /// Times the exit path of the calling CPU ran the thread-work function.
  public var threadWorkRunCount: UInt64 { current()?.exceptionStack.threadWorkRuns ?? 0 }

  /// Context switches the calling CPU refused because they were asked for
  /// on its exception stack.
  public var refusedExceptionStackSwitchCount: UInt64 {
    current()?.exceptionStack.refusedSwitches ?? 0
  }

  /// Runs a handler the way the CPU enters it: on the CPU's exception
  /// stack, moving there unless the CPU is on it already. Returns whether
  /// this was the CPU's outermost entry. On a machine without exception
  /// stacks the handler runs where the caller is and nothing is outermost.
  func onExceptionStack(of cpu: HostedCPU, _ body: () -> Void) -> Bool {
    guard let stack = cpu.exceptionStack.stack else {
      body()
      return false
    }
    cpu.exceptionStack.depth += 1
    defer { cpu.exceptionStack.depth -= 1 }
    guard cpu.exceptionStack.depth == 1 else {
      body()
      return false
    }
    cpu.exceptionStack.entries &+= 1
    let record = hostedThreadRecord()
    let interruptedShadow = record.shadow
    if let shadow = cpu.exceptionStack.shadow { record.shadow = shadow }
    withoutActuallyEscaping(body) { escapable in
      var call = escapable
      withUnsafeMutablePointer(to: &call) { pointer in
        // `pointer` outlives the call: the callee returns before this
        // closure does, and the thread only changes stack, so what it
        // points at on the interrupted stack stays where it is.
        _ = hosted_call_on_stack(
          stack.top,
          { raw in raw!.assumingMemoryBound(to: (() -> Void).self).pointee() },
          UnsafeMutableRawPointer(pointer))
      }
    }
    // The handler cannot have left the CPU: switching is refused up there.
    record.shadow = interruptedShadow
    return true
  }

  /// The exit path's thread work: called on the interrupted thread's own
  /// stack after an outermost entry, with ordinary interrupts masked, when
  /// what was interrupted may be preempted. The thread may come back from
  /// it on another CPU.
  func runThreadWork(on cpu: HostedCPU, frame: UnsafeMutablePointer<HostedTrapFrame>?) {
    guard cpu.exceptionStack.threadWork else { return }
    refreshExceptionHandlers(of: cpu)
    guard let work = cpu.exceptions.threadWork else { return }
    cpu.exceptionStack.threadWorkRuns &+= 1
    work(frame)
  }

  /// Rereads the installed handlers when they changed since the CPU last
  /// looked.
  func refreshExceptionHandlers(of cpu: HostedCPU) {
    let generation = exceptionTable.generation.loadAcquire()
    guard cpu.exceptions.generation != generation else { return }
    exceptionTable.monitor.lock()
    cpu.exceptions.handler = exceptionTable.handler
    cpu.exceptions.threadWork = exceptionTable.threadWork
    cpu.exceptions.generation = exceptionTable.generation.loadAcquire()
    exceptionTable.monitor.unlock()
  }
}

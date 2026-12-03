import TarwinProbe
import TarwinTrace

/// What the architecture supplies to the observation points. Every member
/// is called only on a path that is being observed.
public protocol KernelObserverPlatform {
  /// The Monotonic clock (section 17), for events whose site did not read it.
  func monotonicNanos() -> UInt64
  /// The current CPU's retired-instruction count, read before and after a
  /// probe to enforce its verified bound.
  func retiredInstructions() -> UInt64
  /// Call the pinned native probe image with the hook's context and return
  /// its verdict word. `packet` is the packet at a packet or endpoint filter
  /// and `.none` at every other hook; it is what the hit's helper frame
  /// reads for the packet helper and is not valid after the call returns.
  func enterProbe(image: UInt64, context: borrowing ProbeContext, packet: ProbePacket) -> UInt64
}

/// The hook points every kernel has, registered before any other. A signed
/// probe names one of these identifiers (PR-010).
public struct KernelHookIdentifiers: Equatable, Sendable {
  public let scheduler: UInt64
  public let systemCallEntry: UInt64
  public let systemCallExit: UInt64
  public let block: UInt64
  public let file: UInt64
  public let audit: UInt64
}

/// The kernel's observation points. A kernel path reports what happened
/// once, here; the report reaches the reporting CPU's trace ring when the
/// event's class is being traced and the probe attached to the event's hook
/// when one is. A path nobody observes pays one load and one test for the
/// trace class and the same for the hook.
///
/// The observer owns no policy: the trace service turns classes on through
/// `trace.gate` and maps `trace.ringRegion(cpu:)`; probes are attached to
/// `point(_:)` with `attachSignedProbeImage`.
public struct KernelObserver<Platform: KernelObserverPlatform>: ~Copyable {
  public let trace: KernelTraceRings
  public let platform: Platform
  public let hooks: KernelHookIdentifiers
  var directory: ProbeHookDirectory
  @usableFromInline let schedulerPoint: UnsafePointer<ProbeHookPoint>
  @usableFromInline let systemCallEntryPoint: UnsafePointer<ProbeHookPoint>
  @usableFromInline let systemCallExitPoint: UnsafePointer<ProbeHookPoint>
  @usableFromInline let blockPoint: UnsafePointer<ProbeHookPoint>
  @usableFromInline let filePoint: UnsafePointer<ProbeHookPoint>
  @usableFromInline let auditPoint: UnsafePointer<ProbeHookPoint>

  /// Bytes of hook storage for `points` hook points beyond the six the
  /// observer registers itself.
  public static func hookStorageBytes(additionalPoints points: UInt64) -> UInt64? {
    guard points <= UInt64(Int.max) - 6 else { return nil }
    return ProbeHookDirectory.storageBytes(capacity: points + 6)
  }

  /// Build the observation points at boot. `traceStorage` holds the rings of
  /// `cpus` CPUs (`KernelTraceRings.storageBytes`); `hookStorage` holds the
  /// hook points (`hookStorageBytes`). Both are pinned kernel memory that
  /// outlives every site.
  public init?(
    platform: Platform, cpus: UInt64, ringCapacity: UInt64,
    traceStorage: UnsafeMutableRawBufferPointer, hookStorage: UnsafeMutableRawBufferPointer
  ) {
    guard var directory = ProbeHookDirectory(storage: hookStorage),
      let scheduler = directory.register(.scheduler),
      let systemCallEntry = directory.register(.sysEnter),
      let systemCallExit = directory.register(.sysExit),
      let block = directory.register(.block),
      let file = directory.register(.fileEvent),
      let audit = directory.register(.audit),
      let schedulerPoint = directory.point(scheduler),
      let systemCallEntryPoint = directory.point(systemCallEntry),
      let systemCallExitPoint = directory.point(systemCallExit),
      let blockPoint = directory.point(block),
      let filePoint = directory.point(file),
      let auditPoint = directory.point(audit),
      let trace = KernelTraceRings(storage: traceStorage, cpus: cpus, capacity: ringCapacity)
    else { return nil }
    self.trace = trace
    self.platform = platform
    hooks = KernelHookIdentifiers(
      scheduler: scheduler, systemCallEntry: systemCallEntry, systemCallExit: systemCallExit,
      block: block, file: file, audit: audit)
    self.directory = directory
    self.schedulerPoint = schedulerPoint
    self.systemCallEntryPoint = systemCallEntryPoint
    self.systemCallExitPoint = systemCallExitPoint
    self.blockPoint = blockPoint
    self.filePoint = filePoint
    self.auditPoint = auditPoint
  }

  /// Register one more hook point during startup: a tracepoint, an exported
  /// function's entry or exit, or an interface's or endpoint's filter. Nil
  /// when the hook storage is full. There are no loadable modules, so points
  /// are never removed.
  public mutating func registerPoint(_ hook: ProbeHook) -> UInt64? {
    directory.register(hook)
  }

  /// The registered point a hook identifier names, for attaching a probe and
  /// for a site to keep.
  public func point(_ identifier: UInt64) -> UnsafePointer<ProbeHookPoint>? {
    directory.point(identifier)
  }

  /// One hit at an observing point.
  @inlinable @inline(__always)
  borrowing func observe(
    _ point: UnsafePointer<ProbeHookPoint>, cpu: UInt64, _ context: () -> ProbeContext?
  ) {
    point.pointee.observe(
      cpu: cpu, context: context,
      meter: { platform.retiredInstructions() },
      enter: { image, lanes in
        platform.enterProbe(image: image, context: lanes, packet: .none)
      })
  }
}

extension KernelObserver: @unchecked Sendable where Platform: Sendable {}

// MARK: - Scheduler events (sections 27.3 and 28.2)

extension KernelObserver {
  /// `cpu` stopped running `previous` and runs `next`; zero is its idle
  /// thread. `at` is the scheduler's Monotonic instant of the switch.
  @inlinable @inline(__always)
  public borrowing func contextSwitch(cpu: UInt64, previous: UInt64, next: UInt64, at: UInt64) {
    _ = trace.emit(.contextSwitch, cpu: cpu, at: { at }) {
      .contextSwitch(previousThread: previous, nextThread: next)
    }
    observe(schedulerPoint, cpu: cpu) {
      .scheduler(.contextSwitch, thread: next, cpu: cpu, sourceCPU: cpu, targetCPU: cpu)
    }
  }

  /// `thread` became runnable on `cpu`. `waker` is the thread that woke it,
  /// or zero.
  @inlinable @inline(__always)
  public borrowing func wakeUp(cpu: UInt64, thread: UInt64, waker: UInt64, at: UInt64) {
    _ = trace.emit(.wake, cpu: cpu, at: { at }) {
      .wakeUp(thread: thread, wakerThread: waker)
    }
    observe(schedulerPoint, cpu: cpu) {
      .scheduler(.wakeUp, thread: thread, cpu: cpu, sourceCPU: cpu, targetCPU: cpu)
    }
  }

  /// `thread` moved from the run queue of `from` to `to`, reported on `to`.
  /// Section 28.2 names no migration trace event; attached scheduler probes
  /// see it.
  @inlinable @inline(__always)
  public borrowing func migration(thread: UInt64, from: UInt64, to: UInt64) {
    observe(schedulerPoint, cpu: to) {
      .scheduler(.migration, thread: thread, cpu: to, sourceCPU: from, targetCPU: to)
    }
  }
}

// MARK: - Interrupts, page faults, fences, power (section 28.2)

extension KernelObserver {
  @inlinable @inline(__always)
  public borrowing func interrupt(cpu: UInt64, number: UInt64, phase: KernelEventPhase) {
    _ = trace.emit(.interrupt, cpu: cpu, at: { platform.monotonicNanos() }) {
      .interrupt(number: number, phase: phase)
    }
  }

  @inlinable @inline(__always)
  public borrowing func pageFault(
    cpu: UInt64, thread: UInt64, address: UInt64, access: KernelFaultAccess, user: Bool
  ) {
    _ = trace.emit(.fault, cpu: cpu, at: { platform.monotonicNanos() }) {
      .pageFault(thread: thread, address: address, access: access, user: user)
    }
  }

  @inlinable @inline(__always)
  public borrowing func fenceSignal(cpu: UInt64, fence: UInt64, status: UInt64) {
    _ = trace.emit(.fence, cpu: cpu, at: { platform.monotonicNanos() }) {
      .fenceSignal(fence: fence, status: status)
    }
  }

  /// A power state change of `domain` (zero is the whole system).
  @inlinable @inline(__always)
  public borrowing func powerState(cpu: UInt64, domain: UInt64, previous: UInt32, next: UInt32) {
    _ = trace.emit(.power, cpu: cpu, at: { platform.monotonicNanos() }) {
      .powerState(domain: domain, previous: previous, next: next)
    }
  }
}

// MARK: - System calls (sections 27.3 and 28.2)

extension KernelObserver {
  /// `thread` entered call `number`. `argument` reads argument word 0 to 5
  /// and runs only for an attached probe.
  @inlinable @inline(__always)
  public borrowing func systemCallEntry(
    cpu: UInt64, thread: UInt64, number: UInt32, argument: (UInt64) -> UInt64
  ) {
    _ = trace.emit(.syscall, cpu: cpu, at: { platform.monotonicNanos() }) {
      .systemCall(thread: thread, number: number, phase: .entry, status: 0)
    }
    observe(systemCallEntryPoint, cpu: cpu) {
      .systemCallEntry(number: UInt64(number), argument: argument)
    }
  }

  /// `thread` is leaving call `number` with the reply's status word, detail
  /// and two result words. The trace record carries the status word's error
  /// code (its low 32 bits); a probe reads the whole word.
  @inlinable @inline(__always)
  public borrowing func systemCallExit(
    cpu: UInt64, thread: UInt64, number: UInt32, argument: (UInt64) -> UInt64,
    status: UInt64, detail: UInt64, first: UInt64, second: UInt64
  ) {
    _ = trace.emit(.syscall, cpu: cpu, at: { platform.monotonicNanos() }) {
      .systemCall(
        thread: thread, number: number, phase: .exit, status: UInt32(truncatingIfNeeded: status))
    }
    observe(systemCallExitPoint, cpu: cpu) {
      .systemCallExit(
        number: UInt64(number), argument: argument, status: status, detail: detail,
        first: first, second: second)
    }
  }
}

// MARK: - Block and file events (sections 27.3 and 28.2)

extension KernelObserver {
  /// A block request reached `device`'s driver.
  @inlinable @inline(__always)
  public borrowing func blockRequest(
    cpu: UInt64, device: UInt64, request: UInt64, operation: KernelBlockOperation,
    firstBlock: UInt64, blockCount: UInt64, quality: UInt64
  ) {
    _ = trace.emit(.block, cpu: cpu, at: { platform.monotonicNanos() }) {
      .block(device: device, request: request, operation: operation, phase: .request)
    }
    observe(blockPoint, cpu: cpu) {
      .block(
        .request, device: device, request: request, firstBlock: firstBlock,
        blockCount: blockCount, quality: quality, status: 0)
    }
  }

  /// The driver's completion of a block request was accepted.
  @inlinable @inline(__always)
  public borrowing func blockCompletion(
    cpu: UInt64, device: UInt64, request: UInt64, operation: KernelBlockOperation,
    firstBlock: UInt64, blockCount: UInt64, quality: UInt64, status: UInt64
  ) {
    _ = trace.emit(.block, cpu: cpu, at: { platform.monotonicNanos() }) {
      .block(device: device, request: request, operation: operation, phase: .completion)
    }
    observe(blockPoint, cpu: cpu) {
      .block(
        .completion, device: device, request: request, firstBlock: firstBlock,
        blockCount: blockCount, quality: quality, status: status)
    }
  }

  /// A file request reached `volume`'s file-system server. Section 28.2
  /// names no file trace event; attached file probes see it.
  @inlinable @inline(__always)
  public borrowing func fileRequest(
    cpu: UInt64, volume: UInt64, node: UInt64, request: UInt64, operation: UInt64
  ) {
    observe(filePoint, cpu: cpu) {
      .file(
        .request, volume: volume, node: node, request: request, operation: operation, status: 0)
    }
  }

  /// The server's completion of a file request was accepted.
  @inlinable @inline(__always)
  public borrowing func fileCompletion(
    cpu: UInt64, volume: UInt64, node: UInt64, request: UInt64, operation: UInt64,
    status: UInt64
  ) {
    observe(filePoint, cpu: cpu) {
      .file(
        .completion, volume: volume, node: node, request: request, operation: operation,
        status: status)
    }
  }
}

// MARK: - Network I/O and filters (sections 27.3 and 28.2)

extension KernelObserver {
  /// A packet crossed `interface`.
  @inlinable @inline(__always)
  public borrowing func network(
    cpu: UInt64, interface: UInt64, direction: KernelNetworkDirection,
    transportProtocol: UInt8, byteCount: UInt64
  ) {
    _ = trace.emit(.network, cpu: cpu, at: { platform.monotonicNanos() }) {
      .network(
        interface: interface, direction: direction, transportProtocol: transportProtocol,
        byteCount: byteCount)
    }
  }

  /// Ask the packet filter attached to an interface's `point` what to do
  /// with a packet. No filter passes it; a filter that fails (over its bound,
  /// no acceptable verdict, a redirect to no live endpoint) drops it.
  /// `packet` is what the probe's packet helper reads; `redirectEndpointLive`
  /// is the network stack's answer to whether an endpoint can take a
  /// redirected packet, asked only for a redirect verdict.
  @inlinable @inline(__always)
  public borrowing func filterPacket(
    _ point: UnsafePointer<ProbeHookPoint>, cpu: UInt64, interface: UInt64,
    direction: ProbePacketDirection, byteCount: UInt64, transportProtocol: UInt64,
    flow: UInt64, packet: ProbePacket, redirectEndpointLive: (UInt64) -> Bool
  ) -> ProbePacketDecision {
    point.pointee.filterPacket(
      cpu: cpu,
      context: {
        .packet(
          interface: interface, direction: direction, byteCount: byteCount,
          transportProtocol: transportProtocol, flow: flow)
      },
      meter: { platform.retiredInstructions() },
      enter: { image, lanes in
        platform.enterProbe(image: image, context: lanes, packet: packet)
      },
      redirectEndpointValid: redirectEndpointLive)
  }

  /// Ask the filter attached to an endpoint's `point` whether a packet is
  /// delivered. No filter delivers it; a filter that fails does not.
  @inlinable @inline(__always)
  public borrowing func filterEndpoint(
    _ point: UnsafePointer<ProbeHookPoint>, cpu: UInt64, endpoint: UInt64,
    byteCount: UInt64, transportProtocol: UInt64, flow: UInt64, packet: ProbePacket
  ) -> Bool {
    point.pointee.filterEndpoint(
      cpu: cpu,
      context: {
        .endpoint(
          endpoint: endpoint, byteCount: byteCount, transportProtocol: transportProtocol,
          flow: flow)
      },
      meter: { platform.retiredInstructions() },
      enter: { image, lanes in
        platform.enterProbe(image: image, context: lanes, packet: packet)
      })
  }
}

// MARK: - Security audit, tracepoints and exported functions (section 27.3)

extension KernelObserver {
  /// A handle creation, entitlement check or process creation was decided.
  @inlinable @inline(__always)
  public borrowing func audit(
    cpu: UInt64, _ event: ProbeAuditEvent, process: UInt64, object: UInt64, right: UInt64,
    result: UInt64
  ) {
    observe(auditPoint, cpu: cpu) {
      .audit(event, process: process, object: object, right: right, result: result)
    }
  }

  /// A tracepoint fired with a record of at most four words.
  @inlinable @inline(__always)
  public borrowing func tracepoint(
    _ point: UnsafePointer<ProbeHookPoint>, cpu: UInt64, wordCount: UInt64,
    word: (UInt64) -> UInt64
  ) {
    observe(point, cpu: cpu) { .tracepoint(wordCount: wordCount, word: word) }
  }

  /// An exported kernel function was entered with at most six arguments.
  @inlinable @inline(__always)
  public borrowing func functionEntry(
    _ point: UnsafePointer<ProbeHookPoint>, cpu: UInt64, argumentCount: UInt64,
    argument: (UInt64) -> UInt64
  ) {
    observe(point, cpu: cpu) {
      .functionEntry(argumentCount: argumentCount, argument: argument)
    }
  }

  /// An exported kernel function is returning `result`.
  @inlinable @inline(__always)
  public borrowing func functionExit(
    _ point: UnsafePointer<ProbeHookPoint>, cpu: UInt64, argumentCount: UInt64,
    argument: (UInt64) -> UInt64, result: UInt64
  ) {
    observe(point, cpu: cpu) {
      .functionExit(argumentCount: argumentCount, argument: argument, result: result)
    }
  }
}

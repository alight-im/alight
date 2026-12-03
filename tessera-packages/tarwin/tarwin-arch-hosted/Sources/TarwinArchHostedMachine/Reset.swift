import KCore

/// What a reset does to memory.
public enum HostedResetKind: UInt8, Equatable, Sendable {
  /// A reset through firmware with power kept: the reserved memory region
  /// keeps its contents (section 28.4 item 2).
  case warm
  /// A power cycle: the reserved region comes back zeroed.
  case cold
}

/// Why the machine reset.
public enum HostedResetCause: UInt8, Equatable, Sendable {
  /// The kernel asked for it: a panic's reboot (section 30.1) or a restart.
  case software
  /// The hardware watchdog was not serviced in time (section 30.2 item 1).
  case watchdog
  /// The platform removed power because a thermal zone reached its
  /// shutdown temperature (section 26.4).
  case thermal
}

/// The platform's account of one reset, as the next boot reads it.
public struct HostedResetRecord: Equatable, Sendable {
  public let kind: HostedResetKind
  public let cause: HostedResetCause
  /// The reset machine's counter when it reset.
  public let counter: UInt64
  /// The CPU that asked for a software reset; nil for a watchdog reset or a
  /// reset asked for by a host thread that executed for no CPU.
  public let cpu: Int?
  /// Which reset of this domain it was, counting from one.
  public let sequence: UInt64
}

/// The part of a hosted platform that outlives a machine's reset: a reserved
/// memory region that a warm reset preserves, and the reset indication. One
/// machine at a time boots on a domain; after it resets, the next boot is a
/// new `HostedMachine` created on the same domain.
public final class HostedResetDomain: @unchecked Sendable {
  /// The largest reserved region a domain holds.
  public static var maximumReservedBytes: Int { 64 * 1024 * 1024 }

  private let monitor = HostMonitor()
  private let region: UnsafeMutableRawPointer?
  /// The size of the reserved region, a whole number of host pages.
  public let reservedBytes: Int
  private var attached = false
  private var boots: UInt64 = 0
  private var resets: UInt64 = 0
  private var last: HostedResetRecord?
  private var indication: HostedResetRecord?
  /// The platform's root of trust (`RootOfTrust.swift`, section 5.2): a
  /// reset restarts it and its non-volatile state outlives every machine.
  public let rootOfTrust = HostedTPM()
  /// The firmware error store (`FirmwareErrorStore.swift`), once installed,
  /// and the counter of the machine now booted, which is its time.
  var errorStoreSlot: HostedFirmwareErrorStore?
  /// The UEFI runtime firmware (`RuntimeServices.swift`), once installed.
  var runtimeServicesSlot: HostedRuntimeServices?
  /// The DICE secure element (`SecureElement.swift`), once installed.
  var secureElementSlot: HostedSecureElement?
  /// The firmware framebuffer (`FirmwareFramebuffer.swift`), once installed.
  var framebufferSlot: HostedFramebuffer?
  var machineClock: HostedCounterState?
  var entries: UInt64 = 0
  var entry: HostedKernelEntry?
  var carriedWatchdog: HostedCarriedWatchdog?
  /// The real-time clock (`TimeHardware.swift`): its time, in nanoseconds,
  /// when the attached machine's counter read `rtcAnchor`; nil until set.
  var rtcNanos: UInt64?
  var rtcAnchor: UInt64 = 0
  var rtcOnHostCounter = false
  /// The host's clock when a machine counting it went away.
  var rtcIdleSince: UInt64?
  var isAttached: Bool { attached }
  /// Whether the machine that was boot `boot` still runs on the domain.
  func runs(boot: UInt64) -> Bool { attached && boots == boot }
  func withState<R>(_ body: (HostedResetDomain) -> R) -> R { monitor.withLock { body(self) } }
  /// The machine is gone without a reset, its counter at `counter`. Called
  /// inside `withState`.
  func detachForKernelEntry(at counter: UInt64) {
    settleRealTime(at: counter)
    attached = false
  }

  /// A domain with a zeroed reserved region of at least `reservedBytes`
  /// (rounded up to host pages; zero for none). Nil when the size is
  /// negative, over the maximum, or the host has no memory for it.
  public init?(reservedBytes: Int) {
    guard reservedBytes >= 0, reservedBytes <= Self.maximumReservedBytes else { return nil }
    let page = hostPageBytes()
    let rounded = (reservedBytes + page - 1) / page * page
    self.reservedBytes = rounded
    if rounded == 0 {
      region = nil
    } else {
      guard let memory = hostAllocatePages(bytes: rounded) else { return nil }
      region = memory
    }
  }

  deinit {
    if let region { hostReleasePages(region, bytes: reservedBytes) }
  }

  /// The reserved region. It is plain memory, as on hardware: whoever
  /// writes it (the panic path, with every other CPU stopped) serializes
  /// its own access. Empty when the domain reserves nothing.
  public var reservedRegion: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: region, count: reservedBytes)
  }

  /// How many machines have booted on this domain.
  public var bootCount: UInt64 { monitor.withLock { boots } }

  /// How many resets this domain has seen.
  public var resetCount: UInt64 { monitor.withLock { resets } }

  /// True while a machine that has not reset is booted on the domain.
  public var hasMachine: Bool { monitor.withLock { attached } }

  /// The most recent reset, however often it is asked for.
  public var lastReset: HostedResetRecord? { monitor.withLock { last } }

  /// The reset that ended the previous boot, reported once: reading the
  /// indication clears it, as a platform's reset-status register is read
  /// and cleared by the boot that follows. Nil after a first power-on.
  public func takeResetIndication() -> HostedResetRecord? {
    monitor.lock()
    defer { monitor.unlock() }
    let record = indication
    indication = nil
    return record
  }

  /// A machine boots on the domain: which boot it is, or nil while another
  /// still runs on it.
  func attach() -> UInt64? {
    monitor.lock()
    defer { monitor.unlock() }
    guard !attached else { return nil }
    attached = true
    boots &+= 1
    return boots
  }

  /// The machine went away without resetting, its counter at `counter`.
  func detach(at counter: UInt64) {
    monitor.lock()
    settleRealTime(at: counter)
    attached = false
    monitor.unlock()
  }

  /// The domain's machine reset. A cold reset loses the reserved memory.
  func recordReset(kind: HostedResetKind, cause: HostedResetCause, counter: UInt64, cpu: Int?) {
    monitor.lock()
    resets &+= 1
    let record = HostedResetRecord(
      kind: kind, cause: cause, counter: counter, cpu: cpu, sequence: resets)
    last = record
    indication = record
    // Firmware ran: nothing of a soft reboot's hand-over is left, and the
    // watchdog comes back unarmed.
    entry = nil
    carriedWatchdog = nil
    rootOfTrust.platformReset()
    errorStoreSlot?.platformReset(at: counter, cold: kind == .cold)
    secureElementSlot?.platformReset(at: counter)
    framebufferSlot?.platformReset()
    if kind == .cold, let region { region.initializeMemory(as: UInt8.self, repeating: 0, count: reservedBytes) }
    // The real-time clock is battery-backed: it counts on through either.
    settleRealTime(at: counter)
    runtimeServicesSlot?.platformReset(
      kind: kind, clockSeconds: rtcNanos.map { $0 / 1_000_000_000 })
    attached = false
    monitor.unlock()
  }
}

extension HostedMachine {
  /// True once the machine has reset. No CPU can be brought online on it
  /// any more; the next boot is a new machine on `resetDomain`. A machine
  /// that entered its next kernel without a reset (`enterKernel`) has not
  /// reset.
  public var isReset: Bool {
    let state = resetState.loadSeqCst()
    return state != 0 && state & Self.enteredNextKernel == 0
  }

  /// Resets the machine (section 30.1: a panic "reboots"). Every other
  /// online CPU is sent the non-maskable stop and halts at its next
  /// delivery point; this does not wait for them. The watchdog stops
  /// counting, the reset is recorded in `resetDomain` for the next boot,
  /// and a cold reset zeroes the reserved region. True when this call reset
  /// the machine; false when it had already reset.
  ///
  /// On hardware the calling CPU does not continue either. A host thread
  /// cannot be ended from here, so the caller returns and must execute
  /// nothing more of the kernel: it halts.
  @discardableResult
  public func reset(_ kind: HostedResetKind = .warm) -> Bool {
    let me = current()
    guard beginReset(kind, cause: .software, at: counter(), excluding: me) else { return false }
    watchdog.monitor.lock()
    watchdog.armed = false
    watchdog.deadline = .max
    watchdog.monitor.unlock()
    return true
  }

  /// The one transition into reset. The caller of a watchdog reset holds
  /// the watchdog's monitor; nothing here takes it.
  func beginReset(
    _ kind: HostedResetKind, cause: HostedResetCause, at counter: UInt64,
    excluding caller: HostedCPU?
  ) -> Bool {
    guard resetState.compareExchangeSeqCst(expected: 0, desired: 1).exchanged else { return false }
    haltForReset(excluding: caller)
    abandonPendingStarts()
    resetDomain.recordReset(kind: kind, cause: cause, counter: counter, cpu: caller?.index)
    return true
  }

  /// Gives the host threads of a machine that has reset or entered its
  /// next kernel back: every halted CPU returns from the delivery point it
  /// halted at, and a stop not yet taken is withdrawn. This is the host
  /// test's teardown, not a kernel operation; on hardware those CPUs never
  /// ran this kernel again. False while the machine still runs.
  @discardableResult
  public func powerOff() -> Bool {
    let state = resetState.loadSeqCst()
    guard state != 0 else { return false }
    // Before the release, so a CPU about to halt for the reset sees it.
    // A machine that is over changes state only here.
    resetState.storeSeqCst(state & Self.enteredNextKernel | Self.poweredOff)
    releaseEveryStoppedCPU()
    return true
  }
}

/// The hardware half of a panic (section 30.1) in the shapes the panic
/// sequence asks of its platform (`PanicPlatform` in tarwin-panic): the
/// members that need nothing but the machine. The kernel composition adds
/// the capture, the log and the record writer around it.
public struct HostedPanicHardware: Sendable {
  public let machine: HostedMachine
  public init(machine: HostedMachine) { self.machine = machine }

  /// Masks ordinary interrupts on the calling CPU for good.
  public mutating func maskInterrupts() { _ = machine.maskInterrupts() }

  /// The machine counter, read directly.
  public mutating func monotonicNow() -> UInt64 { machine.counter() }

  public mutating func relax() { hostedSpinPause() }

  /// Whether the CPU has a host thread executing for it, halted or not.
  public func isOnline(_ cpu: UInt32) -> Bool { machine.hasThread(Int(cpu)) }

  /// One last service; the panic never services the watchdog again.
  public mutating func extendWatchdog() { _ = machine.serviceWatchdog() }

  public mutating func requestStop(excluding cpu: UInt32) {
    _ = machine.requestStop(excluding: Int(cpu))
  }

  public mutating func forceStop(_ cpu: UInt32) { _ = machine.forceStop(Int(cpu)) }

  /// A warm reset, which keeps the reserved region and with it the panic
  /// record. See `HostedMachine.reset` for why this returns on a host.
  public mutating func reset() { _ = machine.reset(.warm) }
}

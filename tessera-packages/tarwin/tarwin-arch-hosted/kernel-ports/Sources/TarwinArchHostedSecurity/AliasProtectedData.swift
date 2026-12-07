import TarwinArchHostedMachine
import TarwinSecurity
import TarwinSecurityKernel

// Section 25.2.1's primary form on the hosted machine: the protected pages
// are read-only for their entire life, and the only writable representation
// is the calling CPU's one-page alias. This is the hardware form the gated
// writer names before permission overlays and protection keys; the hosted
// machine has it in `HostedProtectedMemory`, so the kernel's own protected
// data must run over it rather than only over the keyed form.

/// Protected pages with per-CPU writable aliases as the kernel's protected
/// memory port.
///
/// The port's own per-CPU word records which page it opened. That
/// bookkeeping is not authority: `HostedProtectedMemory` independently
/// requires interrupts to be masked, one open alias per CPU and stores only
/// inside that alias's page. The record exists so a failed open can be
/// classified exactly without closing an alias that belongs to an outer
/// write. A negative value is the fatal uncertain state: the machine says
/// an alias is open but closing it failed, and no later open may proceed.
public struct HostedAliasProtectedPort: ProtectedMemoryPort, @unchecked Sendable {
  public let memory: HostedProtectedMemory
  /// Per CPU, one more than the page opened for it; zero when closed and
  /// negative when a close failure left the state uncertain. Each element
  /// is written only by its own CPU with interrupts masked.
  private let open: UnsafeMutableBufferPointer<Int>

  private var wordBytes: Int { MemoryLayout<UInt64>.size }

  /// A port over `memory`. `open` is uninitialized storage of one element
  /// per CPU of the machine, kept for the port's life. Nil when it has the
  /// wrong population.
  public init?(memory: HostedProtectedMemory, open: UnsafeMutableBufferPointer<Int>) {
    guard open.count == memory.machine.cpuCount else { return nil }
    open.initialize(repeating: 0)
    self.memory = memory
    self.open = open
  }

  public var cpuCount: Int { memory.machine.cpuCount }
  public var pageWordCount: Int { memory.pageBytes / wordBytes }
  public var wordCount: Int { memory.byteCount / wordBytes }
  public func currentCPU() -> Int? { memory.machine.currentCPU }
  public func maskInterrupts() -> UInt64 { memory.machine.maskInterrupts() }
  public func restoreInterrupts(_ state: UInt64) { memory.machine.restoreInterrupts(state) }
  public func spinPause() { hostedSpinPause() }

  /// Read a word through the run's read-only mapping. Zero outside the run,
  /// which decodes as unused protected records and grants nothing.
  public func load(_ word: Int) -> UInt64 {
    guard word >= 0, word < wordCount else { return 0 }
    return memory.loadWord(at: word * wordBytes) ?? 0
  }

  private func cpu() -> Int? {
    guard let cpu = memory.machine.currentCPU, cpu >= 0, cpu < open.count else { return nil }
    return cpu
  }

  /// Opens the calling CPU's alias for the page holding `word`. The memory
  /// itself refuses a caller with unmasked interrupts or an alias already
  /// open; the port refuses before it when its bookkeeping says this CPU is
  /// occupied or uncertain.
  public func openAlias(forWord word: Int) -> Bool {
    guard word >= 0, word < wordCount, let cpu = cpu(), open[cpu] == 0,
      memory.openAlias(containing: word * wordBytes) != nil
    else { return false }
    open[cpu] = word / pageWordCount + 1
    return true
  }

  /// Settles a failed open without touching an outer write's alias.
  ///
  /// `HostedProtectedMemory.openAlias` publishes no host mapping until the
  /// fixed mapping call succeeds, so a refusal after `open` was zero either
  /// changed nothing or, when the machine nevertheless reports an alias,
  /// is withdrawn here. A positive `open` belongs to the outer write and is
  /// already the correct state; a negative one is already fatal evidence.
  public func settleOpenFailure(forWord word: Int) -> Bool {
    guard word >= 0, word < wordCount, let cpu = cpu() else { return true }
    guard open[cpu] == 0 else { return open[cpu] > 0 }
    guard memory.machine.protectedAliasOpen else { return true }
    if memory.closeAlias() {
      return true
    }
    open[cpu] = -1
    return false
  }

  /// Store one word through the calling CPU's alias. False unless the alias
  /// is open for exactly the page containing the word; the machine performs
  /// the same bound before the host write.
  public func store(_ word: Int, _ value: UInt64) -> Bool {
    guard word >= 0, word < wordCount, let cpu = cpu(), open[cpu] == word / pageWordCount + 1
    else { return false }
    return memory.storeWord(value, at: word * wordBytes)
  }

  /// Close the calling CPU's alias. A close failure leaves the positive or
  /// negative occupancy marker intact so no later write can treat the state
  /// as certainly closed.
  public func closeAlias() -> Bool {
    guard let cpu = cpu(), open[cpu] != 0, memory.closeAlias() else { return false }
    open[cpu] = 0
    return true
  }
}

/// The protected data of one hosted kernel on the machine's primary alias
/// mechanism: read-only protected pages, one writable page alias per CPU,
/// and tarwin-security's own `KernelProtectedData` enforcing every rule
/// about the words stored there.
///
/// This owner pins the kernel-side table state for the same lifetime as the
/// protected memory. It is the hosted validation composition for machines
/// without protection keys; where a key exists, `HostedKeyedProtectedData`
/// validates the same kernel object over section 25.2.1's keyed form.
public final class HostedAliasProtectedData: @unchecked Sendable {
  public let machine: HostedMachine
  /// The read-only pages that hold the protected tables.
  public let memory: HostedProtectedMemory
  /// The architecture port the kernel object uses for every write.
  public let port: HostedAliasProtectedPort
  /// The kernel's protected-data owner and policy boundary.
  public let kernel: KernelProtectedData<HostedAliasProtectedPort>

  private let state: UnsafeMutablePointer<ProtectedDataState>
  private let imageLinks: UnsafeMutableBufferPointer<UInt32>
  private let processLinks: UnsafeMutableBufferPointer<UInt32>
  private let writers: UnsafeMutableBufferPointer<GatedWriter>
  private let open: UnsafeMutableBufferPointer<Int>

  /// Protected data for `imageCapacity` loaded image instances,
  /// `processCapacity` processes, the resource directory `resources` and
  /// `pageTablePageCount` whole pages of protected translation tables. Nil
  /// when a capacity is zero, the directory cannot fit in one host page,
  /// the layout is invalid or the host cannot provide the pages.
  public init?(
    machine: HostedMachine, imageCapacity: Int, processCapacity: Int,
    resources layout: ResourceRightsDirectoryLayout, pageTablePageCount: Int = 0
  ) {
    let word = MemoryLayout<UInt64>.size
    guard let probe = HostedProtectedMemory(machine: machine, pageCount: 1),
      let tables = ProtectedDataLayout(
        imageCapacity: imageCapacity, processCapacity: processCapacity,
        pageWordCount: probe.pageBytes / word, pageTablePageCount: pageTablePageCount),
      let memory = HostedProtectedMemory(
        machine: machine, pageCount: tables.wordCount / tables.pageWordCount)
    else { return nil }
    let state = UnsafeMutablePointer<ProtectedDataState>.allocate(capacity: 1)
    // Capacities count usable records; each chained table also needs its
    // sacrificial backing slot zero, as ProtectedDataLayout's storage does.
    let imageLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: imageCapacity + 1)
    let processLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: processCapacity + 1)
    let writers = UnsafeMutableBufferPointer<GatedWriter>.allocate(capacity: machine.cpuCount)
    let open = UnsafeMutableBufferPointer<Int>.allocate(capacity: machine.cpuCount)
    guard let port = HostedAliasProtectedPort(memory: memory, open: open),
      let kernel = KernelProtectedData(
        port: port, resources: layout, state: state, imageLinks: imageLinks,
        processLinks: processLinks, writers: writers, pageTablePageCount: pageTablePageCount)
    else {
      state.deallocate()
      imageLinks.deallocate()
      processLinks.deallocate()
      writers.deallocate()
      open.deallocate()
      return nil
    }
    self.machine = machine
    self.memory = memory
    self.port = port
    self.kernel = kernel
    self.state = state
    self.imageLinks = imageLinks
    self.processLinks = processLinks
    self.writers = writers
    self.open = open
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    writers.deinitialize()
    writers.deallocate()
    imageLinks.deallocate()
    processLinks.deallocate()
    open.deallocate()
  }
}

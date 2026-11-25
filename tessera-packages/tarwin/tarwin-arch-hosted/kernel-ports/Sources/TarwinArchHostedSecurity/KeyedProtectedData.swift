import TarwinArchHostedMachine
import TarwinSecurity
import TarwinSecurityKernel

// Section 25.2 on a hosted machine that has protection keys: the kernel's
// protected data in pages mapped once under a key ("with FEAT_S1POE
// permission overlays where present", "with PKS where present"), which a
// CPU can write only between the gated writer's open and close.

/// The key is driven in the member shapes tarwin-security asks of
/// protection-key hardware.
extension HostedProtectionKey: @retroactive ProtectionKeyHardware {}

/// Pages under a protection key as the kernel's protected data addresses
/// them.
///
/// tarwin-security's `KeyedProtectedMemoryPort` stores through the run's
/// one mapping and relies on the hardware to refuse a store while the key
/// is closed. The hosted machine refuses it in `HostedKeyedMemory.store`,
/// its read-only view being the only address it hands out, so this port
/// stores there. The rest is that port's: opening is the key's
/// `openWrites`, and a CPU that opened for one page stores to no other.
public struct HostedKeyedProtectedPort: ProtectedMemoryPort, @unchecked Sendable {
  public let hardware: HostedProtectionKey
  public let memory: HostedKeyedMemory
  /// Per CPU, one more than the page it opened the key for; zero when
  /// closed. Each element is written only by its own CPU with interrupts
  /// masked.
  private let open: UnsafeMutableBufferPointer<Int>

  private var wordBytes: Int { MemoryLayout<UInt64>.size }

  /// A port over `memory`, driven through its own key. `open`
  /// (uninitialized, one per CPU of the machine) is memory the caller
  /// keeps for the life of the port. Nil, with the memory untouched, when
  /// `open` is not one per CPU.
  public init?(memory: HostedKeyedMemory, open: UnsafeMutableBufferPointer<Int>) {
    guard let hardware = HostedProtectionKey(machine: memory.machine, key: memory.key),
      open.count == hardware.cpuCount
    else { return nil }
    open.initialize(repeating: 0)
    self.hardware = hardware
    self.memory = memory
    self.open = open
  }

  public var cpuCount: Int { hardware.cpuCount }
  public var pageWordCount: Int { memory.pageBytes / wordBytes }
  public var wordCount: Int { memory.byteCount / wordBytes }
  public func currentCPU() -> Int? { hardware.currentCPU() }
  public func maskInterrupts() -> UInt64 { hardware.maskInterrupts() }
  public func restoreInterrupts(_ state: UInt64) { hardware.restoreInterrupts(state) }
  public func spinPause() { hardware.spinPause() }

  public func load(_ word: Int) -> UInt64 {
    guard word >= 0, word < wordCount else { return 0 }
    return memory.loadWord(at: word * wordBytes) ?? 0
  }

  private func cpu() -> Int? {
    guard let cpu = hardware.currentCPU(), cpu >= 0, cpu < open.count else { return nil }
    return cpu
  }

  public func openAlias(forWord word: Int) -> Bool {
    guard word >= 0, word < wordCount, let cpu = cpu(), open[cpu] == 0 else { return false }
    guard hardware.openWrites() else {
      // The register may hold either value: counted open unless it closes.
      if !hardware.closeWrites() { open[cpu] = word / pageWordCount + 1 }
      return false
    }
    open[cpu] = word / pageWordCount + 1
    return true
  }

  public func store(_ word: Int, _ value: UInt64) -> Bool {
    guard word >= 0, word < wordCount, let cpu = cpu(), open[cpu] == word / pageWordCount + 1
    else { return false }
    return memory.storeWord(value, at: word * wordBytes)
  }

  public func closeAlias() -> Bool {
    guard let cpu = cpu(), open[cpu] != 0, hardware.closeWrites() else { return false }
    open[cpu] = 0
    return true
  }
}

/// The protected data of one hosted kernel on a machine with protection
/// keys: tarwin-security's `KernelProtectedData` over pages under one key,
/// and the owner of the memory it is pinned in. Every rule about what may
/// be stored is the kernel's (`kernel`).
///
/// A CPU reads protected data with the key closed for writes. One that
/// has just come online, or back from an idle state that lost its
/// context, holds every key open: it calls `closeKeyOnThisCPU()` first.
public final class HostedKeyedProtectedData: @unchecked Sendable {
  public let machine: HostedMachine
  /// The pages that hold the three tables.
  public let memory: HostedKeyedMemory
  /// The key the pages are under.
  public let key: HostedProtectionKey
  public let kernel: KernelProtectedData<HostedKeyedProtectedPort>

  // Kernel memory the protected data is pinned in for its life.
  private let state: UnsafeMutablePointer<ProtectedDataState>
  private let imageLinks: UnsafeMutableBufferPointer<UInt32>
  private let processLinks: UnsafeMutableBufferPointer<UInt32>
  private let writers: UnsafeMutableBufferPointer<GatedWriter>
  private let open: UnsafeMutableBufferPointer<Int>

  /// Protected data for `imageCapacity` loaded image instances,
  /// `processCapacity` processes and the resource directory `resources`,
  /// in pages under `key`. Nil when the machine does not have that key, a
  /// capacity is zero, the directory does not fit in one host page, or
  /// the host cannot provide the pages.
  public init?(
    machine: HostedMachine, key: Int, imageCapacity: Int, processCapacity: Int,
    resources layout: ResourceRightsDirectoryLayout
  ) {
    let word = MemoryLayout<UInt64>.size
    guard let probe = HostedKeyedMemory(machine: machine, pageCount: 1, key: key),
      let tables = ProtectedDataLayout(
        imageCapacity: imageCapacity, processCapacity: processCapacity,
        pageWordCount: probe.pageBytes / word),
      let memory = HostedKeyedMemory(
        machine: machine, pageCount: tables.wordCount / tables.pageWordCount, key: key)
    else { return nil }
    let state = UnsafeMutablePointer<ProtectedDataState>.allocate(capacity: 1)
    let imageLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: imageCapacity)
    let processLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: processCapacity)
    let writers = UnsafeMutableBufferPointer<GatedWriter>.allocate(capacity: machine.cpuCount)
    let open = UnsafeMutableBufferPointer<Int>.allocate(capacity: machine.cpuCount)
    guard let port = HostedKeyedProtectedPort(memory: memory, open: open),
      let kernel = KernelProtectedData(
        port: port, resources: layout, state: state, imageLinks: imageLinks,
        processLinks: processLinks, writers: writers)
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
    self.key = port.hardware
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


  /// Loads the calling CPU's register with the key readable and not
  /// writable. False when the caller executes for no CPU.
  @discardableResult
  public func closeKeyOnThisCPU() -> Bool { key.closeWrites() }
}

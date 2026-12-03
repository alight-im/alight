import KCore
import TarwinSecurity

/// What an architecture gives the kernel for its protected data (Tarwin.md
/// section 25.2.1): a run of 64-bit words in pages the kernel maps
/// read-only, and for each CPU one writable alias of one of those pages at a
/// time (or a permission overlay or protection key opened for it).
///
/// Words are numbered from the start of the run, which is page-aligned.
public protocol ProtectedMemoryPort {
  associatedtype InterruptState
  /// CPUs that can run kernel code on this machine. Never changes.
  var cpuCount: Int { get }
  /// 64-bit words in one protected page.
  var pageWordCount: Int { get }
  /// Words in the run.
  var wordCount: Int { get }
  /// The CPU the caller runs on, below `cpuCount`. Asked with interrupts
  /// masked, so the answer holds until they are restored. Nil when the
  /// caller runs on no CPU of the machine.
  func currentCPU() -> Int?
  func maskInterrupts() -> InterruptState
  func restoreInterrupts(_ state: InterruptState)
  /// One turn of a spin wait.
  func spinPause()
  /// Read a word through the read-only mapping. Zero outside the run.
  func load(_ word: Int) -> UInt64
  /// Open the calling CPU's writable alias for the page holding `word`.
  func openAlias(forWord word: Int) -> Bool
  /// Write a word through the calling CPU's open alias; false when the
  /// word is not in the page the alias is open for.
  func store(_ word: Int, _ value: UInt64) -> Bool
  func closeAlias() -> Bool
}

/// The kernel memory a `KernelProtectedData` works in besides the protected
/// pages: the store lock, the tables' free chains and whether an alias was
/// left open. None of it is authority (see `ProtectedRecordTables`).
public struct ProtectedDataState: ~Copyable {
  let lock = RawSpinLock()
  /// One more than the CPU holding `lock`; zero when it is free.
  let owner = KernelAtomicUInt64(0)
  let aliasLeftOpen = KernelAtomicUInt64(0)
  var codeSigning: ProtectedCodeSigningTable
  var entitlements: ProtectedEntitlementTable

  init(codeSigning: consuming ProtectedCodeSigningTable, entitlements: consuming ProtectedEntitlementTable) {
    self.codeSigning = codeSigning
    self.entitlements = entitlements
  }
}

/// One record table's words within a port's run, as the tables of
/// TarwinSecurity address them.
public struct KernelProtectedRecordPages<Port: ProtectedMemoryPort>: ProtectedRecordPages {
  let port: Port
  let state: UnsafeMutablePointer<ProtectedDataState>
  /// The port's number for word 0.
  public let firstWord: Int
  public let wordCount: Int

  private func word(_ index: Int) -> Int? {
    guard index >= 0, index < wordCount else { return nil }
    return firstWord + index
  }

  /// Zero for a word outside the table: an unused record, which grants
  /// nothing.
  public func load(_ index: Int) -> UInt64 {
    guard let word = word(index) else { return 0 }
    return port.load(word)
  }

  public func maskInterrupts() -> Port.InterruptState { port.maskInterrupts() }

  public func openAlias(forWord index: Int) -> Bool {
    guard state.pointee.aliasLeftOpen.loadAcquire() == 0, let word = word(index) else {
      return false
    }
    return port.openAlias(forWord: word)
  }

  public func store(_ index: Int, _ value: UInt64) -> Bool {
    guard let word = word(index) else { return false }
    return port.store(word, value)
  }

  public func closeAlias() -> Bool {
    if port.closeAlias() { return true }
    // The gated writer does not restore interrupts after this.
    state.pointee.aliasLeftOpen.storeRelease(1)
    return false
  }

  public func unmaskInterrupts(_ state: Port.InterruptState) { port.restoreInterrupts(state) }
}

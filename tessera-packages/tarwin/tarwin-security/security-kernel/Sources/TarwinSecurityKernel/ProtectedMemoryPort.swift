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
  /// Whether this mechanism needs exact-once machine activation evidence
  /// before user code runs. Protection keys and permission overlays have a
  /// register/overlay installation proof; the per-CPU translation alias does
  /// not. Machine boot composition uses this to require, rather than merely
  /// permit, activation backing for the mechanism the port actually uses.
  var requiresProtectionKeyAdmission: Bool { get }
  /// The protected run through its read-only mapping when the port can
  /// prove that contiguous range, or nil when it cannot. Compositions use
  /// the range only for memory-overlap proofs before copying externally
  /// supplied bytes into protected storage; being unable to produce it is
  /// valid for a port but fails closed for those compositions.
  var protectedRunBytes: UnsafeRawBufferPointer? { get }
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
  /// False means the gate's write is refused; it does not by itself prove
  /// that no part of the architecture's opening mechanism changed state.
  func openAlias(forWord word: Int) -> Bool
  /// Put the opening mechanism back into its certainly-closed state after
  /// `openAlias` returned false. True means either the failed open never
  /// touched the mechanism or every uncertain change was withdrawn. False
  /// is fatal protected-data evidence: a writable alias or key may remain.
  /// Implementations must not close an alias that was already open before
  /// the failed call, since that alias belongs to the outer write using it.
  func settleOpenFailure(forWord word: Int) -> Bool
  /// Write a word through the calling CPU's open alias; false when the
  /// word is not in the page the alias is open for.
  func store(_ word: Int, _ value: UInt64) -> Bool
  func closeAlias() -> Bool
}

extension ProtectedMemoryPort {
  /// Ports whose memory representation cannot prove a contiguous read-only
  /// range do not invent one. Copying compositions refuse rather than
  /// guessing whether their input aliases protected storage.
  public var protectedRunBytes: UnsafeRawBufferPointer? { nil }

  /// The architectural per-page alias needs no machine-wide register
  /// activation proof. Ports that implement a protection key or permission
  /// overlay must override this default; machine boot treats omitted
  /// activation backing for them as refusal rather than degraded admission.
  public var requiresProtectionKeyAdmission: Bool { false }

  /// A port that does not document and implement its exact failed-open
  /// withdrawal cannot prove the mechanism closed. Failing closed here is
  /// deliberate: an unknown port never turns that uncertainty into a
  /// retryable open refusal beside a possibly writable alias.
  public func settleOpenFailure(forWord word: Int) -> Bool { false }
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
    guard state.pointee.aliasLeftOpen.loadAcquire() == 0, let word = word(index),
      let cpu = port.currentCPU(), cpu >= 0, cpu < port.cpuCount
    else {
      return false
    }
    if port.openAlias(forWord: word) { return true }
    // A false open is not enough evidence on hardware-backed ports: the
    // architecture may have published part of the opening mechanism before
    // discovering the failure. Settle it now, while this CPU is still the
    // one the failed open ran on and before interrupts can be restored.
    if !port.settleOpenFailure(forWord: word) {
      state.pointee.aliasLeftOpen.storeRelease(1)
    }
    return false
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

  public func unmaskInterrupts(_ state: Port.InterruptState) {
    // The writer treats a failed open as an ordinary refusal. When settling
    // that open failed, ordinary execution must nevertheless never resume
    // beside a writable alias or key of uncertain state.
    guard self.state.pointee.aliasLeftOpen.loadAcquire() == 0 else { return }
    port.restoreInterrupts(state)
  }
}

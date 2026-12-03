import KCore
import TarwinArchHostedMachine
import TarwinSecurity

/// What every gated store into one machine's protected data shares: the lock
/// that orders stores from different CPUs, and whether an alias was ever left
/// open.
final class HostedProtectedGate: @unchecked Sendable {
  let machine: HostedMachine
  private let lock = RawSpinLock()
  private let failed = KernelAtomicUInt64(0)

  init(machine: HostedMachine) { self.machine = machine }

  /// True once a writable alias could not be closed. Section 25.2.1 lets
  /// nothing run beside an open alias, so from then on no store is made.
  var aliasLeftOpen: Bool { failed.loadAcquire() != 0 }

  func recordAliasLeftOpen() { failed.storeRelease(1) }

  /// Taken with ordinary interrupts already masked on the calling CPU.
  func acquire() { lock.lock(pause: hostedSpinPause) }
  func release() { lock.unlock() }
}

/// A run of protected words on the hosted machine, as the record tables of
/// TarwinSecurity address them: read through the kernel's read-only view,
/// stored only through the calling CPU's alias (`HostedProtectedMemory`).
///
/// A value made by `HostedProtectedData.withImageRecord` also takes the
/// store lock for the length of each gated store, so that a store made by a
/// page-in is ordered with the table's own.
public struct HostedProtectedRecordPages: ProtectedRecordPages, Sendable {
  let gate: HostedProtectedGate
  public let memory: HostedProtectedMemory
  /// Byte offset of word 0 in `memory`.
  public let firstByte: Int
  public let wordCount: Int
  let ordersStores: Bool

  private func offset(_ index: Int) -> Int? {
    guard index >= 0, index < wordCount else { return nil }
    return firstByte + index * MemoryLayout<UInt64>.size
  }

  /// Zero for a word outside the run: an unused record, which grants
  /// nothing.
  public func load(_ index: Int) -> UInt64 {
    guard let offset = offset(index) else { return 0 }
    return memory.loadWord(at: offset) ?? 0
  }

  public func maskInterrupts() -> UInt64 {
    let state = gate.machine.maskInterrupts()
    if ordersStores { gate.acquire() }
    return state
  }

  public func openAlias(forWord index: Int) -> Bool {
    guard !gate.aliasLeftOpen, let offset = offset(index) else { return false }
    return memory.openAlias(containing: offset) != nil
  }

  public func store(_ index: Int, _ value: UInt64) -> Bool {
    guard let offset = offset(index) else { return false }
    return memory.storeWord(value, at: offset)
  }

  public func closeAlias() -> Bool {
    if memory.closeAlias() { return true }
    // The gated writer does not restore interrupts after this: the CPU stays
    // masked. Other CPUs must not wait for it for ever, and must not store.
    gate.recordAliasLeftOpen()
    if ordersStores { gate.release() }
    return false
  }

  public func unmaskInterrupts(_ state: UInt64) {
    if ordersStores { gate.release() }
    gate.machine.restoreInterrupts(state)
  }
}

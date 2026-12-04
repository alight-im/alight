/// Zawrs wait-on-reservation-store operations (Tarwin sections 12.7 and
/// 26.1). A wake word is the first doubleword of a naturally aligned 64-byte
/// block owned by the memory composition. Za64rs keeps that whole block
/// inside the architectural reservation-set bound; keeping every other byte
/// of it unused means an unrelated write cannot end a wait early. The word
/// is a wrapping generation counter: a producer signals by atomically
/// advancing it, never by an ordinary store whose ordering a waiter cannot
/// rely on.
public enum Rv64StoreWaitTimeout: UInt64, Sendable {
  /// `wrs.sto`: end after the implementation's short timeout even when the
  /// reservation survives. This is the ordinary idle-loop form because it
  /// bounds the wait where firmware or hardware drops a wakeup reason the
  /// reservation cannot name.
  case shortTimeout = 0
  /// `wrs.nto`: no short timeout. The instruction may still complete early
  /// for any implementation reason and ends for a pending interrupt even
  /// while interrupts are masked.
  case noTimeout = 1
}

/// How one wait-on-store call ended. The architectural instruction never
/// reports why it completed, so `.woke` means only that control returned:
/// the caller reloads the word and re-evaluates its own run conditions.
public enum Rv64StoreWaitOutcome: UInt8, Equatable, Sendable {
  /// Nothing ran: the word address was invalid or the caller entered with
  /// supervisor interrupts unmasked.
  case refused = 0
  /// The reservation-establishing load already saw a generation different
  /// from the caller's expectation, so no wait was needed.
  case signalled = 1
  /// The wait instruction completed. This can mean a store to the wake
  /// word, a pending interrupt, the short timeout or an implementation's
  /// early completion.
  case woke = 2
}

/// Whether `address` can hold the reserved wake block. It must be canonical
/// kernel memory and naturally aligned to the complete 64-byte reservation
/// bound. Requiring the aligned block, rather than merely an aligned
/// doubleword, is deliberate: it is the memory composition's proof that no
/// unrelated write shares the reservation set and every wake remains a wake
/// for this word alone.
@_semantics("tarwin.context.any")
public func rv64StoreWaitBlockValid(_ address: UInt64, sv57: Bool) -> Bool {
  address & 63 == 0 && address <= UInt64.max - 63
    && rvCanonicalKernelAddress(address, sv57: sv57)
    && rvCanonicalKernelAddress(address + 63, sv57: sv57)
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_store_wait_load") private func storeWaitLoadAssembly(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_store_wait_signal") private func storeWaitSignalAssembly(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_store_wait") private func storeWaitAssembly(
    _ address: UInt64, _ expected: UInt64, _ timeout: UInt64
  ) -> UInt64

  /// Read a wake-word generation with acquire ordering. Nil means the
  /// address cannot hold the validated reservation block. A caller normally
  /// reads the word once before deciding no work exists, then passes that
  /// generation to `rv64WaitForStore` while still interrupt-masked.
  @_semantics("tarwin.context.any")
  public func rv64LoadStoreWaitWord(_ address: UInt64, sv57: Bool = false) -> UInt64? {
    guard rv64StoreWaitBlockValid(address, sv57: sv57) else { return nil }
    return storeWaitLoadAssembly(address)
  }

  /// Advance a wake word and return its new generation. The atomic read-modify-
  /// write is release/acquire ordered and invalidates the reservation of every
  /// hart waiting on the word. Nil means the address cannot hold the validated
  /// reservation block.
  @_semantics("tarwin.context.any")
  public func rv64SignalStoreWait(_ address: UInt64, sv57: Bool = false) -> UInt64? {
    guard rv64StoreWaitBlockValid(address, sv57: sv57) else { return nil }
    return storeWaitSignalAssembly(address)
  }

  /// Wait until `address` no longer holds `expected`, an interrupt is
  /// pending, or the chosen architectural wait ends early.
  ///
  /// The caller enters with supervisor interrupts masked after deciding no
  /// work exists. That ordering closes the lost-wake race: a signal before
  /// the reservation-establishing load changes the generation the load sees;
  /// a signal after it invalidates the reservation before or during the wait.
  /// Interrupts stay masked across the call, so an interrupt that ends the
  /// wait remains pending and the idle loop inspects its conditions before
  /// any handler runs. `.refused` means this entry discipline or the block
  /// validation failed and no instruction ran.
  @_semantics("tarwin.context.any")
  public func rv64WaitForStore(
    address: UInt64, expected: UInt64,
    timeout: Rv64StoreWaitTimeout = .shortTimeout,
    sv57: Bool = false
  ) -> Rv64StoreWaitOutcome {
    guard rv64StoreWaitBlockValid(address, sv57: sv57), !rv64InterruptsUnmasked()
    else { return .refused }
    switch storeWaitAssembly(address, expected, timeout.rawValue) {
    case 1: return .signalled
    default: return .woke
    }
  }
#endif

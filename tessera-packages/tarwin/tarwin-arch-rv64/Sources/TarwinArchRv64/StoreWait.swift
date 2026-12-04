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

/// One hart's wake word, alone in the complete architectural reservation
/// block. The value object carries the validated address and translation
/// mode so an idle caller cannot accidentally pass an unaligned doubleword,
/// a user address or a block of the other address mode to the primitives.
/// The backing remains caller-owned pinned kernel memory: the object is a
/// proof of layout, never ownership of the bytes.
@safe public struct Rv64IdleWakeWord: Equatable, @unchecked Sendable {
  /// Virtual address of the generation word; the remaining 56 bytes of its
  /// reservation block stay unused.
  public let address: UInt64
  /// Whether the kernel half is Sv57. This is part of the proof because an
  /// address canonical in one mode is not necessarily kernel memory in the
  /// other.
  public let sv57: Bool

  /// Bytes of the reserved block. Za64rs is mandatory in rv64.base, so this
  /// is not implementation discovery: it is the architectural upper bound
  /// the wake-word layout is required to keep exclusive.
  public static let blockBytes = 64

  /// Validate and zero one caller-owned block. Nil unless its first 64
  /// bytes are a complete naturally aligned canonical kernel reservation
  /// block and `bytes` covers them. The caller keeps every byte after those
  /// 64 unused as well when the allocation is larger; ordinary neighboring
  /// writes inside a reservation set may end waits early and degrade idle
  /// wake quality. Initialization happens once for a wake word; additional
  /// harts use `init(existing:bytes:sv57:)`, which proves the same layout
  /// without resetting the generation they are waiting on.
  // Invariant: The caller of this `@unsafe` initializer vouches that
  // `storage` names `bytes` writable pinned kernel bytes for as long as the
  // value exists and that no unrelated object shares the first reservation
  // block. The guard proved the 64 bytes written here are inside it.
  @_semantics("tarwin.context.any")
  @unsafe public init?(storage: UnsafeMutableRawPointer, bytes: Int, sv57: Bool = false) {
    guard let word = unsafe Self(existing: storage, bytes: bytes, sv57: sv57)
    else { return nil }
    var offset = 0
    while offset < Self.blockBytes {
      unsafe storage.storeBytes(of: 0, toByteOffset: offset, as: UInt8.self)
      offset += 1
    }
    self = word
  }

  /// Adopt the layout proof of an already initialized wake word without
  /// writing it. This is the form other harts use: rezeroing the line while
  /// one hart is waiting could erase the very generation evidence the wait
  /// protocol is meant to preserve. It does not transfer ownership of the
  /// backing, which remains the composition's pinned kernel allocation.
  // Invariant: The caller of this `@unsafe` initializer vouches for the
  // backing exactly as the zeroing initializer does. This initializer reads
  // only the validated pointer value and writes nothing.
  @_semantics("tarwin.context.any")
  @unsafe public init?(existing storage: UnsafeMutableRawPointer, bytes: Int, sv57: Bool = false) {
    let address = UInt64(UInt(bitPattern: storage))
    guard bytes >= Self.blockBytes, rv64StoreWaitBlockValid(address, sv57: sv57)
    else { return nil }
    self.address = address
    self.sv57 = sv57
  }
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

  extension Rv64IdleWakeWord {
    /// Read the generation with the acquire ordering of the reservation-
    /// establishing primitive. The initializer's proof makes the primitive's
    /// nil refusal unreachable, so the optional stays inside this wrapper.
    @_semantics("tarwin.context.any")
    public func load() -> UInt64 {
      guard let value = rv64LoadStoreWaitWord(address, sv57: sv57) else {
        preconditionFailure("validated rv64 wake word refused by its primitive")
      }
      return value
    }

    /// Atomically advance the generation, publishing the producer's prior
    /// work before the reservation-invalidation store and returning the new
    /// generation.
    @_semantics("tarwin.context.any")
    public func signal() -> UInt64 {
      guard let value = rv64SignalStoreWait(address, sv57: sv57) else {
        preconditionFailure("validated rv64 wake word refused by its primitive")
      }
      return value
    }

    /// Wait until this word no longer holds `expected`, an interrupt is
    /// pending, or the chosen architectural wait ends early. Interrupt entry
    /// discipline is exactly `rv64WaitForStore`'s.
    @_semantics("tarwin.context.any")
    public func wait(
      expected: UInt64, timeout: Rv64StoreWaitTimeout = .shortTimeout
    ) -> Rv64StoreWaitOutcome {
      rv64WaitForStore(address: address, expected: expected, timeout: timeout, sv57: sv57)
    }
  }
#endif

import Builtin

/// An atomic raw-pointer word for pinned kernel objects. It stores exactly one
/// machine word and uses the same hardware atomic ordering operations as
/// `KernelAtomicUInt64`; nil is represented by zero. The pointer value carries
/// no ownership: object lifetime, pinning and type identity remain invariants
/// of the object/package using the atomic slot.
///
/// Tarwin targets are 64-bit, so every user or kernel pointer fits in UInt64.
@frozen
@_rawLayout(like: UInt64)
public struct KernelAtomicRawPointer: ~Copyable, @unchecked Sendable {
  // Invariant: `self` is the raw-layout storage of exactly one 64-bit word,
  // written here before anything else can observe the cell.
  @_semantics("tarwin.context.any")
  public init(_ initialValue: UnsafeMutableRawPointer? = nil) {
    unsafe UnsafeMutablePointer<UInt64>(Builtin.addressOfRawLayout(self))
      .initialize(to: Self.bits(initialValue))
  }

  // Invariant: Converts a pointer to its address bits; nothing is dereferenced.
  @_semantics("tarwin.context.any")
  private static func bits(_ pointer: UnsafeMutableRawPointer?) -> UInt64 {
    guard let pointer = unsafe pointer else { return 0 }
    return UInt64(UInt(bitPattern: pointer))
  }

  // Invariant: Rebuilds a pointer from address bits a caller stored in this
  // cell. The cell conveys no ownership: whoever dereferences the result holds
  // the lifetime proof, as the type's documentation requires.
  @_semantics("tarwin.context.any")
  private static func pointer(_ bits: UInt64) -> UnsafeMutableRawPointer? {
    unsafe UnsafeMutableRawPointer(bitPattern: UInt(bits))
  }

  @_semantics("tarwin.context.any")
  private borrowing func rawAddress() -> Builtin.RawPointer {
    Builtin.addressOfRawLayout(self)
  }

  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func loadRelaxed() -> UnsafeMutableRawPointer? {
    unsafe Self.pointer(UInt64(Builtin.atomicload_monotonic_Int64(rawAddress())))
  }

  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func loadAcquire() -> UnsafeMutableRawPointer? {
    unsafe Self.pointer(UInt64(Builtin.atomicload_acquire_Int64(rawAddress())))
  }

  /// Load in the architecture's total seq-cst order.
  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func loadSeqCst() -> UnsafeMutableRawPointer? {
    unsafe Self.pointer(UInt64(Builtin.atomicload_seqcst_Int64(rawAddress())))
  }

  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func storeRelaxed(_ desired: UnsafeMutableRawPointer?) {
    unsafe Builtin.atomicstore_monotonic_Int64(rawAddress(), Self.bits(desired)._value)
  }

  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func storeRelease(_ desired: UnsafeMutableRawPointer?) {
    unsafe Builtin.atomicstore_release_Int64(rawAddress(), Self.bits(desired)._value)
  }

  /// Store in the architecture's total seq-cst order.
  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func storeSeqCst(_ desired: UnsafeMutableRawPointer?) {
    unsafe Builtin.atomicstore_seqcst_Int64(rawAddress(), Self.bits(desired)._value)
  }

  /// Atomically exchange the pointer and return the previous value with no
  /// publication or acquisition edge of its own. Use only when surrounding
  /// atomic ordering already carries the state machine's proof.
  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeRelaxed(
    _ desired: UnsafeMutableRawPointer?
  ) -> UnsafeMutableRawPointer? {
    unsafe Self.pointer(
      UInt64(Builtin.atomicrmw_xchg_monotonic_Int64(rawAddress(), Self.bits(desired)._value)))
  }

  /// Atomically exchange the pointer and return the previous value with
  /// acquisition ordering: the caller observes everything published with the
  /// value it takes.
  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeAcquire(
    _ desired: UnsafeMutableRawPointer?
  ) -> UnsafeMutableRawPointer? {
    unsafe Self.pointer(
      UInt64(Builtin.atomicrmw_xchg_acquire_Int64(rawAddress(), Self.bits(desired)._value)))
  }

  /// Atomically exchange the pointer and return the previous value. Release
  /// ordering publishes all initialization performed before the exchange.
  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeRelease(
    _ desired: UnsafeMutableRawPointer?
  ) -> UnsafeMutableRawPointer? {
    unsafe Self.pointer(
      UInt64(Builtin.atomicrmw_xchg_release_Int64(rawAddress(), Self.bits(desired)._value)))
  }

  /// Atomically exchange the pointer and return the previous value, with
  /// acq_rel ordering: the caller both publishes what it initialized before
  /// the exchange and observes everything published with the value it takes.
  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeAcqRel(
    _ desired: UnsafeMutableRawPointer?
  ) -> UnsafeMutableRawPointer? {
    unsafe Self.pointer(
      UInt64(Builtin.atomicrmw_xchg_acqrel_Int64(rawAddress(), Self.bits(desired)._value)))
  }

  /// Atomically exchange the pointer in the architecture's total seq-cst
  /// order, for state machines whose independent atomics must share one order.
  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeSeqCst(
    _ desired: UnsafeMutableRawPointer?
  ) -> UnsafeMutableRawPointer? {
    unsafe Self.pointer(
      UInt64(Builtin.atomicrmw_xchg_seqcst_Int64(rawAddress(), Self.bits(desired)._value)))
  }

  /// Strong compare-and-exchange with no ordering edge, for transitions
  /// whose publication and acquisition are carried elsewhere.
  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeRelaxed(
    expected: UnsafeMutableRawPointer?, desired: UnsafeMutableRawPointer?
  ) -> (exchanged: Bool, original: UnsafeMutableRawPointer?) {
    let (old, won) = unsafe Builtin.cmpxchg_monotonic_monotonic_Int64(
      rawAddress(), Self.bits(expected)._value, Self.bits(desired)._value)
    return unsafe (Bool(won), Self.pointer(UInt64(old)))
  }

  /// Strong compare-and-exchange with release success ordering. Failure is
  /// unordered because the caller receives no ownership in that case.
  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeRelease(
    expected: UnsafeMutableRawPointer?, desired: UnsafeMutableRawPointer?
  ) -> (exchanged: Bool, original: UnsafeMutableRawPointer?) {
    let (old, won) = unsafe Builtin.cmpxchg_release_monotonic_Int64(
      rawAddress(), Self.bits(expected)._value, Self.bits(desired)._value)
    return unsafe (Bool(won), Self.pointer(UInt64(old)))
  }

  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeAcquire(
    expected: UnsafeMutableRawPointer?, desired: UnsafeMutableRawPointer?
  ) -> (exchanged: Bool, original: UnsafeMutableRawPointer?) {
    let (old, won) = unsafe Builtin.cmpxchg_acquire_acquire_Int64(
      rawAddress(), Self.bits(expected)._value, Self.bits(desired)._value)
    return unsafe (Bool(won), Self.pointer(UInt64(old)))
  }

  /// Strong compare-and-exchange with acq_rel success ordering and acquire
  /// failure ordering, for ownership-transfer state machines.
  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeAcqRel(
    expected: UnsafeMutableRawPointer?, desired: UnsafeMutableRawPointer?
  ) -> (exchanged: Bool, original: UnsafeMutableRawPointer?) {
    let (old, won) = unsafe Builtin.cmpxchg_acqrel_acquire_Int64(
      rawAddress(), Self.bits(expected)._value, Self.bits(desired)._value)
    return unsafe (Bool(won), Self.pointer(UInt64(old)))
  }

  /// Strong compare-and-exchange in the architecture's total seq-cst order.
  // Invariant: `rawAddress()` is this cell's own storage word, alive while
  // `self` is borrowed, and is touched only through atomic builtins; the
  // pointer value moved in or out is never dereferenced here.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeSeqCst(
    expected: UnsafeMutableRawPointer?, desired: UnsafeMutableRawPointer?
  ) -> (exchanged: Bool, original: UnsafeMutableRawPointer?) {
    let (old, won) = unsafe Builtin.cmpxchg_seqcst_seqcst_Int64(
      rawAddress(), Self.bits(expected)._value, Self.bits(desired)._value)
    return unsafe (Bool(won), Self.pointer(UInt64(old)))
  }
}

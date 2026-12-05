import Builtin

/// A 32-bit atomic word implemented directly with compiler atomic operations.
/// Unlike the host Synchronization module this has no runtime-library dependency:
/// every operation lowers to the target processor's atomic instruction sequence.
/// The value is raw storage so it can be embedded in fixed, pinned kernel records.
@frozen
@_rawLayout(like: UInt32)
public struct KernelAtomicUInt32: ~Copyable, @unchecked Sendable {
  // Invariant: `self` is the raw-layout storage of exactly one word of this
  // width, written here before anything else can observe the cell.
  @_semantics("tarwin.context.any")
  public init(_ initialValue: UInt32) {
    unsafe UnsafeMutablePointer<UInt32>(Builtin.addressOfRawLayout(self)).initialize(
      to: initialValue)
  }

  @_semantics("tarwin.context.any")
  private borrowing func rawAddress() -> Builtin.RawPointer {
    Builtin.addressOfRawLayout(self)
  }

  @_semantics("tarwin.context.any")
  public borrowing func loadRelaxed() -> UInt32 {
    UInt32(Builtin.atomicload_monotonic_Int32(rawAddress()))
  }

  @_semantics("tarwin.context.any")
  public borrowing func loadAcquire() -> UInt32 {
    UInt32(Builtin.atomicload_acquire_Int32(rawAddress()))
  }

  /// Load in the architecture's total seq-cst order.
  @_semantics("tarwin.context.any")
  public borrowing func loadSeqCst() -> UInt32 {
    UInt32(Builtin.atomicload_seqcst_Int32(rawAddress()))
  }

  @_semantics("tarwin.context.any")
  public borrowing func storeRelaxed(_ desired: UInt32) {
    Builtin.atomicstore_monotonic_Int32(rawAddress(), desired._value)
  }

  @_semantics("tarwin.context.any")
  public borrowing func storeRelease(_ desired: UInt32) {
    Builtin.atomicstore_release_Int32(rawAddress(), desired._value)
  }

  /// Store in the architecture's total seq-cst order.
  @_semantics("tarwin.context.any")
  public borrowing func storeSeqCst(_ desired: UInt32) {
    Builtin.atomicstore_seqcst_Int32(rawAddress(), desired._value)
  }

  /// Exchange with no publication or acquisition edge of its own. Use only
  /// when surrounding atomic ordering already carries the state machine's
  /// proof.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeRelaxed(_ desired: UInt32) -> UInt32 {
    UInt32(Builtin.atomicrmw_xchg_monotonic_Int32(rawAddress(), desired._value))
  }

  /// Exchange with acquisition ordering: the caller observes everything
  /// published with the value it takes.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeAcquire(_ desired: UInt32) -> UInt32 {
    UInt32(Builtin.atomicrmw_xchg_acquire_Int32(rawAddress(), desired._value))
  }

  /// Exchange with acq_rel ordering: the caller both publishes what it
  /// initialized before the exchange and observes everything published with
  /// the value it takes.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeAcqRel(_ desired: UInt32) -> UInt32 {
    UInt32(Builtin.atomicrmw_xchg_acqrel_Int32(rawAddress(), desired._value))
  }

  @_semantics("tarwin.context.any")
  public borrowing func exchangeRelease(_ desired: UInt32) -> UInt32 {
    UInt32(Builtin.atomicrmw_xchg_release_Int32(rawAddress(), desired._value))
  }

  /// Exchange in the architecture's total seq-cst order.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeSeqCst(_ desired: UInt32) -> UInt32 {
    UInt32(Builtin.atomicrmw_xchg_seqcst_Int32(rawAddress(), desired._value))
  }

  /// Strong compare-and-exchange with no ordering edge. It is for state
  /// transitions whose publication and acquisition are carried by other
  /// ordered atomics or fences.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeRelaxed(
    expected: UInt32, desired: UInt32
  ) -> (exchanged: Bool, original: UInt32) {
    let (old, won) = Builtin.cmpxchg_monotonic_monotonic_Int32(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt32(old))
  }

  /// Strong compare-and-exchange with release success ordering. Failure is
  /// unordered because the caller receives no ownership in that case.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeRelease(
    expected: UInt32, desired: UInt32
  ) -> (exchanged: Bool, original: UInt32) {
    let (old, won) = Builtin.cmpxchg_release_monotonic_Int32(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt32(old))
  }

  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeAcquire(
    expected: UInt32, desired: UInt32
  ) -> (exchanged: Bool, original: UInt32) {
    let (old, won) = Builtin.cmpxchg_acquire_acquire_Int32(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt32(old))
  }

  /// Strong compare-and-exchange with acq_rel success ordering and acquire
  /// failure ordering. It publishes and acquires ownership in one transition.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeAcqRel(
    expected: UInt32, desired: UInt32
  ) -> (exchanged: Bool, original: UInt32) {
    let (old, won) = Builtin.cmpxchg_acqrel_acquire_Int32(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt32(old))
  }

  /// Strong compare-and-exchange with the architecture's total seq-cst order.
  /// Use this for state machines whose ordering cannot be decomposed safely
  /// into one-way acquire or release edges.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeSeqCst(
    expected: UInt32, desired: UInt32
  ) -> (exchanged: Bool, original: UInt32) {
    let (old, won) = Builtin.cmpxchg_seqcst_seqcst_Int32(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt32(old))
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingAddRelaxed(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_add_monotonic_Int32(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingAddAcquire(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_add_acquire_Int32(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingAddRelease(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_add_release_Int32(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingAddAcqRel(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_add_acqrel_Int32(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  /// Add in the architecture's total seq-cst order. Multiword lost-wakeup
  /// protocols use this when the publication order of independent atomics,
  /// not just data dependency ordering, is part of their correctness proof.
  @_semantics("tarwin.context.any")
  public borrowing func wrappingAddSeqCst(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_add_seqcst_Int32(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingSubRelaxed(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_sub_monotonic_Int32(rawAddress(), operand._value))
    return (old, old &- operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingSubAcquire(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_sub_acquire_Int32(rawAddress(), operand._value))
    return (old, old &- operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingSubRelease(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_sub_release_Int32(rawAddress(), operand._value))
    return (old, old &- operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingSubAcqRel(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_sub_acqrel_Int32(rawAddress(), operand._value))
    return (old, old &- operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingSubSeqCst(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_sub_seqcst_Int32(rawAddress(), operand._value))
    return (old, old &- operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseAndRelaxed(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_and_monotonic_Int32(rawAddress(), operand._value))
    return (old, old & operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseAndAcquire(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_and_acquire_Int32(rawAddress(), operand._value))
    return (old, old & operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseAndRelease(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_and_release_Int32(rawAddress(), operand._value))
    return (old, old & operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseAndAcqRel(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_and_acqrel_Int32(rawAddress(), operand._value))
    return (old, old & operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseAndSeqCst(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_and_seqcst_Int32(rawAddress(), operand._value))
    return (old, old & operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseOrRelaxed(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_or_monotonic_Int32(rawAddress(), operand._value))
    return (old, old | operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseOrAcquire(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_or_acquire_Int32(rawAddress(), operand._value))
    return (old, old | operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseOrRelease(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_or_release_Int32(rawAddress(), operand._value))
    return (old, old | operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseOrAcqRel(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_or_acqrel_Int32(rawAddress(), operand._value))
    return (old, old | operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseOrSeqCst(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_or_seqcst_Int32(rawAddress(), operand._value))
    return (old, old | operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseXorRelaxed(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_xor_monotonic_Int32(rawAddress(), operand._value))
    return (old, old ^ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseXorAcquire(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_xor_acquire_Int32(rawAddress(), operand._value))
    return (old, old ^ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseXorRelease(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_xor_release_Int32(rawAddress(), operand._value))
    return (old, old ^ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseXorAcqRel(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_xor_acqrel_Int32(rawAddress(), operand._value))
    return (old, old ^ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseXorSeqCst(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_xor_seqcst_Int32(rawAddress(), operand._value))
    return (old, old ^ operand)
  }

}

/// A 64-bit atomic word implemented directly with compiler atomic operations.
/// It is suitable for counters, generation numbers and pointer-sized fields on
/// every Tarwin target; all supported targets are 64-bit.
@frozen
@_rawLayout(like: UInt64)
public struct KernelAtomicUInt64: ~Copyable, @unchecked Sendable {
  // Invariant: `self` is the raw-layout storage of exactly one word of this
  // width, written here before anything else can observe the cell.
  @_semantics("tarwin.context.any")
  public init(_ initialValue: UInt64) {
    unsafe UnsafeMutablePointer<UInt64>(Builtin.addressOfRawLayout(self)).initialize(
      to: initialValue)
  }

  @_semantics("tarwin.context.any")
  private borrowing func rawAddress() -> Builtin.RawPointer {
    Builtin.addressOfRawLayout(self)
  }

  @_semantics("tarwin.context.any")
  public borrowing func loadRelaxed() -> UInt64 {
    UInt64(Builtin.atomicload_monotonic_Int64(rawAddress()))
  }

  @_semantics("tarwin.context.any")
  public borrowing func loadAcquire() -> UInt64 {
    UInt64(Builtin.atomicload_acquire_Int64(rawAddress()))
  }

  /// Load in the architecture's total seq-cst order. Epoch enrollment and
  /// other multiword state machines use this when acquire/release ordering
  /// alone cannot order independent atomics against one another.
  @_semantics("tarwin.context.any")
  public borrowing func loadSeqCst() -> UInt64 {
    UInt64(Builtin.atomicload_seqcst_Int64(rawAddress()))
  }

  @_semantics("tarwin.context.any")
  public borrowing func storeRelaxed(_ desired: UInt64) {
    Builtin.atomicstore_monotonic_Int64(rawAddress(), desired._value)
  }

  @_semantics("tarwin.context.any")
  public borrowing func storeRelease(_ desired: UInt64) {
    Builtin.atomicstore_release_Int64(rawAddress(), desired._value)
  }

  /// Store in the architecture's total seq-cst order.
  @_semantics("tarwin.context.any")
  public borrowing func storeSeqCst(_ desired: UInt64) {
    Builtin.atomicstore_seqcst_Int64(rawAddress(), desired._value)
  }

  /// Exchange with no publication or acquisition edge of its own. Use only
  /// when surrounding atomic ordering already carries the state machine's
  /// proof.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeRelaxed(_ desired: UInt64) -> UInt64 {
    UInt64(Builtin.atomicrmw_xchg_monotonic_Int64(rawAddress(), desired._value))
  }

  /// Exchange with acquisition ordering: the caller observes everything
  /// published with the value it takes.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeAcquire(_ desired: UInt64) -> UInt64 {
    UInt64(Builtin.atomicrmw_xchg_acquire_Int64(rawAddress(), desired._value))
  }

  /// Exchange with acq_rel ordering: the caller both publishes what it
  /// initialized before the exchange and observes everything published with
  /// the value it takes.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeAcqRel(_ desired: UInt64) -> UInt64 {
    UInt64(Builtin.atomicrmw_xchg_acqrel_Int64(rawAddress(), desired._value))
  }

  @_semantics("tarwin.context.any")
  public borrowing func exchangeRelease(_ desired: UInt64) -> UInt64 {
    UInt64(Builtin.atomicrmw_xchg_release_Int64(rawAddress(), desired._value))
  }

  /// Exchange in the architecture's total seq-cst order.
  @_semantics("tarwin.context.any")
  public borrowing func exchangeSeqCst(_ desired: UInt64) -> UInt64 {
    UInt64(Builtin.atomicrmw_xchg_seqcst_Int64(rawAddress(), desired._value))
  }

  /// Strong compare-and-exchange with no ordering edge. It is for state
  /// transitions whose publication and acquisition are carried by other
  /// ordered atomics or fences.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeRelaxed(
    expected: UInt64, desired: UInt64
  ) -> (exchanged: Bool, original: UInt64) {
    let (old, won) = Builtin.cmpxchg_monotonic_monotonic_Int64(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt64(old))
  }

  /// Strong compare-and-exchange with release success ordering. Failure is
  /// unordered because the caller receives no ownership in that case.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeRelease(
    expected: UInt64, desired: UInt64
  ) -> (exchanged: Bool, original: UInt64) {
    let (old, won) = Builtin.cmpxchg_release_monotonic_Int64(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt64(old))
  }

  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeAcquire(
    expected: UInt64, desired: UInt64
  ) -> (exchanged: Bool, original: UInt64) {
    let (old, won) = Builtin.cmpxchg_acquire_acquire_Int64(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt64(old))
  }

  /// Strong compare-and-exchange with acq_rel success ordering and acquire
  /// failure ordering. It publishes and acquires ownership in one transition.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeAcqRel(
    expected: UInt64, desired: UInt64
  ) -> (exchanged: Bool, original: UInt64) {
    let (old, won) = Builtin.cmpxchg_acqrel_acquire_Int64(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt64(old))
  }

  /// Strong compare-and-exchange with the architecture's total seq-cst order.
  @_semantics("tarwin.context.any")
  public borrowing func compareExchangeSeqCst(
    expected: UInt64, desired: UInt64
  ) -> (exchanged: Bool, original: UInt64) {
    let (old, won) = Builtin.cmpxchg_seqcst_seqcst_Int64(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt64(old))
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingAddRelaxed(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_add_monotonic_Int64(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingAddAcquire(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_add_acquire_Int64(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingAddRelease(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_add_release_Int64(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingAddAcqRel(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_add_acqrel_Int64(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  /// Add in the architecture's total seq-cst order. Multiword lost-wakeup
  /// protocols use this when the publication order of independent atomics,
  /// not just data dependency ordering, is part of their correctness proof.
  @_semantics("tarwin.context.any")
  public borrowing func wrappingAddSeqCst(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_add_seqcst_Int64(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingSubRelaxed(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_sub_monotonic_Int64(rawAddress(), operand._value))
    return (old, old &- operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingSubAcquire(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_sub_acquire_Int64(rawAddress(), operand._value))
    return (old, old &- operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingSubRelease(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_sub_release_Int64(rawAddress(), operand._value))
    return (old, old &- operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingSubAcqRel(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_sub_acqrel_Int64(rawAddress(), operand._value))
    return (old, old &- operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func wrappingSubSeqCst(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_sub_seqcst_Int64(rawAddress(), operand._value))
    return (old, old &- operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseAndRelaxed(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_and_monotonic_Int64(rawAddress(), operand._value))
    return (old, old & operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseAndAcquire(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_and_acquire_Int64(rawAddress(), operand._value))
    return (old, old & operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseAndRelease(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_and_release_Int64(rawAddress(), operand._value))
    return (old, old & operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseAndAcqRel(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_and_acqrel_Int64(rawAddress(), operand._value))
    return (old, old & operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseAndSeqCst(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_and_seqcst_Int64(rawAddress(), operand._value))
    return (old, old & operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseOrRelaxed(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_or_monotonic_Int64(rawAddress(), operand._value))
    return (old, old | operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseOrAcquire(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_or_acquire_Int64(rawAddress(), operand._value))
    return (old, old | operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseOrRelease(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_or_release_Int64(rawAddress(), operand._value))
    return (old, old | operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseOrAcqRel(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_or_acqrel_Int64(rawAddress(), operand._value))
    return (old, old | operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseOrSeqCst(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_or_seqcst_Int64(rawAddress(), operand._value))
    return (old, old | operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseXorRelaxed(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_xor_monotonic_Int64(rawAddress(), operand._value))
    return (old, old ^ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseXorAcquire(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_xor_acquire_Int64(rawAddress(), operand._value))
    return (old, old ^ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseXorRelease(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_xor_release_Int64(rawAddress(), operand._value))
    return (old, old ^ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseXorAcqRel(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_xor_acqrel_Int64(rawAddress(), operand._value))
    return (old, old ^ operand)
  }

  @_semantics("tarwin.context.any")
  public borrowing func bitwiseXorSeqCst(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_xor_seqcst_Int64(rawAddress(), operand._value))
    return (old, old ^ operand)
  }

}

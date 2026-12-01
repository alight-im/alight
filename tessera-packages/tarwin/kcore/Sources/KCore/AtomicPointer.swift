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
  public init(_ initialValue: UnsafeMutableRawPointer? = nil) {
    UnsafeMutablePointer<UInt64>(Builtin.addressOfRawLayout(self))
      .initialize(to: Self.bits(initialValue))
  }

  private static func bits(_ pointer: UnsafeMutableRawPointer?) -> UInt64 {
    guard let pointer else { return 0 }
    return UInt64(UInt(bitPattern: pointer))
  }

  private static func pointer(_ bits: UInt64) -> UnsafeMutableRawPointer? {
    UnsafeMutableRawPointer(bitPattern: UInt(bits))
  }

  private borrowing func rawAddress() -> Builtin.RawPointer {
    Builtin.addressOfRawLayout(self)
  }

  public borrowing func loadRelaxed() -> UnsafeMutableRawPointer? {
    Self.pointer(UInt64(Builtin.atomicload_monotonic_Int64(rawAddress())))
  }

  public borrowing func loadAcquire() -> UnsafeMutableRawPointer? {
    Self.pointer(UInt64(Builtin.atomicload_acquire_Int64(rawAddress())))
  }

  public borrowing func storeRelaxed(_ desired: UnsafeMutableRawPointer?) {
    Builtin.atomicstore_monotonic_Int64(rawAddress(), Self.bits(desired)._value)
  }

  public borrowing func storeRelease(_ desired: UnsafeMutableRawPointer?) {
    Builtin.atomicstore_release_Int64(rawAddress(), Self.bits(desired)._value)
  }

  /// Atomically exchange the pointer and return the previous value. Release
  /// ordering publishes all initialization performed before the exchange.
  public borrowing func exchangeRelease(
    _ desired: UnsafeMutableRawPointer?
  ) -> UnsafeMutableRawPointer? {
    Self.pointer(
      UInt64(Builtin.atomicrmw_xchg_release_Int64(rawAddress(), Self.bits(desired)._value)))
  }

  public borrowing func compareExchangeAcquire(
    expected: UnsafeMutableRawPointer?, desired: UnsafeMutableRawPointer?
  ) -> (exchanged: Bool, original: UnsafeMutableRawPointer?) {
    let (old, won) = Builtin.cmpxchg_acquire_acquire_Int64(
      rawAddress(), Self.bits(expected)._value, Self.bits(desired)._value)
    return (Bool(won), Self.pointer(UInt64(old)))
  }

  /// Strong compare-and-exchange with acq_rel success ordering and acquire
  /// failure ordering, for ownership-transfer state machines.
  public borrowing func compareExchangeAcqRel(
    expected: UnsafeMutableRawPointer?, desired: UnsafeMutableRawPointer?
  ) -> (exchanged: Bool, original: UnsafeMutableRawPointer?) {
    let (old, won) = Builtin.cmpxchg_acqrel_acquire_Int64(
      rawAddress(), Self.bits(expected)._value, Self.bits(desired)._value)
    return (Bool(won), Self.pointer(UInt64(old)))
  }

  /// Strong compare-and-exchange in the architecture's total seq-cst order.
  public borrowing func compareExchangeSeqCst(
    expected: UnsafeMutableRawPointer?, desired: UnsafeMutableRawPointer?
  ) -> (exchanged: Bool, original: UnsafeMutableRawPointer?) {
    let (old, won) = Builtin.cmpxchg_seqcst_seqcst_Int64(
      rawAddress(), Self.bits(expected)._value, Self.bits(desired)._value)
    return (Bool(won), Self.pointer(UInt64(old)))
  }
}

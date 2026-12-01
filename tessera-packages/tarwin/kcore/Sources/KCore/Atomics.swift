import Builtin

/// A 32-bit atomic word implemented directly with compiler atomic operations.
/// Unlike the host Synchronization module this has no runtime-library dependency:
/// every operation lowers to the target processor's atomic instruction sequence.
/// The value is raw storage so it can be embedded in fixed, pinned kernel records.
@frozen
@_rawLayout(like: UInt32)
public struct KernelAtomicUInt32: ~Copyable, @unchecked Sendable {
  public init(_ initialValue: UInt32) {
    UnsafeMutablePointer<UInt32>(Builtin.addressOfRawLayout(self)).initialize(to: initialValue)
  }

  private borrowing func rawAddress() -> Builtin.RawPointer {
    Builtin.addressOfRawLayout(self)
  }

  public borrowing func loadRelaxed() -> UInt32 {
    UInt32(Builtin.atomicload_monotonic_Int32(rawAddress()))
  }

  public borrowing func loadAcquire() -> UInt32 {
    UInt32(Builtin.atomicload_acquire_Int32(rawAddress()))
  }

  public borrowing func storeRelaxed(_ desired: UInt32) {
    Builtin.atomicstore_monotonic_Int32(rawAddress(), desired._value)
  }

  public borrowing func storeRelease(_ desired: UInt32) {
    Builtin.atomicstore_release_Int32(rawAddress(), desired._value)
  }

  public borrowing func exchangeRelease(_ desired: UInt32) -> UInt32 {
    UInt32(Builtin.atomicrmw_xchg_release_Int32(rawAddress(), desired._value))
  }

  public borrowing func compareExchangeAcquire(
    expected: UInt32, desired: UInt32
  ) -> (exchanged: Bool, original: UInt32) {
    let (old, won) = Builtin.cmpxchg_acquire_acquire_Int32(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt32(old))
  }

  public borrowing func wrappingAddAcquire(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_add_acquire_Int32(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  public borrowing func wrappingAddRelease(_ operand: UInt32) -> (oldValue: UInt32, newValue: UInt32) {
    let old = UInt32(Builtin.atomicrmw_add_release_Int32(rawAddress(), operand._value))
    return (old, old &+ operand)
  }
}

/// A 64-bit atomic word implemented directly with compiler atomic operations.
/// It is suitable for counters, generation numbers and pointer-sized fields on
/// every Tarwin target; all supported targets are 64-bit.
@frozen
@_rawLayout(like: UInt64)
public struct KernelAtomicUInt64: ~Copyable, @unchecked Sendable {
  public init(_ initialValue: UInt64) {
    UnsafeMutablePointer<UInt64>(Builtin.addressOfRawLayout(self)).initialize(to: initialValue)
  }

  private borrowing func rawAddress() -> Builtin.RawPointer {
    Builtin.addressOfRawLayout(self)
  }

  public borrowing func loadRelaxed() -> UInt64 {
    UInt64(Builtin.atomicload_monotonic_Int64(rawAddress()))
  }

  public borrowing func loadAcquire() -> UInt64 {
    UInt64(Builtin.atomicload_acquire_Int64(rawAddress()))
  }

  public borrowing func storeRelaxed(_ desired: UInt64) {
    Builtin.atomicstore_monotonic_Int64(rawAddress(), desired._value)
  }

  public borrowing func storeRelease(_ desired: UInt64) {
    Builtin.atomicstore_release_Int64(rawAddress(), desired._value)
  }

  public borrowing func exchangeRelease(_ desired: UInt64) -> UInt64 {
    UInt64(Builtin.atomicrmw_xchg_release_Int64(rawAddress(), desired._value))
  }

  public borrowing func compareExchangeAcquire(
    expected: UInt64, desired: UInt64
  ) -> (exchanged: Bool, original: UInt64) {
    let (old, won) = Builtin.cmpxchg_acquire_acquire_Int64(
      rawAddress(), expected._value, desired._value)
    return (Bool(won), UInt64(old))
  }

  public borrowing func wrappingAddAcquire(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_add_acquire_Int64(rawAddress(), operand._value))
    return (old, old &+ operand)
  }

  public borrowing func wrappingAddRelease(_ operand: UInt64) -> (oldValue: UInt64, newValue: UInt64) {
    let old = UInt64(Builtin.atomicrmw_add_release_Int64(rawAddress(), operand._value))
    return (old, old &+ operand)
  }
}

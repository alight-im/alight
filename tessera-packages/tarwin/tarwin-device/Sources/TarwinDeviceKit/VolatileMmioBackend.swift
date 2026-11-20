// Volatile MMIO primitive backing Registers<Layout> (DeviceKit.md section
// 9.2). Swift's experimental _Volatile module supplies the indivisible
// volatile access; Synchronization's public memory fences supply the acquire,
// release and ordered edges of the Swift device-access interface.

import Synchronization
import _Volatile

/// Volatile access to one memory-mapped device range.
///
/// The caller supplies the user address of a range that the kernel mapped with
/// device-memory attributes. This type never creates, caches or owns that
/// mapping; it only validates that each requested access lies inside the
/// declared extent and performs exactly one volatile load or store. Ordering is
/// conservative: a weak access is paired with the public acquire/release fence,
/// while an ordered access has a full fence on both edges.
public struct VolatileMmioRegisterBackend: MmioRegisterBackend {
  public let baseAddress: UInt
  public let byteCount: UInt64

  public init?(baseAddress: UInt, byteCount: UInt64) {
    guard baseAddress != 0, byteCount != 0 else { return nil }
    guard byteCount - 1 <= UInt64(UInt.max) - UInt64(baseAddress) else { return nil }
    self.baseAddress = baseAddress
    self.byteCount = byteCount
  }

  private func validatedAddress(
    offset: UInt64, width: MmioAccessWidth
  ) -> Result<UInt, DriverError> {
    guard offset % width.rawValue == 0 else {
      return .failure(.invalidRequest("unaligned MMIO access"))
    }
    guard offset < byteCount, width.rawValue <= byteCount - offset else {
      return .failure(.invalidRequest("MMIO access is outside its range"))
    }
    return .success(baseAddress + UInt(offset))
  }

  @inline(__always)
  private func readFenceBefore(_ ordering: MmioOrdering) {
    if ordering == .ordered { atomicMemoryFence(ordering: .sequentiallyConsistent) }
  }

  @inline(__always)
  private func readFenceAfter(_ ordering: MmioOrdering) {
    switch ordering {
    case .acquire:
      atomicMemoryFence(ordering: .acquiring)
    case .ordered:
      atomicMemoryFence(ordering: .sequentiallyConsistent)
    case .relaxed, .release:
      break
    }
  }

  @inline(__always)
  private func writeFenceBefore(_ ordering: MmioOrdering) {
    switch ordering {
    case .release:
      atomicMemoryFence(ordering: .releasing)
    case .ordered:
      atomicMemoryFence(ordering: .sequentiallyConsistent)
    case .relaxed, .acquire:
      break
    }
  }

  @inline(__always)
  private func writeFenceAfter(_ ordering: MmioOrdering) {
    if ordering == .ordered { atomicMemoryFence(ordering: .sequentiallyConsistent) }
  }

  public func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    guard ordering != .release else {
      return .failure(.invalidRequest("release is not a read ordering"))
    }
    let address: UInt
    switch validatedAddress(offset: offset, width: width) {
    case .failure(let error): return .failure(error)
    case .success(let value): address = value
    }

    readFenceBefore(ordering)
    let value: UInt64
    switch width {
    case .u8:
      value = UInt64(VolatileMappedRegister<UInt8>(unsafeBitPattern: address).load())
    case .u16:
      value = UInt64(VolatileMappedRegister<UInt16>(unsafeBitPattern: address).load())
    case .u32:
      value = UInt64(VolatileMappedRegister<UInt32>(unsafeBitPattern: address).load())
    case .u64:
      value = VolatileMappedRegister<UInt64>(unsafeBitPattern: address).load()
    }
    readFenceAfter(ordering)
    return .success(value)
  }

  public func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    guard ordering != .acquire else {
      return .failure(.invalidRequest("acquire is not a write ordering"))
    }
    let address: UInt
    switch validatedAddress(offset: offset, width: width) {
    case .failure(let error): return .failure(error)
    case .success(let value): address = value
    }

    writeFenceBefore(ordering)
    switch width {
    case .u8:
      VolatileMappedRegister<UInt8>(unsafeBitPattern: address).store(UInt8(truncatingIfNeeded: value))
    case .u16:
      VolatileMappedRegister<UInt16>(unsafeBitPattern: address).store(UInt16(truncatingIfNeeded: value))
    case .u32:
      VolatileMappedRegister<UInt32>(unsafeBitPattern: address).store(UInt32(truncatingIfNeeded: value))
    case .u64:
      VolatileMappedRegister<UInt64>(unsafeBitPattern: address).store(value)
    }
    writeFenceAfter(ordering)
    return .success(())
  }
}

import TarwinABI
import TarwinSyscall

// What a GPU or accelerator driver asks of the kernel besides `Fence.wait`,
// `Fence.signal` and `MmioRange.grantDoorbell` (Tarwin sections 22.1, 22.2
// and 22.4): making a fence, naming the thread that handles a device's
// completions, and describing, mapping, unmapping and releasing device-local
// memory. The six calls are bank 0x10500 of the private call index (decision
// GP-060); the two that place a process GPU address space are bank 0x10700
// (decision GP-064). Each provider decodes the registers and leaves every check of
// authority to its context; the kernel's contexts are
// `KernelGpuFenceContext` and `KernelGpuMemoryContext` (TarwinGPUKernel).

/// What a driver thread's fence-making calls need from the kernel.
public protocol FenceDriverCallContext {
  /// `Fence.create`: the new fence's name in `first`.
  mutating func createFence(slot: UInt64, memory: UInt64, offset: UInt64, initial: UInt64)
    -> CallResult
  /// `DeviceSlot.setCompletionThread`: a status.
  mutating func setCompletionThread(slot: UInt64, register: Bool) -> CallResult
}

/// What a driver thread's device-local memory calls need from the kernel.
public protocol DeviceMemoryCallContext {
  /// `MmioRange.describeMemory`: the memory's name in `first`.
  mutating func describeMemory(range: UInt64, client: UInt64, offset: UInt64, bytes: UInt64)
    -> CallResult
  /// `MmioRange.releaseMemory`: a status.
  mutating func releaseMemory(range: UInt64, memory: UInt64) -> CallResult
  /// `MmioRange.mapMemory`: the address in `first`, the mapping's name in
  /// `second`.
  mutating func mapMemory(range: UInt64, memory: UInt64, client: UInt64, writable: Bool)
    -> CallResult
  /// `MmioRange.unmapMemory`: a status.
  mutating func unmapMemory(range: UInt64, mapping: UInt64) -> CallResult
}

/// What a driver thread's GPU address-space placement calls need from the
/// kernel (Tarwin section 13.9 and Appendix A.2, decision GP-064).
public protocol AddressReservationCallContext {
  /// `DeviceSlot.reserveAddresses`: the base of the reserved range in
  /// `first`.
  mutating func reserveAddresses(slot: UInt64, client: UInt64, bytes: UInt64) -> CallResult
  /// `DeviceSlot.releaseAddresses`: a status.
  mutating func releaseAddresses(slot: UInt64, client: UInt64, base: UInt64) -> CallResult
}

/// A register that carries a yes or a no holds 1 or 0; any other value is
/// refused, so a later meaning for the other bits cannot be mistaken for one
/// of today's.
private func flag(_ word: UInt64) -> Bool? { word > 1 ? nil : word == 1 }

/// `Fence.create(slot, memory, offset, initial)` and
/// `DeviceSlot.setCompletionThread(slot, register)`, all words in registers.
public struct FenceDriverCalls<C: FenceDriverCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.fenceCreate: 4
    case TarwinCall.deviceSlotSetCompletionThread: 2
    default: nil
    }
  }
  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return fenceStatus(10) }
    guard words.count == Int(count) else { return fenceStatus(1) }
    if number == TarwinCall.fenceCreate {
      return context.createFence(
        slot: words[0], memory: words[1], offset: words[2], initial: words[3])
    }
    guard let register = flag(words[1]) else { return fenceStatus(1) }
    return context.setCompletionThread(slot: words[0], register: register)
  }
}

/// `MmioRange.describeMemory(range, client, offset, bytes)`,
/// `MmioRange.releaseMemory(range, memory)`,
/// `MmioRange.mapMemory(range, memory, client, writable)` and
/// `MmioRange.unmapMemory(range, mapping)`, all words in registers.
public struct DeviceMemoryCalls<C: DeviceMemoryCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.mmioRangeDescribeMemory, TarwinCall.mmioRangeMapMemory: 4
    case TarwinCall.mmioRangeReleaseMemory, TarwinCall.mmioRangeUnmapMemory: 2
    default: nil
    }
  }
  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return fenceStatus(10) }
    guard words.count == Int(count) else { return fenceStatus(1) }
    switch number {
    case TarwinCall.mmioRangeDescribeMemory:
      return context.describeMemory(
        range: words[0], client: words[1], offset: words[2], bytes: words[3])
    case TarwinCall.mmioRangeReleaseMemory:
      return context.releaseMemory(range: words[0], memory: words[1])
    case TarwinCall.mmioRangeMapMemory:
      guard let writable = flag(words[3]) else { return fenceStatus(1) }
      return context.mapMemory(
        range: words[0], memory: words[1], client: words[2], writable: writable)
    default:
      return context.unmapMemory(range: words[0], mapping: words[1])
    }
  }
}

/// `DeviceSlot.reserveAddresses(slot, client, bytes)` and
/// `DeviceSlot.releaseAddresses(slot, client, base)`, all words in registers:
/// bank 0x10700 of the private call index (decision GP-064).
public struct AddressReservationCalls<C: AddressReservationCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.deviceSlotReserveAddresses, TarwinCall.deviceSlotReleaseAddresses: 3
    default: nil
    }
  }
  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return fenceStatus(10) }
    guard words.count == Int(count) else { return fenceStatus(1) }
    if number == TarwinCall.deviceSlotReserveAddresses {
      return context.reserveAddresses(slot: words[0], client: words[1], bytes: words[2])
    }
    return context.releaseAddresses(slot: words[0], client: words[1], base: words[2])
  }
}

import LibTesseraTarwin
import TarwinABI

// Tarwin.md sections 19 and 22: the kernel side of DeviceKit. LibTessera has
// no device slot, register range, DMA buffer or fence type of its own (its
// section 17, Tarwin.md section 31): those are DeviceKit's. A system call is
// accepted only from LibTessera's code (section 10.1), so the entries a
// driver's DeviceKit runtime makes are here, one method per call of the
// train-private device bank. They carry handles and words and no DeviceKit
// policy. The word layouts are the ones the kernel's providers document
// (`TarwinDevice`, `TarwinGPU.FenceCalls`; DV-015, DV-016) and change with
// them (section 33 rule 2).

/// A device's power state in PCI numbering, which the kernel keeps for ACPI
/// and device-tree devices too (section 19.2).
public enum DevicePowerState: UInt64, Sendable {
  case d0 = 0
  case d1 = 1
  case d2 = 2
  case d3hot = 3
  case d3cold = 4
}

/// `DeviceSlot.reset`'s kind. The kernel never substitutes another.
public enum DeviceResetKind: UInt64, Sendable {
  case function = 1
  case bus = 2
  case platform = 3
}

/// How wide a configuration access is.
public enum DeviceConfigWidth: UInt64, Sendable {
  case byte = 1
  case word = 2
  case doubleWord = 4
}

/// The memory attributes of a register mapping (section 19.3).
public enum DeviceMappingCache: UInt64, Sendable {
  /// Device register attributes.
  case register = 0
  /// Write-combining, for an aperture enumeration marks frame-buffer-like.
  case frameBuffer = 1
}

/// What the device may do with a DMA buffer's pages (section 19.4).
public enum DmaAccess: UInt64, Sendable {
  case deviceRead = 1
  case deviceWrite = 2
  case both = 3
}

/// The answer to a handle inventory: how many objects the slot has and how
/// many of their handles were written. A short answer is explicit.
public struct DeviceInventory: Equatable, Sendable {
  public var total: Int
  public var written: Int
  public init(total: Int, written: Int) {
    self.total = total
    self.written = written
  }
}

/// A DMA buffer and the I/O virtual address the device reaches it at.
public struct DmaBuffer: Equatable, Sendable {
  public var buffer: Handle
  public var deviceAddress: UInt64
  public init(buffer: Handle, deviceAddress: UInt64) {
    self.buffer = buffer
    self.deviceAddress = deviceAddress
  }
}

/// Bounds of the device bank's wire, as the kernel enforces them.
public enum DeviceWire {
  /// Register ranges one slot can publish.
  public static let mmioRanges = 16
  /// Interrupts one slot can publish or allocate (an MSI-X table's bound).
  public static let interrupts = 2048
  /// Scalar words a firmware service takes or returns.
  public static let firmwareWords = 16
  /// Mediated firmware services one slot can publish.
  public static let firmwareServices: UInt64 = 256
  /// Size of a function's configuration space.
  public static let configBytes: UInt64 = 4096
}

extension LibTessera {
  /// One inventory call. A `Handle` is one 64-bit word, so the kernel writes
  /// the caller's handles in place. A destination larger than the kernel
  /// ever fills is offered only up to `bound`.
  @inline(__always)
  mutating func inventory(
    _ number: UInt64, _ slot: Handle, into out: UnsafeMutableBufferPointer<Handle>, bound: Int
  ) throws(TesseraError) -> DeviceInventory {
    let capacity = out.count < bound ? out.count : bound
    let result = try call(
      number, slot.raw, capacity == 0 ? 0 : address(out.baseAddress), UInt64(capacity))
    return DeviceInventory(total: Int(result.first), written: Int(result.second))
  }

  /// `DeviceSlot.mmioRanges()`: handles of the slot's register regions in
  /// aperture order. With an empty destination it only counts.
  public mutating func deviceSlotMmioRanges(
    _ slot: Handle, into ranges: UnsafeMutableBufferPointer<Handle>
  ) throws(TesseraError) -> DeviceInventory {
    try inventory(TarwinCall.deviceSlotMmioRanges, slot, into: ranges, bound: DeviceWire.mmioRanges)
  }

  /// `DeviceSlot.interrupts()`: handles of the slot's wired interrupts.
  /// With an empty destination it only counts.
  public mutating func deviceSlotInterrupts(
    _ slot: Handle, into interrupts: UnsafeMutableBufferPointer<Handle>
  ) throws(TesseraError) -> DeviceInventory {
    try inventory(
      TarwinCall.deviceSlotInterrupts, slot, into: interrupts, bound: DeviceWire.interrupts)
  }

  /// `DeviceSlot.allocateVectors(count)`: exactly `count` MSI or MSI-X
  /// vectors, routed and remapped, or none. Returns how many handles were
  /// written, which is `count`.
  public mutating func deviceSlotAllocateVectors(
    _ slot: Handle, count: Int, into vectors: UnsafeMutableBufferPointer<Handle>
  ) throws(TesseraError) -> Int {
    guard count > 0, count <= DeviceWire.interrupts, vectors.count >= count else {
      throw TesseraError(.invalidArgument)
    }
    let capacity = vectors.count < DeviceWire.interrupts ? vectors.count : DeviceWire.interrupts
    return Int(
      try call(
        TarwinCall.deviceSlotAllocateVectors, slot.raw, UInt64(count),
        address(vectors.baseAddress), UInt64(capacity)
      ).second)
  }

  /// `DeviceSlot.iommuDomain()`.
  public mutating func deviceSlotIommuDomain(_ slot: Handle) throws(TesseraError) -> Handle {
    Handle(raw: try call(TarwinCall.deviceSlotIommuDomain, slot.raw).first)
  }

  @inline(__always)
  func configAccess(_ offset: UInt64, _ width: DeviceConfigWidth) throws(TesseraError) {
    guard offset < DeviceWire.configBytes, offset % width.rawValue == 0 else {
      throw TesseraError(.invalidArgument)
    }
  }

  /// `DeviceSlot.configRead`: the value, zero-extended.
  public mutating func deviceSlotConfigRead(
    _ slot: Handle, offset: UInt64, width: DeviceConfigWidth
  ) throws(TesseraError) -> UInt32 {
    try configAccess(offset, width)
    return UInt32(
      truncatingIfNeeded: try call(
        TarwinCall.deviceSlotConfigRead, slot.raw, offset, width.rawValue
      ).first)
  }

  /// `DeviceSlot.configWrite`. Which registers and bits may be written is
  /// the kernel's filter (section 19.2); a refused write is `AccessDenied`.
  public mutating func deviceSlotConfigWrite(
    _ slot: Handle, offset: UInt64, width: DeviceConfigWidth, value: UInt32
  ) throws(TesseraError) {
    try configAccess(offset, width)
    _ = try call(
      TarwinCall.deviceSlotConfigWrite, slot.raw, offset, width.rawValue, UInt64(value))
  }

  /// `DeviceSlot.setPowerState(state)`.
  public mutating func deviceSlotSetPowerState(
    _ slot: Handle, _ state: DevicePowerState
  ) throws(TesseraError) {
    _ = try call(TarwinCall.deviceSlotSetPowerState, slot.raw, state.rawValue)
  }

  /// `DeviceSlot.reset(kind)`.
  public mutating func deviceSlotReset(
    _ slot: Handle, _ kind: DeviceResetKind
  ) throws(TesseraError) {
    _ = try call(TarwinCall.deviceSlotReset, slot.raw, kind.rawValue)
  }

  /// `DeviceSlot.firmwareCall`: service `service` of the slot's mediated
  /// table with exactly the scalar words it declares, in and out. Returns
  /// how many words were written. When the call fails after the firmware
  /// ran, the error says so and the service may have acted.
  public mutating func deviceSlotFirmwareCall(
    _ slot: Handle, service: UInt64, input: UnsafeBufferPointer<UInt64>,
    output: UnsafeMutableBufferPointer<UInt64>
  ) throws(TesseraError) -> Int {
    guard service < DeviceWire.firmwareServices, input.count <= DeviceWire.firmwareWords,
      output.count <= DeviceWire.firmwareWords
    else { throw TesseraError(.invalidArgument) }
    return Int(
      try call(
        TarwinCall.deviceSlotFirmwareCall, slot.raw, service,
        input.isEmpty ? 0 : address(input.baseAddress), UInt64(input.count),
        output.isEmpty ? 0 : address(output.baseAddress), UInt64(output.count)
      ).first)
  }

  /// `MmioRange.map` (section 19.3): `length` bytes at `offset` of the
  /// range, both whole pages, at an address the kernel chooses. The mapping
  /// is never executable.
  public mutating func mmioRangeMap(
    _ range: Handle, offset: UInt64, length: UInt64, cache: DeviceMappingCache = .register
  ) throws(TesseraError) -> UInt64 {
    guard length != 0, offset <= UInt64.max - length else {
      throw TesseraError(.invalidArgument)
    }
    return try call(TarwinCall.mmioRangeMap, range.raw, offset, length, cache.rawValue).first
  }

  /// A doorbell grant (section 22.3): the page at `offset` of the range,
  /// write-only, in the client `process`.
  public mutating func mmioRangeGrantDoorbell(
    _ range: Handle, to process: Handle, offset: UInt64
  ) throws(TesseraError) {
    _ = try call(TarwinCall.mmioRangeGrantDoorbell, range.raw, process.raw, offset)
  }

  /// `DmaBuffer.create` (section 19.4): pins `length` bytes at `offset` of
  /// `memory` and maps them in the domain. The handle is the mapping: closing
  /// it unmaps and unpins.
  public mutating func dmaBufferCreate(
    domain: Handle, memory: Handle, offset: UInt64, length: UInt64, access: DmaAccess
  ) throws(TesseraError) -> DmaBuffer {
    guard length != 0, offset <= UInt64.max - length else {
      throw TesseraError(.invalidArgument)
    }
    let result = try call(
      TarwinCall.dmaBufferCreate, domain.raw, memory.raw, offset, length, access.rawValue)
    return DmaBuffer(buffer: Handle(raw: result.first), deviceAddress: result.second)
  }

  /// `Interrupt.complete`: the driver has handled the delivered interrupt;
  /// the kernel unmasks the source. `BadState` when none was delivered.
  public mutating func interruptComplete(_ interrupt: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.interruptComplete, interrupt.raw)
  }

  /// `Fence.wait` (section 22.2): returns once the timeline has reached
  /// `value`. `Cancelled` when the thread is interrupted, `DeviceLost` when
  /// the driver's slot is revoked.
  public mutating func fenceWait(_ fence: Handle, value: UInt64) throws(TesseraError) {
    _ = try call(TarwinCall.fenceWait, fence.raw, value)
  }

  /// `Fence.signal`: advances the timeline to `value` and wakes the waiters
  /// it satisfies. A value at or behind the timeline advances nothing and
  /// is refused.
  public mutating func fenceSignal(_ fence: Handle, value: UInt64) throws(TesseraError) {
    _ = try call(TarwinCall.fenceSignal, fence.raw, value)
  }
}

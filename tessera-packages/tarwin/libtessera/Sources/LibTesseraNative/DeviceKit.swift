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

/// Device-local memory mapped into a client: the address in the client and
/// the name the driver unmaps it by.
public struct DeviceMemoryMapping: Equatable, Sendable {
  public var address: UInt64
  public var mapping: UInt64
  public init(address: UInt64, mapping: UInt64) {
    self.address = address
    self.mapping = mapping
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

/// One MMIO aperture in a DeviceRoot node record.
public struct DeviceRootAperture: Equatable, Sendable {
  public var base: UInt64
  public var length: UInt64
  public var frameBuffer: Bool
  public init(base: UInt64, length: UInt64, frameBuffer: Bool) {
    self.base = base
    self.length = length
    self.frameBuffer = frameBuffer
  }
}

/// A hardware location in a DeviceRoot node record.
public enum DeviceRootLocation: Equatable, Sendable {
  case pci(segment: UInt16, requester: UInt16)
  case firmware(UInt64)
}

/// The MMIO apertures of one DeviceRoot node. The wire carries at most
/// `DeviceWire.mmioRanges`, so the list is fixed storage in the node: reading
/// the hardware registry never allocates, including in an Embedded Swift
/// driver image.
public struct DeviceRootApertures: Equatable, Sendable {
  public private(set) var count: Int
  private var entries: InlineArray<16, DeviceRootAperture>

  init(count: Int) {
    precondition(count >= 0 && count <= 16)
    self.count = count
    entries = InlineArray<16, DeviceRootAperture>(
      repeating: DeviceRootAperture(base: 0, length: 0, frameBuffer: false))
  }

  public subscript(index: Int) -> DeviceRootAperture {
    precondition(index >= 0 && index < count)
    return entries[index]
  }

  mutating func set(_ index: Int, _ aperture: DeviceRootAperture) {
    precondition(index >= 0 && index < count)
    entries[index] = aperture
  }

  public static func == (a: DeviceRootApertures, b: DeviceRootApertures) -> Bool {
    guard a.count == b.count else { return false }
    for index in 0..<a.count where a.entries[index] != b.entries[index] { return false }
    return true
  }
}

/// One hardware-registry node as decoded from the fixed record of DV-123.
public struct DeviceRootNode: Equatable, Sendable {
  public var id: UInt64
  public var parent: UInt64
  public var location: DeviceRootLocation
  public var stableHigh: UInt64
  public var stableLow: UInt64
  public var identity: UInt64
  public var deviceClass: UInt32
  public var revision: UInt8
  public var group: UInt64?
  public var mmio: DeviceRootApertures
  public var wiredInterrupts: Int
  public var powerStates: UInt32
  public var wakeCapable: Bool
}

/// One hardware-registry event as decoded from the fixed record of DV-123.
public enum DeviceRootEvent: Equatable, Sendable {
  case orderlyRemoval(node: UInt64)
  case surpriseRemoval(node: UInt64)
  case addition(DeviceRootNode)
}

/// What `DeviceRoot.change` says the caller must read.
public enum DeviceRootChangeKind: UInt64, Sendable {
  case unchanged = 0
  case snapshot = 1
  case changes = 2
}

/// The summary `DeviceRoot.change` answers.
public struct DeviceRootChange: Equatable, Sendable {
  public var kind: DeviceRootChangeKind
  public var revision: UInt64
  public var count: Int
}

/// Decode one node record at word `base` of `bytes`. The kernel owns the
/// wire, but the record still crosses a privilege boundary into a driver:
/// every scalar is range-checked before it is narrowed. Reserved and unused
/// words remain ignored so version-1 readers tolerate additive facts such as
/// the bus revision word. A malformed record is kernel state corruption
/// reported as `BadState`, never a trap in the driver.
@inline(__always)
private func deviceRootNode(
  _ bytes: UnsafeRawBufferPointer, at base: Int
) throws(TesseraError) -> DeviceRootNode {
  @inline(__always)
  func word(_ index: Int) -> UInt64 { Wire.u64(bytes, (base + index) * 8) }
  guard word(0) == 1, word(11) <= 16 else { throw TesseraError(.badState) }
  guard word(9) <= UInt64(UInt32.max), word(12) <= UInt64(Int.max),
    word(13) <= UInt64(UInt32.max), word(15) <= UInt64(UInt8.max)
  else { throw TesseraError(.badState) }
  let location: DeviceRootLocation
  switch word(3) {
  case 1:
    guard word(4) <= UInt64(UInt16.max), word(5) <= UInt64(UInt16.max)
    else { throw TesseraError(.badState) }
    location = .pci(segment: UInt16(word(4)), requester: UInt16(word(5)))
  case 2:
    location = .firmware(word(4))
  default:
    throw TesseraError(.badState)
  }
  let count = Int(word(11))
  var mmio = DeviceRootApertures(count: count)
  for index in 0..<count {
    let at = 16 + index * 3
    mmio.set(
      index,
      DeviceRootAperture(
        base: word(at), length: word(at + 1), frameBuffer: word(at + 2) & 1 != 0))
  }
  return DeviceRootNode(
    id: word(1), parent: word(2), location: location,
    stableHigh: word(6), stableLow: word(7), identity: word(8),
    deviceClass: UInt32(word(9)), revision: UInt8(word(15)),
    group: word(10) == 0 ? nil : word(10), mmio: mmio,
    wiredInterrupts: Int(word(12)), powerStates: UInt32(word(13)),
    wakeCapable: word(14) & 1 != 0)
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
  /// `DeviceRoot.createSlot(root, node, driver)`: the slot handle installed
  /// in this process's table. The manager grants it through the driver's
  /// bootstrap channel; there is no second grant call (DV-122, DV-123).
  public mutating func deviceRootCreateSlot(
    _ root: Handle, node: UInt64, driver: Handle
  ) throws(TesseraError) -> Handle {
    Handle(raw: try call(TarwinCall.deviceRootCreateSlot, root.raw, node, driver.raw).first)
  }

  /// `DeviceRoot.change(root, after)`. Pass the last registry revision
  /// consumed, or nil to request a snapshot.
  public mutating func deviceRootChange(
    _ root: Handle, after revision: UInt64? = nil
  ) throws(TesseraError) -> DeviceRootChange {
    let result = try call(TarwinCall.deviceRootChange, root.raw, revision ?? .max)
    guard let kind = DeviceRootChangeKind(rawValue: result.detail),
      result.second <= UInt64(Int.max)
    else { throw TesseraError(.badState) }
    return DeviceRootChange(kind: kind, revision: result.first, count: Int(result.second))
  }

  /// `DeviceRoot.snapshotNode`: read and decode one node record of exactly
  /// `revision`. `BadState` means the registry moved; ask `deviceRootChange`
  /// again rather than mixing records of two revisions.
  public mutating func deviceRootSnapshotNode(
    _ root: Handle, revision: UInt64, index: Int
  ) throws(TesseraError) -> DeviceRootNode {
    guard index >= 0 else { throw TesseraError(.invalidArgument) }
    var words = InlineArray<64, UInt64>(repeating: 0)
    return try withScratch(&words, 64 * 8) { record throws(TesseraError) in
      _ = try call(
        TarwinCall.deviceRootSnapshotNode, root.raw, revision, UInt64(index),
        address(record.baseAddress))
      return try deviceRootNode(UnsafeRawBufferPointer(record), at: 0)
    }
  }

  /// `DeviceRoot.changeEvent`: read and decode one event record of exactly
  /// `revision`, with the same no-mixed-revisions rule as a snapshot node.
  public mutating func deviceRootChangeEvent(
    _ root: Handle, revision: UInt64, index: Int
  ) throws(TesseraError) -> DeviceRootEvent {
    guard index >= 0 else { throw TesseraError(.invalidArgument) }
    var words = InlineArray<66, UInt64>(repeating: 0)
    return try withScratch(&words, 66 * 8) { record throws(TesseraError) in
      _ = try call(
        TarwinCall.deviceRootChangeEvent, root.raw, revision, UInt64(index),
        address(record.baseAddress))
      let raw = UnsafeRawBufferPointer(record)
      switch Wire.u64(raw, 0) {
      case 1: return .orderlyRemoval(node: Wire.u64(raw, 8))
      case 2: return .surpriseRemoval(node: Wire.u64(raw, 8))
      case 3: return try .addition(deviceRootNode(raw, at: 2))
      default: throw TesseraError(.badState)
      }
    }
  }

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

  /// `Fence.create` (section 22.2): a fence for the device behind `slot`,
  /// whose timeline value is the word at `offset` of `memory` (a multiple of
  /// eight; the driver holds `memory` readable and writable). The word holds
  /// `initial` before the handle exists and stays pinned for the life of the
  /// fence.
  public mutating func fenceCreate(
    slot: Handle, memory: Handle, offset: UInt64, initial: UInt64
  ) throws(TesseraError) -> Handle {
    Handle(raw: try call(TarwinCall.fenceCreate, slot.raw, memory.raw, offset, initial).first)
  }

  /// `DeviceSlot.setCompletionThread` (section 22.4): the calling thread
  /// starts or stops handling completions of the device behind `slot`.
  /// While it is registered, a wait on a fence of that device lends it the
  /// waiter's QoS.
  public mutating func deviceSlotSetCompletionThread(
    _ slot: Handle, registered: Bool
  ) throws(TesseraError) {
    _ = try call(TarwinCall.deviceSlotSetCompletionThread, slot.raw, registered ? 1 : 0)
  }

  /// `MmioRange.describeMemory` (section 22.1): whole pages at `offset` of a
  /// memory aperture become one device-local memory allocated for the
  /// `client` process and charged to its footprint. Answers the memory's
  /// name, which only the calls on this range take.
  public mutating func mmioRangeDescribeMemory(
    _ range: Handle, client: Handle, offset: UInt64, length: UInt64
  ) throws(TesseraError) -> UInt64 {
    guard length != 0, offset <= UInt64.max - length else {
      throw TesseraError(.invalidArgument)
    }
    return try call(TarwinCall.mmioRangeDescribeMemory, range.raw, client.raw, offset, length)
      .first
  }

  /// `MmioRange.releaseMemory`: ends the charge of a described memory that
  /// is mapped nowhere.
  public mutating func mmioRangeReleaseMemory(
    _ range: Handle, memory: UInt64
  ) throws(TesseraError) {
    _ = try call(TarwinCall.mmioRangeReleaseMemory, range.raw, memory)
  }

  /// `MmioRange.mapMemory`: maps a described memory into the `client`
  /// process, never executable, at an address the kernel chooses.
  public mutating func mmioRangeMapMemory(
    _ range: Handle, memory: UInt64, client: Handle, writable: Bool
  ) throws(TesseraError) -> DeviceMemoryMapping {
    let result = try call(
      TarwinCall.mmioRangeMapMemory, range.raw, memory, client.raw, writable ? 1 : 0)
    return DeviceMemoryMapping(address: result.first, mapping: result.second)
  }

  /// `MmioRange.unmapMemory`: removes one mapping from its client. `Busy`
  /// while the unmapping has not reached every CPU; ask again.
  public mutating func mmioRangeUnmapMemory(
    _ range: Handle, mapping: UInt64
  ) throws(TesseraError) {
    _ = try call(TarwinCall.mmioRangeUnmapMemory, range.raw, mapping)
  }

  /// `DeviceSlot.reserveAddresses` (sections 13.9 and 22.1 rule 3): the
  /// kernel reserves `length` bytes of the `client` process's GPU region for
  /// one address space this slot's driver makes for it, at a position the
  /// kernel draws, and answers its base. No other GPU address space of that
  /// process shares an address with it. `Busy` when the kernel's generator
  /// has no word ready; ask again.
  public mutating func deviceSlotReserveAddresses(
    _ slot: Handle, client: Handle, length: UInt64
  ) throws(TesseraError) -> UInt64 {
    guard length != 0 else { throw TesseraError(.invalidArgument) }
    return try call(TarwinCall.deviceSlotReserveAddresses, slot.raw, client.raw, length).first
  }

  /// `DeviceSlot.releaseAddresses`: gives back the reservation that begins
  /// at `base`, once the address space in it has retired every translation.
  public mutating func deviceSlotReleaseAddresses(
    _ slot: Handle, client: Handle, base: UInt64
  ) throws(TesseraError) {
    _ = try call(TarwinCall.deviceSlotReleaseAddresses, slot.raw, client.raw, base)
  }
}

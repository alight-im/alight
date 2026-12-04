import LibTesseraTarwin
import TarwinABI

/// A device-access call failed, either in the kernel or because the kernel's
/// answer did not satisfy the call's wire contract. `status` and `detail` are
/// the kernel's unchanged result words for a kernel error; status 1 with
/// detail 0 is a client-side invalid argument and status 90 a malformed
/// kernel answer.
public struct NativeDeviceError: Error, Equatable {
  public let status: UInt64
  public let detail: UInt64

  public init(status: UInt64, detail: UInt64) {
    self.status = status
    self.detail = detail
  }

  public static var invalidArgument: Self { Self(status: 1, detail: 0) }
  public static var malformedReply: Self { Self(status: 90, detail: 0) }
}

@inline(__always)
private func requireSuccess(_ result: CallResult) throws(NativeDeviceError) {
  guard result.status == 0 else {
    throw NativeDeviceError(status: result.status, detail: result.detail)
  }
}

@inline(__always)
private func userAddress<T>(_ buffer: UnsafeBufferPointer<T>) -> UInt64 {
  UInt64(UInt(bitPattern: buffer.baseAddress))
}

@inline(__always)
private func userAddress<T>(_ buffer: UnsafeMutableBufferPointer<T>) -> UInt64 {
  UInt64(UInt(bitPattern: buffer.baseAddress))
}

/// A driver process's DeviceSlot handle. The value is process-local and
/// epoch-bound; it is never a device address, IOMMU group number or stable
/// registry identity.
public struct NativeDeviceSlot: Equatable {
  public let handle: UInt64

  public init?(handle: UInt64) {
    guard handle != 0 else { return nil }
    self.handle = handle
  }
}

/// The DeviceKit manager's DeviceRoot resource handle. Slot creation is a
/// kernel operation: the manager proves the resource, the target registry
/// node and the driver process, and receives the slot handle it then moves
/// to that driver. The handle's transfer is the ordinary channel/handle
/// mechanism, never a second device authority.
public struct NativeDeviceRoot: Equatable {
  public let handle: UInt64

  public init?(handle: UInt64) {
    guard handle != 0 else { return nil }
    self.handle = handle
  }

  /// DeviceRoot.createSlot(root, node, driver). `node` is the kernel
  /// registry's boot-local node identifier and `driver` a Process handle in
  /// the manager's table with Manage; the kernel remains authoritative for
  /// both and for the node's assignability.
  public func createSlot<G: NativeGate>(
    node: UInt64, driver: UInt64, gate: inout G
  ) throws(NativeDeviceError) -> NativeDeviceSlot {
    guard node != 0, driver != 0 else { throw .invalidArgument }
    let result = gate.enter(
      number: TarwinCall.deviceRootCreateSlot,
      registers: CallRegisters(handle, node, driver))
    try requireSuccess(result)
    guard result.first != 0, let slot = NativeDeviceSlot(handle: result.first) else {
      throw .malformedReply
    }
    return slot
  }
}

/// A kernel-issued MmioRange handle. Mapping it is the only operation here;
/// the kernel's mapping is non-executable, confined to the owning driver
/// process and revoked with the slot epoch.
public struct NativeMmioRange: Equatable {
  public let handle: UInt64

  public init?(handle: UInt64) {
    guard handle != 0 else { return nil }
    self.handle = handle
  }

  /// MmioRange.map(range, offset, bytes, cache). The address is chosen by the
  /// kernel. Offset and length are relative to the enumerated aperture and
  /// must already be page multiples; the kernel remains authoritative for the
  /// aperture's exact bounds and cache eligibility.
  public func map<G: NativeGate>(
    offset: UInt64, bytes: UInt64, cache: NativeMmioCache, gate: inout G
  ) throws(NativeDeviceError) -> UInt64 {
    guard bytes != 0 else { throw .invalidArgument }
    let result = gate.enter(
      number: TarwinCall.mmioRangeMap,
      registers: CallRegisters(handle, offset, bytes, cache.wireValue))
    try requireSuccess(result)
    return result.first
  }
}

/// The memory type requested for an MMIO mapping (Tarwin.md section 19.3).
public enum NativeMmioCache: Equatable {
  /// Device-register attributes: Device-nGnRE, uncached or I/O memory as the
  /// architecture names them.
  case device
  /// Write-combining memory, admitted only for an aperture enumeration marked
  /// framebuffer-like.
  case writeCombining

  fileprivate var wireValue: UInt64 {
    switch self {
    case .device: 0
    case .writeCombining: 1
    }
  }
}

/// A kernel Interrupt object. Delivery binding is Object.waitAsync or
/// Object.wait on this handle (TW-045); this wrapper carries only the
/// completion half of the interrupt protocol.
public struct NativeInterrupt: Equatable {
  public let handle: UInt64

  public init?(handle: UInt64) {
    guard handle != 0 else { return nil }
    self.handle = handle
  }

  /// Interrupt.complete: clear the object's delivered state and unmask the
  /// source. A second completion for the same delivery is an error, never a
  /// spurious unmask of a newer delivery.
  public func complete<G: NativeGate>(gate: inout G) throws(NativeDeviceError) {
    let result = gate.enter(
      number: TarwinCall.interruptComplete, registers: CallRegisters(handle))
    try requireSuccess(result)
  }
}

/// PCI power-state numbering used by DeviceSlot.setPowerState. DeviceKit's
/// bus-independent On/Idle/Standby/Off mapping is performed by the driver and
/// its family policy before this boundary.
public enum NativeDevicePowerState: UInt64, Equatable {
  case d0 = 0
  case d1 = 1
  case d2 = 2
  case d3hot = 3
  case d3cold = 4
}

/// The reset kind requested from the kernel. It never falls back to another
/// kind inside one driver call; restart teardown chooses its own fallback
/// order after fencing the group.
public enum NativeDeviceResetKind: UInt64, Equatable {
  case function = 1
  case bus = 2
  case platform = 3
}

public extension NativeDeviceSlot {
  /// DeviceSlot.mmioRanges. The first call is the kernel's count query; the
  /// second takes exactly that many handles. A short or malformed answer is a
  /// kernel-contract failure: every handle already published by it is closed
  /// before the error is thrown.
  func mmioRanges<G: NativeGate>(gate: inout G) throws(NativeDeviceError) -> [NativeMmioRange] {
    let countResult = gate.enter(
      number: TarwinCall.deviceSlotMmioRanges, registers: CallRegisters(handle, 0, 0))
    try requireSuccess(countResult)
    guard countResult.first <= 16, countResult.second == 0 else { throw .malformedReply }
    let total = Int(countResult.first)
    guard total != 0 else { return [] }

    var names = [UInt64](repeating: 0, count: total)
    let result = names.withUnsafeMutableBufferPointer { output in
      gate.enter(
        number: TarwinCall.deviceSlotMmioRanges,
        registers: CallRegisters(handle, userAddress(output), UInt64(total)))
    }
    try requireSuccess(result)
    guard result.first == UInt64(total), result.second == UInt64(total),
      names.allSatisfy({ $0 != 0 })
    else {
      closePublished(names, written: result.second, gate: &gate)
      throw .malformedReply
    }
    return names.compactMap(NativeMmioRange.init(handle:))
  }

  /// DeviceSlot.interrupts: the wired-interrupt inventory of this exact slot
  /// epoch. As with MMIO ranges, the second call has exact capacity and a
  /// short answer is a malformed kernel answer.
  func interrupts<G: NativeGate>(gate: inout G) throws(NativeDeviceError) -> [NativeInterrupt] {
    let countResult = gate.enter(
      number: TarwinCall.deviceSlotInterrupts, registers: CallRegisters(handle, 0, 0))
    try requireSuccess(countResult)
    guard countResult.first <= 2_048, countResult.second == 0 else { throw .malformedReply }
    let total = Int(countResult.first)
    guard total != 0 else { return [] }

    var names = [UInt64](repeating: 0, count: total)
    let result = names.withUnsafeMutableBufferPointer { output in
      gate.enter(
        number: TarwinCall.deviceSlotInterrupts,
        registers: CallRegisters(handle, userAddress(output), UInt64(total)))
    }
    try requireSuccess(result)
    guard result.first == UInt64(total), result.second == UInt64(total),
      names.allSatisfy({ $0 != 0 })
    else {
      closePublished(names, written: result.second, gate: &gate)
      throw .malformedReply
    }
    return names.compactMap(NativeInterrupt.init(handle:))
  }

  /// DeviceSlot.allocateVectors. The kernel allocation is atomic: either all
  /// requested MSI/MSI-X vectors are routed, remapped and returned, or none
  /// are. This wrapper preserves that boundary by closing every published
  /// handle if the kernel's success answer is malformed.
  func allocateVectors<G: NativeGate>(
    count: Int, gate: inout G
  ) throws(NativeDeviceError) -> [NativeInterrupt] {
    guard count > 0, count <= 2_048 else { throw .invalidArgument }
    var names = [UInt64](repeating: 0, count: count)
    let result = names.withUnsafeMutableBufferPointer { output in
      gate.enter(
        number: TarwinCall.deviceSlotAllocateVectors,
        registers: CallRegisters(
          handle, UInt64(count), userAddress(output), UInt64(count)))
    }
    try requireSuccess(result)
    guard result.first == UInt64(count), result.second == UInt64(count),
      names.allSatisfy({ $0 != 0 })
    else {
      closePublished(names, written: result.second, gate: &gate)
      throw .malformedReply
    }
    return names.compactMap(NativeInterrupt.init(handle:))
  }

  /// DeviceSlot.setPowerState. The kernel serializes bus and power-domain
  /// ordering; uncertainty is reported rather than retried automatically,
  /// because firmware may have acted.
  func setPowerState<G: NativeGate>(
    _ state: NativeDevicePowerState, gate: inout G
  ) throws(NativeDeviceError) {
    let result = gate.enter(
      number: TarwinCall.deviceSlotSetPowerState,
      registers: CallRegisters(handle, state.rawValue))
    try requireSuccess(result)
  }

  /// DeviceSlot.reset of exactly the requested kind.
  func reset<G: NativeGate>(
    _ kind: NativeDeviceResetKind, gate: inout G
  ) throws(NativeDeviceError) {
    let result = gate.enter(
      number: TarwinCall.deviceSlotReset, registers: CallRegisters(handle, kind.rawValue))
    try requireSuccess(result)
  }

  /// DeviceSlot.firmwareCall for one enumeration-bound scalar service. The
  /// caller supplies exactly the service's declared input words and output
  /// capacity; both are fixed by the firmware contract. At most sixteen words
  /// travel in either direction, and memory-carrying firmware contracts are
  /// not representable here.
  func firmwareCall<G: NativeGate>(
    service: UInt32, inputs: [UInt64], outputCount: Int, gate: inout G
  ) throws(NativeDeviceError) -> [UInt64] {
    guard service < 256, inputs.count <= 16, outputCount >= 0, outputCount <= 16 else {
      throw .invalidArgument
    }
    var outputs = [UInt64](repeating: 0, count: outputCount)
    let result = inputs.withUnsafeBufferPointer { input in
      outputs.withUnsafeMutableBufferPointer { output in
        gate.enter(
          number: TarwinCall.deviceSlotFirmwareCall,
          registers: CallRegisters(
            handle,
            UInt64(service),
            inputs.isEmpty ? 0 : userAddress(input),
            UInt64(inputs.count),
            outputCount == 0 ? 0 : userAddress(output),
            UInt64(outputCount)))
      }
    }
    try requireSuccess(result)
    guard result.first == UInt64(outputCount), result.second == 0 else { throw .malformedReply }
    return outputs
  }

  /// Close handles whose malformed publication reached the caller's table.
  /// `written` is untrusted kernel evidence, so it is clamped to the buffer
  /// that could have been written.
  private func closePublished<G: NativeGate>(
    _ names: [UInt64], written: UInt64, gate: inout G
  ) {
    let count = min(Int(written), names.count)
    guard count != 0 else { return }
    var published = [UInt64]()
    published.reserveCapacity(count)
    for index in 0..<count where names[index] != 0 { published.append(names[index]) }
    guard !published.isEmpty else { return }
    published.withUnsafeBufferPointer { buffer in
      _ = NativeHandles.closeMany(buffer, gate: &gate)
    }
  }
}

/// PCIe configuration access within the kernel's enumeration-derived filter.
/// The wrapper validates the fixed byte/word/dword shape and the 4 KiB PCIe
/// extent before entering the kernel; policy about which registers may be
/// written remains exclusively the kernel's.
public struct NativeConfigSpace: Equatable {
  public let slot: NativeDeviceSlot

  public init(slot: NativeDeviceSlot) {
    self.slot = slot
  }

  private func validate(offset: UInt32, width: UInt32) -> Bool {
    (width == 1 || width == 2 || width == 4)
      && offset < 4_096 && width <= 4_096 - offset && offset % width == 0
  }

  /// Read one aligned byte, word or dword. Successful kernel reads are
  /// zero-extended into the first result word.
  public func read<G: NativeGate>(
    offset: UInt32, width: UInt32, gate: inout G
  ) throws(NativeDeviceError) -> UInt32 {
    guard validate(offset: offset, width: width) else { throw .invalidArgument }
    let result = gate.enter(
      number: TarwinCall.deviceSlotConfigRead,
      registers: CallRegisters(slot.handle, UInt64(offset), UInt64(width)))
    try requireSuccess(result)
    guard result.first <= UInt64(UInt32.max),
      width == 4 || result.first < (UInt64(1) << UInt64(width * 8))
    else { throw .malformedReply }
    return UInt32(result.first)
  }

  /// Write one aligned byte, word or dword. Writes that move BARs, alter bus
  /// numbers, ACS or IOMMU control, or touch unknown side-effect registers
  /// are refused by the kernel filter; they are never retried or split here.
  public func write<G: NativeGate>(
    offset: UInt32, width: UInt32, value: UInt32, gate: inout G
  ) throws(NativeDeviceError) {
    guard validate(offset: offset, width: width),
      width == 4 || UInt64(value) < (UInt64(1) << UInt64(width * 8))
    else { throw .invalidArgument }
    let result = gate.enter(
      number: TarwinCall.deviceSlotConfigWrite,
      registers: CallRegisters(slot.handle, UInt64(offset), UInt64(width), UInt64(value)))
    try requireSuccess(result)
  }
}

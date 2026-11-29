import KCore

public enum DevicePageRequestKind: UInt8, Equatable, Sendable {
  case pageRequestInterface = 1
  case addressTranslationServices = 2
}

public struct DevicePageRequest: Equatable, Sendable {
  public let kind: DevicePageRequestKind
  public let device: UInt64
  public let pasid: UInt32
  public let process: UInt64
  public let address: UInt64
  public let write: Bool
  public let execute: Bool

  public init(
    kind: DevicePageRequestKind, device: UInt64, pasid: UInt32, process: UInt64,
    address: UInt64, write: Bool, execute: Bool
  ) {
    self.kind = kind
    self.device = device
    self.pasid = pasid
    self.process = process
    self.address = address
    self.write = write
    self.execute = execute
  }
}

public struct SharedVirtualBinding {
  fileprivate var active = false
  fileprivate var device: UInt64 = 0
  fileprivate var pasid: UInt32 = 0
  fileprivate var process: UInt64 = 0
  fileprivate var generation: UInt64 = 0
  public init() {}
}

public struct SharedVirtualBindingHandle: Equatable, Sendable {
  public let slot: Int
  fileprivate let generation: UInt64
}

/// Fixed-capacity shared-virtual-addressing bindings. `process` is the kernel
/// identity of the process page tables in the host model. A device has at most
/// one binding for those tables, and a PASID never names two active processes
/// on the same device. Device requests carry the hardware tuple, not this
/// handle; the handle is only the owner's unbind capability.
public struct SharedVirtualAddressingTable: ~Copyable {
  private let bindings: UnsafeMutableBufferPointer<SharedVirtualBinding>

  public init(bindings: UnsafeMutableBufferPointer<SharedVirtualBinding>) {
    for i in bindings.indices { bindings[i] = SharedVirtualBinding() }
    self.bindings = bindings
  }

  private func index(device: UInt64, pasid: UInt32) -> Int? {
    bindings.indices.first {
      bindings[$0].active && bindings[$0].device == device && bindings[$0].pasid == pasid
    }
  }

  public borrowing func bind(device: UInt64, pasid: UInt32, process: UInt64)
    -> SharedVirtualBindingHandle?
  {
    guard device != 0, process != 0, index(device: device, pasid: pasid) == nil,
      !bindings.indices.contains(where: {
        bindings[$0].active && bindings[$0].device == device && bindings[$0].process == process
      }),
      let slot = bindings.indices.first(where: { !bindings[$0].active }),
      bindings[slot].generation != .max
    else { return nil }
    bindings[slot].generation += 1
    bindings[slot].active = true
    bindings[slot].device = device
    bindings[slot].pasid = pasid
    bindings[slot].process = process
    return SharedVirtualBindingHandle(slot: slot, generation: bindings[slot].generation)
  }

  /// The invalidation closure must remove or acknowledge every device ATC/PRI
  /// translation for this binding before returning true. The binding remains
  /// usable on false; a stale or partial teardown is never published.
  public borrowing func unbind(
    _ handle: SharedVirtualBindingHandle,
    invalidateDevice: (UInt64, UInt32, UInt64) -> Bool
  ) -> Bool {
    guard bindings.indices.contains(handle.slot), bindings[handle.slot].active,
      bindings[handle.slot].generation == handle.generation
    else { return false }
    let device = bindings[handle.slot].device
    let pasid = bindings[handle.slot].pasid
    let process = bindings[handle.slot].process
    guard invalidateDevice(device, pasid, process) else { return false }
    let generation = bindings[handle.slot].generation
    bindings[handle.slot] = SharedVirtualBinding()
    bindings[handle.slot].generation = generation
    return true
  }

  /// §13.12 full device fault servicing: like a CPU fault, the binding is
  /// validated, the mapping permission checked and the backing restored —
  /// compressed and swapped pages are as transparent to the device as they
  /// are to the CPU. The result is exactly the translation permission the
  /// device context may publish; an unbind-able or unresolvable request is an
  /// exception and never publishes a translation to unbacked memory.
  public borrowing func serviceFault(
    _ request: DevicePageRequest,
    userSpace: borrowing UserAddressSpace,
    space: borrowing MemoryObjectSpace,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    fileReadAhead: FileReadAheadContext? = nil
  ) -> ObjectFaultResolution {
    guard let slot = index(device: request.device, pasid: request.pasid),
      bindings[slot].process == request.process
    else { return .exception }
    return userSpace.resolveFault(
      space: space, address: request.address, write: request.write, execute: request.execute,
      frameScratch: frameScratch, compressedPool: &pool,
      ledger: &ledger, key: key, swapInput: swapInput,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
      upgradeFilePage: upgradeFilePage, fileReadAhead: fileReadAhead)
  }

  /// Service a device page request through the same mapping permission path
  /// used for a CPU fault. The caller supplies the process page tables that
  /// correspond to the process identity in the binding.
  public borrowing func service(
    _ request: DevicePageRequest, space: borrowing UserAddressSpace
  ) -> MappingInfo? {
    guard let slot = index(device: request.device, pasid: request.pasid),
      bindings[slot].process == request.process
    else { return nil }
    return space.lookup(request.address, write: request.write, execute: request.execute)
  }
}

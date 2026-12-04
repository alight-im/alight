import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinGPU
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

@_semantics("tarwin.context.any")
private func failure(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 5)) }

/// The kernel's context for the device-local memory of a GPU or accelerator
/// driver's thread (Tarwin §22.1): the native call context of its process,
/// the device space whose slots own the memory apertures, and the kernel's
/// device memory space. The four operations are the calls
/// `MmioRange.describeMemory`, `releaseMemory`, `mapMemory` and
/// `unmapMemory` (decision GP-060), which a kernel serves by registering
/// `DeviceMemoryCalls` over this context; it calls
/// `KernelDeviceMemorySpace.revoke(group:)` from its group teardown's
/// `revokeMaps` and `KernelDeviceMemorySpace.withdraw(client:)` when a
/// process's address space goes.
///
/// Every operation names the aperture's `MmioRange` with `MAP` and `MANAGE`
/// and is refused to any process but the one holding the range's slot.
/// Common status: 2 a name is invalid, 3 a name is of the wrong type, 4 a
/// right is missing or the range is another process's, 70 the slot's lease
/// is revoked or its device gone.
@safe
public struct KernelGpuMemoryContext<M: DeviceMemoryCallMachine> {
  public var calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelDeviceMemorySpace>

  /// `space` is pinned kernel storage that outlives the call, built over
  /// the device space of the kernel `calls` runs in.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(calls: KernelCallContext<M>, space: UnsafePointer<KernelDeviceMemorySpace>) {
    self.calls = calls
    unsafe self.space = space
  }

  /// Run `body` on the range `name` names, under the device lock, when the
  /// caller holds the range's slot under a live lease.
  // Invariant: `space` is the pinned storage the initializer was promised;
  // the range's header is referenced for the body.
  private mutating func withRange(
    _ name: UInt64,
    _ body: (UnsafePointer<ObjectHeader>, GroupLease, MmioAperture) -> CallResult
  ) -> CallResult {
    let space = unsafe self.space
    let owner = unsafe calls.process.pointee.koid
    return unsafe calls.resolve(
      name, kind: TarwinKind.mmioRange, need: KernelDeviceMemorySpace.rangeRights
    ) { range in
      unsafe space.pointee.devices.pointee.withBinding { registry, lookup -> CallResult in
        guard let binding = unsafe lookup(range), unsafe binding.range == range else {
          return failure(70)
        }
        guard binding.lease.process == owner else { return failure(4) }
        guard registry.activeSlot(binding.lease, process: owner, node: binding.node) != nil,
          let node = registry.node(binding.node),
          binding.apertureIndex >= 0, binding.apertureIndex < node.device.mmio.count
        else { return failure(70) }
        return unsafe body(range, binding.lease, node.device.mmio[binding.apertureIndex])
      }
    }
  }

  /// Run `body` on the process `name` names with a reference held. The
  /// handle only names the client: no right is asked of it (TW-037).
  // Invariant: The client's header is referenced from its lookup until the
  // body returns.
  private mutating func withClient(
    _ name: UInt64, _ body: (inout Self, UnsafePointer<ObjectHeader>) -> CallResult
  ) -> CallResult {
    let machine = calls.machine
    var client: UnsafePointer<ObjectHeader>? = nil
    let named = unsafe calls.resolve(name, kind: TarwinKind.process, need: 0) { header in
      guard unsafe header.pointee.retainIfLive() else { return failure(1) }
      unsafe client = header
      return CallResult()
    }
    guard named.status == 0, let client = unsafe client else { return named }
    defer { if unsafe client.pointee.release() == .destroy { unsafe machine.destroy(client) } }
    return unsafe body(&self, client)
  }

  /// Describe `bytes` at `offset` of the memory aperture `range` names as
  /// one device-local memory allocated for the process `client` names, and
  /// charge it to that process's footprint (§22.1 rules 1 and 2). Answers
  /// the memory's name in `first`. Status besides the common ones: 1 the
  /// span is empty, not whole pages or not inside the aperture, or the
  /// client is exiting; 4 also when the aperture is one of registers, not
  /// of memory; 22 the span shares bytes with memory already described; 30
  /// no record is free or the client's footprint limit refuses the bytes.
  // Invariant: `space` is the pinned storage the initializer was promised;
  // the range and client headers are referenced for their bodies.
  public mutating func describeMemory(range: UInt64, client: UInt64, offset: UInt64, bytes: UInt64)
    -> CallResult {
    let space = unsafe self.space
    let machine = calls.machine
    return unsafe withClient(client) { context, client in
      var released: UnsafePointer<ObjectHeader>? = nil
      let result = unsafe context.withRange(range) { header, lease, aperture in
        // Registers are never shared with another process (§19.3).
        guard aperture.frameBuffer else { return failure(4) }
        let page = machine.registerPageBytes
        guard page != 0, page & (page - 1) == 0, bytes != 0, (offset | bytes) & (page - 1) == 0,
          aperture.range.base & (page - 1) == 0, offset < aperture.range.length,
          bytes <= aperture.range.length - offset
        else { return failure(1) }
        switch unsafe space.pointee.reserveMemory(
          range: header, lease: lease, physical: aperture.range.base + offset, bytes: bytes,
          client: client)
        {
        case .overlap: return failure(22)
        case .full: return failure(30)
        case .reserved(let at):
          let charge = unsafe machine.chargeDeviceMemory(client: client, bytes: bytes)
          let settled = unsafe space.pointee.settleMemory(at, charged: charge == .charged)
          unsafe released = settled.released
          switch charge {
          case .charged: return unsafe CallResult(first: settled.name)
          case .overLimit: return failure(30)
          case .clientExiting: return failure(1)
          }
        }
      }
      unsafe space.pointee.drop(released, machine: machine)
      return result
    }
  }

  /// Release the described memory `memory` of `range`: its charge ends and
  /// its bytes can be described again. Status besides the common ones: 1 no
  /// such memory of this range; 22 it is still mapped.
  // Invariant: `space` is the pinned storage the initializer was promised.
  public mutating func releaseMemory(range: UInt64, memory: UInt64) -> CallResult {
    let space = unsafe self.space
    let machine = calls.machine
    var target: UnsafePointer<ObjectHeader>? = nil
    let found = unsafe withRange(range) { header, _, _ in
      unsafe target = header
      return CallResult()
    }
    // A slot revoked since released the memory itself.
    guard found.status == 0, let target = unsafe target else { return found }
    // Outside the device lock: the range's address is only compared, and a
    // revocation that ran in between leaves no such memory.
    let code = unsafe space.pointee.release(memory, range: target, machine: machine)
    return code == 0 ? CallResult() : failure(code)
  }

  /// Map the described memory `memory` of `range` into the process `client`
  /// names (§22.1 rule 1), read-only unless `writable`. Answers the address
  /// in `first` and the mapping's name in `second`. The mapping is
  /// write-combining and never executable, and is removed with the driver's
  /// slot. Status besides the common ones: 1 no such memory of this range,
  /// or the client or the process the memory is charged to is exiting; 10
  /// the platform cannot map device memory never-executable; 30 no record
  /// or address space memory is free.
  // Invariant: `space` is the pinned storage the initializer was promised;
  // the range and client headers are referenced for their bodies.
  public mutating func mapMemory(range: UInt64, memory: UInt64, client: UInt64, writable: Bool)
    -> CallResult {
    let space = unsafe self.space
    let machine = calls.machine
    return unsafe withClient(client) { context, client in
      var released: UnsafePointer<ObjectHeader>? = nil
      // Under the device lock: a revocation of the group is either before
      // this, and the range has no binding, or after it, and finds the
      // mapping recorded.
      let result = unsafe context.withRange(range) { header, _, _ in
        switch unsafe space.pointee.reserveMapping(
          memory, range: header, client: client, writable: writable)
        {
        case .unknown, .ended: return failure(1)
        case .full: return failure(30)
        case .reserved(let at, let mapping):
          let outcome = unsafe machine.mapDeviceMemory(mapping, client: client)
          guard case .mapped(let address) = outcome else {
            unsafe released = space.pointee.settleMapping(at, address: nil)
            switch outcome {
            case .outOfMemory: return failure(30)
            case .unsupported: return failure(10)
            default: return failure(1)
            }
          }
          unsafe released = space.pointee.settleMapping(at, address: address)
          return CallResult(first: address, second: mapping.name)
        }
      }
      unsafe space.pointee.drop(released, machine: machine)
      return result
    }
  }

  /// Remove the mapping `mapping` of memory of `range` from its client.
  /// Status besides the common ones: 1 no such mapping of this range; 22
  /// the unmapping has not reached every CPU yet; ask again.
  // Invariant: `space` is the pinned storage the initializer was promised.
  public mutating func unmapMemory(range: UInt64, mapping: UInt64) -> CallResult {
    let space = unsafe self.space
    let machine = calls.machine
    var target: UnsafePointer<ObjectHeader>? = nil
    let found = unsafe withRange(range) { header, _, _ in
      unsafe target = header
      return CallResult()
    }
    guard found.status == 0, let target = unsafe target else { return found }
    let code = unsafe space.pointee.unmap(mapping, range: target, machine: machine)
    return code == 0 ? CallResult() : failure(code)
  }
}

/// The four device-local memory calls of the calling thread (decision
/// GP-060). A kernel registers `DeviceMemoryCalls(memory)`.
extension KernelGpuMemoryContext: DeviceMemoryCallContext {}

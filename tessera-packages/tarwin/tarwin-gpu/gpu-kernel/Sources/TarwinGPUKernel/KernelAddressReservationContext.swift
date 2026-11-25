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

/// The kernel's context for placing the GPU address spaces a driver's
/// thread makes (Tarwin §13.9, §22.1 rule 3, Appendix A.2): the native call
/// context of its process and the kernel's reservation space. The two
/// operations are the calls `DeviceSlot.reserveAddresses` and
/// `DeviceSlot.releaseAddresses` (decision GP-064), which a kernel serves
/// by registering `AddressReservationCalls` over this context; it calls
/// `KernelAddressReservationSpace.revoke(group:)` from its group teardown
/// and `withdraw(client:)` when a process's address space goes.
///
/// Both operations name the caller's `DeviceSlot` with `MANAGE` and are
/// refused to any process but the one holding the slot, and name the client
/// by a `Process` handle of which no right is asked (TW-037). Common
/// status: 2 a name is invalid, 3 a name is of the wrong type, 4 a right is
/// missing or the slot is another process's, 70 the slot's lease is revoked
/// or its device gone.
@safe
public struct KernelGpuAddressContext<M: AddressReservationCallMachine> {
  public var calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelAddressReservationSpace>

  /// `space` is pinned kernel storage that outlives the call, built over
  /// the device and task spaces of the kernel `calls` runs in.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(calls: KernelCallContext<M>, space: UnsafePointer<KernelAddressReservationSpace>) {
    self.calls = calls
    unsafe self.space = space
  }

  /// Run `body` under the device lock with the live lease of the slot
  /// `name` names, when the caller's process holds it.
  // Invariant: `space` is the pinned storage the initializer was promised;
  // the slot's header is referenced for the body.
  private mutating func withLease(_ name: UInt64, _ body: (GroupLease) -> CallResult)
    -> CallResult
  {
    let space = unsafe self.space
    let owner = unsafe calls.process.pointee.koid
    return unsafe calls.resolve(
      name, kind: TarwinKind.deviceSlot, need: KernelAddressReservationSpace.slotRights
    ) { header in
      let answered = unsafe space.pointee.devices.pointee.withSlot(header) {
        lease, _, _, _, _ -> CallResult in
        guard lease.process == owner else { return failure(4) }
        return body(lease)
      }
      return answered ?? failure(70)
    }
  }

  /// Run `body` on the process `name` names with a reference held.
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

  /// Reserve `bytes` of the GPU region of the process `client` names for
  /// one address space the caller's driver makes for it, at a position the
  /// kernel draws with 24 bits of entropy. Answers the base in `first`; the
  /// range is `bytes` long and shares no address with another GPU address
  /// space of that process. Status besides the common ones: 1 the size is
  /// zero, not a multiple of the kernel's granule or too large to be placed
  /// with full entropy, or the client is exiting; 22 the kernel's generator
  /// has no word ready, ask again; 30 no record is free, the client holds
  /// as many address spaces as a process can, or no free range is long
  /// enough.
  // Invariant: `space` is the pinned storage the initializer was promised.
  public mutating func reserveAddresses(slot: UInt64, client: UInt64, bytes: UInt64) -> CallResult {
    let space = unsafe self.space
    let machine = calls.machine
    return unsafe withClient(client) { context, client in
      // Drawn before any lock, and never from the caller's words.
      guard let word = machine.addressReservationWord() else { return failure(22) }
      // Under the device lock: a revocation of the group is either before
      // this, and the slot has no live lease, or after it, and finds the
      // reservation recorded.
      return context.withLease(slot) { lease in
        switch unsafe space.pointee.reserve(
          lease: lease, client: client, bytes: bytes, randomWord: word)
        {
        case .reserved(let base): return CallResult(first: base)
        case .invalid, .clientExiting: return failure(1)
        case .full: return failure(30)
        }
      }
    }
  }

  /// Give back the reservation that begins at `base` in the process
  /// `client` names. The driver does this after the address space in it
  /// retired every translation. Status besides the common ones: 1 the
  /// client has no such reservation made for this slot's device.
  // Invariant: `space` is the pinned storage the initializer was promised.
  public mutating func releaseAddresses(slot: UInt64, client: UInt64, base: UInt64) -> CallResult {
    let space = unsafe self.space
    let machine = calls.machine
    return unsafe withClient(client) { context, client in
      var released: UnsafePointer<ObjectHeader>? = nil
      let result = context.withLease(slot) { lease in
        let ended = unsafe space.pointee.release(lease: lease, client: client, base: base)
        unsafe released = ended.released
        return unsafe ended.found ? CallResult() : failure(1)
      }
      unsafe space.pointee.drop(released, machine: machine)
      return result
    }
  }
}

/// The two address-placement calls of the calling thread (decision GP-064).
/// A kernel registers `AddressReservationCalls(addresses)`.
extension KernelGpuAddressContext: AddressReservationCallContext {}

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

/// The kernel's context for `MmioRange.grantDoorbell` of one thread (Tarwin
/// §22.3): the native call context of its process, the device space whose
/// slots own the register ranges, and the kernel's doorbell space. A kernel
/// registers the provider over it:
///
///     DoorbellGrantCall(doorbells)
///
/// and calls `KernelDoorbellSpace.revoke(group:)` from its group teardown's
/// `revokeMaps` and `KernelDoorbellSpace.withdraw(client:)` when a process's
/// address space goes.
@safe
public struct KernelGpuDoorbellContext<M: DoorbellCallMachine> {
  public var calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelDoorbellSpace>

  /// `space` is pinned kernel storage that outlives the call, built over
  /// the device space of the kernel `calls` runs in.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(calls: KernelCallContext<M>, space: UnsafePointer<KernelDoorbellSpace>) {
    self.calls = calls
    unsafe self.space = space
  }
}

extension KernelGpuDoorbellContext: DoorbellCallContext {
  /// Grant the client named by `query.target` a mapping of the one page at
  /// `query.offset` of the register range named by `query.range`. The range
  /// needs `MAP` and `MANAGE`; the process handle only names the client and
  /// no right is asked of it (TW-037). Answers status only: 1 the offset is
  /// not a page of the range or the client is exiting, 2 a name is invalid,
  /// 3 a name is of the wrong type, 4 a right is missing, the range is
  /// another process's or the page is not a designated doorbell, 10 the
  /// platform cannot keep the page write-only, uncached and never
  /// executable, 22 the page already has a client, 30 no grant record or
  /// address space memory is free, 70 the slot's lease is revoked or its
  /// device gone.
  // Invariant: `space` and the process state are the pinned storage the
  // initializers were promised. The client's header is referenced from its
  // lookup until the end of the call; the range's for the lookup's body.
  public mutating func withLockedCaller(_ query: DoorbellGrantQuery) -> CallResult {
    let space = unsafe self.space
    let machine = calls.machine
    let owner = unsafe calls.process.pointee.koid

    var client: UnsafePointer<ObjectHeader>? = nil
    let named = unsafe calls.resolve(query.target, kind: TarwinKind.process, need: 0) { header in
      guard unsafe header.pointee.retainIfLive() else { return failure(1) }
      unsafe client = header
      return CallResult()
    }
    guard named.status == 0, let client = unsafe client else { return named }
    defer { if unsafe client.pointee.release() == .destroy { unsafe machine.destroy(client) } }

    return unsafe calls.resolve(
      query.range, kind: TarwinKind.mmioRange, need: KernelDoorbellSpace.grantRights
    ) { range in
      var released: UnsafePointer<ObjectHeader>? = nil
      // Under the device lock: a revocation of the group is either before
      // this, and the range has no binding, or after it, and finds the
      // grant mapped.
      let result = unsafe space.pointee.devices.pointee.withBinding {
        registry, lookup -> CallResult in
        guard let binding = unsafe lookup(range), unsafe binding.range == range else {
          return failure(70)
        }
        guard binding.lease.process == owner else { return failure(4) }
        guard registry.activeSlot(binding.lease, process: owner, node: binding.node) != nil,
          let node = registry.node(binding.node),
          binding.apertureIndex >= 0, binding.apertureIndex < node.device.mmio.count
        else { return failure(70) }
        let aperture = node.device.mmio[binding.apertureIndex].range
        let page = machine.registerPageBytes
        guard page != 0, page & (page - 1) == 0, query.offset & (page - 1) == 0,
          aperture.base & (page - 1) == 0, aperture.length >= page,
          query.offset <= aperture.length - page
        else { return failure(1) }
        guard
          let backing = machine.doorbellBacking(
            lease: binding.lease, node: node, apertureIndex: binding.apertureIndex,
            offset: query.offset)
        else { return failure(4) }
        let enforcement = DoorbellEnforcement.decide(
          translation: machine.doorbellTranslation, backing: backing)
        guard enforcement.granted else { return failure(10) }
        switch unsafe space.pointee.reserve(
          range: range, lease: binding.lease, offset: query.offset,
          physical: aperture.base + query.offset, bytes: page, client: client)
        {
        case .busy: return failure(22)
        case .full: return failure(30)
        case .reserved(let at, let mapping):
          let outcome = unsafe machine.mapDoorbell(
            mapping, client: client, enforcement: enforcement)
          unsafe released = space.pointee.settle(at, mapped: outcome == .mapped)
          switch outcome {
          case .mapped: return CallResult()
          case .outOfMemory: return failure(30)
          case .unsupported: return failure(10)
          case .clientExiting: return failure(1)
          }
        }
      }
      unsafe space.pointee.drop(released, machine: machine)
      return result
    }
  }
}

extension KernelCallContext {
  /// Resolve `name` in the caller's table, its type before its rights
  /// (Tarwin §9.3.2), and run `body` on the object with a reference held.
  // Invariant: The header handed to `body` is the pinned one of the lookup.
  mutating func resolve(
    _ name: UInt64, kind: UInt32, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> CallResult
  ) -> CallResult {
    let typed = unsafe withObject(named: name, need: 0) { unsafe $0.pointee.kind == kind }
    switch typed {
    case .invalidHandle: return failure(2)
    case .wrongType, .value(false): return failure(3)
    case .accessDenied: return failure(4)
    case .value(true): break
    }
    let made = unsafe withObject(named: name, need: need) { object -> CallResult in
      // The name may have been closed and reused between the two lookups.
      guard unsafe object.pointee.kind == kind else { return failure(3) }
      return unsafe body(object)
    }
    switch made {
    case .invalidHandle: return failure(2)
    case .wrongType: return failure(3)
    case .accessDenied: return failure(4)
    case .value(let result): return result
    }
  }
}

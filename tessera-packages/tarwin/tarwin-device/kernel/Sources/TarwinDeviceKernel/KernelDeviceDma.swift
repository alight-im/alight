import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinObject
import TarwinSyscall

// The domain a `DmaBuffer.create` reached: its slot object's index in the
// space and the lease it was published under.
private struct ReachedDomain {
  var slot = -1
  var lease: GroupLease? = nil
}

// What `DmaBuffer.create` needs from the kernel while it runs under the
// caller's table lock and the device lock: the machine's DMA hardware and
// the space's buffer pool. `reached` is filled in by the domain visit
// before the query uses any of this.
@unsafe
private struct KernelDmaPlatform<D: DeviceDmaHardware>: DmaCallPlatform {
  var dma: D
  let devices: UnsafePointer<KernelDeviceSpace>
  let reached: UnsafeMutablePointer<ReachedDomain>

  // Invariant: `devices` is the pinned space; `reached` outlives the value.
  @_semantics("tarwin.context.any")
  init(
    dma: D, devices: UnsafePointer<KernelDeviceSpace>,
    reached: UnsafeMutablePointer<ReachedDomain>
  ) {
    unsafe self.dma = dma
    unsafe self.devices = devices
    unsafe self.reached = reached
  }

  @_semantics("tarwin.context.any")
  mutating func size(of memory: UnsafePointer<ObjectHeader>) -> UInt64? {
    unsafe dma.memoryBytes(of: memory)
  }
  @_semantics("tarwin.context.any")
  mutating func randomWord() -> UInt64? { unsafe dma.randomWord() }
  @_semantics("tarwin.context.any")
  mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64 {
    unsafe dma.pin(memory, span: span)
  }
  @_semantics("tarwin.context.any")
  mutating func mapPinned(
    domain: UInt64, address: UInt64, pin: UInt64, span: DmaSpan, memoryReadable: Bool
  ) -> Bool {
    guard let lease = unsafe reached.pointee.lease else { return false }
    return unsafe dma.map(
      lease: lease, address: address, pin: pin, span: span, memoryReadable: memoryReadable)
  }
  // Invariant: `devices` is the pinned space; the call runs inside its
  // `visitDomain` body, whose index `reached` holds.
  @_semantics("tarwin.context.any")
  mutating func allocateBuffer(job: UInt64, domain: UInt64) -> UnsafePointer<ObjectHeader>? {
    let slot = unsafe reached.pointee.slot
    guard slot != -1 else { return nil }
    return unsafe devices.pointee.allocateBuffer(slot: slot, job: job)
  }
  // Invariant: The header is the buffer whose last reference just went.
  @_semantics("tarwin.context.any")
  mutating func reclaimUnpublished(_ buffer: UnsafePointer<ObjectHeader>) {
    _ = unsafe devices.pointee.destroy(buffer)
  }
  // A mapping whose installation could not be undone stays an entry of its
  // domain, its addresses and pin held, until the domain is revoked; there
  // is nothing more to record.
  @_semantics("tarwin.context.any")
  mutating func quarantine(domain: UInt64, mapping: UInt64) {}
  @_semantics("tarwin.context.any")
  mutating func recordDmaMap(lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64) {
    unsafe dma.recordDmaMap(lease: lease, memory: memory, span: span, iova: iova)
  }
}

extension KernelDeviceContext: SlotDomainCallContext {
  /// `DeviceSlot.iommuDomain` (Tarwin §19.2): a handle to the slot's domain
  /// object, for the slot's driver process only. 70 when the slot was
  /// revoked or carries no domain.
  // Invariant: `devices` and the process state are the pinned storage the
  // initializers were promised; the caller's table lock keeps the slot
  // header its handle names alive.
  public mutating func withLockedCaller(_ query: SlotDomainQuery) -> CallResult {
    let devices = unsafe self.devices
    settle()
    let owner = unsafe calls.process.pointee.koid
    return calls.withWriter { table, _ in
      unsafe devices.pointee.withDomainLookup { registry, lookup in
        unsafe query.issue(process: owner, table: &table, registry: registry, lookup: lookup)
      }
    }
  }
}

extension KernelDeviceContext: DmaCreateContext {
  /// `DmaBuffer.create` (Tarwin §19.4): pin a span of a Memory object, map
  /// it into the domain at an address the kernel chooses at random inside
  /// the domain's address space, and install the `DmaBuffer` whose close
  /// retires the mapping.
  // Invariant: As above; the domain header is referenced by the caller's
  // handle under its table lock for the whole visit.
  public mutating func withLockedCaller(_ query: DmaCreateQuery) -> CallResult {
    let devices = unsafe self.devices
    settle()
    var result = create(query)
    if result.status == failure(30).status, unsafe devices.pointee.retiredCount != 0 {
      // The buffer pool may only be waiting for readers to leave: one call
      // starts a grace period, the next ends it.
      unsafe devices.pointee.reclaim()
      unsafe devices.pointee.reclaim()
      result = create(query)
    }
    settle()
    return result
  }

  // Invariant: As above. The pointer to the reached domain is used only
  // inside the closure that made it.
  private mutating func create(_ query: DmaCreateQuery) -> CallResult {
    let devices = unsafe self.devices
    let owner = unsafe calls.process.pointee.koid
    let job = unsafe calls.process.pointee.job
    let dma = calls.machine.dma()
    var reached = ReachedDomain()
    return calls.withWriter { table, _ in
      withUnsafeMutablePointer(to: &reached) { reached in
        var platform = unsafe KernelDmaPlatform(dma: dma, devices: devices, reached: reached)
        return unsafe devices.pointee.withDomains { registry in
          unsafe query.issue(
            owner: owner, job: job, table: &table, registry: registry, platform: &platform
          ) { header, visit in
            unsafe devices.pointee.visitDomain(header) { slot, binding, domain in
              unsafe reached.pointee = ReachedDomain(slot: slot, lease: binding.lease)
              return visit(binding, &domain)
            } ?? failure(70)
          }
        }
      }
    }
  }
}

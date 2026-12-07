import TarwinArchHostedMachine
import TarwinMM

// Section 13.12 on the hosted IOMMU. tarwin-mm owns the fixed binding
// table, process/page-table epochs and permission decisions; the hosted
// unit owns PASIDs, page requests, device translation caches and the actual
// DMA path. This port joins those two ownership boundaries without giving
// either one the other's state.

/// One page request taken from the hosted IOMMU and authenticated against
/// tarwin-mm's binding table.
///
/// `hardware` retains the request group the device is waiting on. It is
/// public because the composition sometimes needs exact diagnostics, but
/// callers must answer it through `answer(_:_:)` rather than calling the
/// IOMMU directly: the adapter owns the ordering between authentication,
/// fault servicing and response delivery.
public struct HostedSharedPageRequest: Sendable {
  /// The production kernel request, including process identity and the
  /// exact page-table epoch of the binding that raised it.
  public let request: DevicePageRequest
  /// The hosted hardware request, including the device's response group.
  public let hardware: HostedPageRequest

  public init(request: DevicePageRequest, hardware: HostedPageRequest) {
    self.request = request
    self.hardware = hardware
  }
}

/// The outcome of trying to take and service one hosted page request.
public enum HostedSharedPageService: Equatable, Sendable {
  /// No device request was queued.
  case empty
  /// The production permission check succeeded and the device was told to
  /// repeat its access.
  case serviced
  /// The request was authenticated but the process mapping did not permit
  /// the access; the device received the invalid answer.
  case invalid
  /// A request left over from a retired binding was answered invalid.
  case stale
  /// The answer could not be delivered because the hardware binding or
  /// outstanding request had already disappeared.
  case undelivered
}

private struct HostedSharedTuple: Hashable {
  let device: UInt64
  let pasid: UInt32
}

/// The shared-virtual-addressing composition edge of one hosted IOMMU.
///
/// Construction reserves fixed binding and process registration storage.
/// Registration maps Tarwin's nonzero process identity to the hosted page
/// table that represents that process. `bind` then performs the two-sided
/// publication: tarwin-mm's fixed table allocates the nonzero page-table
/// epoch and rejects duplicate device/PASID or device/process bindings,
/// while the hosted IOMMU binds exactly the registered hardware table to
/// the PASID. If the hardware half refuses, the production binding is
/// rolled back before false is returned.
///
/// The object deliberately does not serialize internally. A kernel
/// composition serializes it with the memory-owner lock that already
/// protects process page-table mutation, exactly as it does for the rest
/// of tarwin-mm's fixed tables. Device DMA itself remains asynchronous
/// hardware behavior inside `HostedIOMMU`.
public final class HostedSharedVirtualAddressing {
  /// The hosted unit this composition drives.
  public let unit: HostedIOMMU
  /// Maximum simultaneous production bindings.
  public let bindingCapacity: Int
  /// Maximum registered process tables.
  public let processCapacity: Int

  private let bindingStorage: UnsafeMutableBufferPointer<SharedVirtualBinding>
  private let indexStorage: UnsafeMutablePointer<SharedVirtualAddressingIndex>
  private var processes: [UInt64: HostedTranslationTable]
  private var tuples: [HostedSharedTuple: UInt64]
  /// Exact active-binding counts keyed by owner. These small indexes keep
  /// process and device teardown admission constant-time rather than a scan
  /// of unrelated bindings as the machine grows.
  private var processBindingCounts: [UInt64: Int]
  private var deviceBindingCounts: [UInt64: Int]
  /// Requests consumed as stale because their production binding retired
  /// while they were queued. The invalid answers are still delivered to
  /// the device; this count is observability for the lost race.
  public private(set) var staleRequestCount = 0

  /// Create the port with caller-visible fixed capacities. Nil when either
  /// capacity is negative. Storage is allocated once here; bind, unbind,
  /// request conversion and invalidation never grow it.
  public init?(unit: HostedIOMMU, bindingCapacity: Int = 256, processCapacity: Int = 256) {
    guard bindingCapacity >= 0, processCapacity >= 0 else { return nil }
    self.unit = unit
    self.bindingCapacity = bindingCapacity
    self.processCapacity = processCapacity
    bindingStorage = UnsafeMutableBufferPointer<SharedVirtualBinding>.allocate(
      capacity: bindingCapacity)
    bindingStorage.initialize(repeating: SharedVirtualBinding())
    indexStorage = UnsafeMutablePointer<SharedVirtualAddressingIndex>.allocate(capacity: 1)
    indexStorage.initialize(to: SharedVirtualAddressingIndex())
    processes = [:]
    processes.reserveCapacity(processCapacity)
    tuples = [:]
    tuples.reserveCapacity(bindingCapacity)
    processBindingCounts = [:]
    processBindingCounts.reserveCapacity(processCapacity)
    deviceBindingCounts = [:]
    deviceBindingCounts.reserveCapacity(bindingCapacity)
    // The production table's plain initializer owns the one-time free-list
    // and epoch publication in caller-pinned storage. Later operations use
    // the stateless continuing veneer; without this initialization their
    // first bind sees the zero value's empty free list and is refused.
    _ = SharedVirtualAddressingTable(bindings: bindingStorage, index: indexStorage)
  }

  deinit {
    bindingStorage.deinitialize()
    bindingStorage.deallocate()
    indexStorage.deinitialize(count: 1)
    indexStorage.deallocate()
  }

  /// Register the hosted translation table behind a nonzero process
  /// identity. False refuses a duplicate, capacity exhaustion, a table of
  /// the wrong page size, or replacement of a live registration. The table
  /// object is retained by identity only; the process owner continues to
  /// own its memory.
  @discardableResult
  public func registerProcess(_ process: UInt64, table: HostedTranslationTable) -> Bool {
    guard process != 0, processes[process] == nil, processes.count < processCapacity,
      table.pageBytes == unit.pageBytes
    else { return false }
    processes[process] = table
    return true
  }

  /// Remove a process registration. False while any binding still names
  /// it, because tearing down the registration first would make later
  /// hardware requests impossible to authenticate instead of explicitly
  /// stale.
  @discardableResult
  public func unregisterProcess(_ process: UInt64) -> Bool {
    guard processes[process] != nil,
      (processBindingCounts[process] ?? 0) == 0
    else { return false }
    processes[process] = nil
    return true
  }

  /// Enable PASIDs and page requests for an attached device. This is only
  /// the hardware admission step; no process can use the device until
  /// `bind` publishes both halves of a binding.
  @discardableResult
  public func enableDevice(
    _ device: UInt64, pasidBits: Int = HostedIOMMU.maximumPASIDBits,
    outstandingPageRequests: Int
  ) -> Bool {
    unit.enableSharedAddressing(
      device: device, pasidBits: pasidBits,
      outstandingPageRequests: outstandingPageRequests)
  }

  /// Disable a device's shared addressing once every production binding
  /// for it has been unbound. Refusing while bindings remain prevents the
  /// hardware state from silently orphaning owner-visible capabilities.
  @discardableResult
  public func disableDevice(_ device: UInt64) -> Bool {
    guard (deviceBindingCounts[device] ?? 0) == 0 else { return false }
    return unit.disableSharedAddressing(device: device)
  }

  /// Publish one process binding on both sides. The returned handle is
  /// tarwin-mm's exact unbind capability. Nil leaves neither production
  /// nor hardware state behind.
  public func bind(device: UInt64, pasid: UInt32, process: UInt64)
    -> SharedVirtualBindingHandle?
  {
    guard let table = processes[process], tuples.count < bindingCapacity else { return nil }
    let production = SharedVirtualAddressingTable(
      continuing: bindingStorage, index: indexStorage)
    guard let handle = production.bind(device: device, pasid: pasid, process: process) else {
      return nil
    }
    guard unit.bind(device: device, pasid: pasid, table: table) else {
      let rollback = SharedVirtualAddressingTable(
        continuing: bindingStorage, index: indexStorage)
      _ = rollback.unbind(handle) { _, _, _ in true }
      return nil
    }
    tuples[HostedSharedTuple(device: device, pasid: pasid)] = process
    processBindingCounts[process, default: 0] += 1
    deviceBindingCounts[device, default: 0] += 1
    return handle
  }

  /// Tear down a binding only after every hosted shared translation cache
  /// has been invalidated. The production table remains active if any
  /// hardware step refuses, so a failed teardown never publishes a partial
  /// or unauthenticated binding as if it were gone.
  @discardableResult
  public func unbind(_ handle: SharedVirtualBindingHandle) -> Bool {
    let production = SharedVirtualAddressingTable(
      continuing: bindingStorage, index: indexStorage)
    var removed: HostedSharedTuple?
    let released = production.unbind(handle) { device, pasid, _ in
      // The device may or may not have its own ATC; the ranged/whole forms
      // both answer true for absent cache state. Whole-PASID invalidation
      // is required at binding teardown because teardown covers every
      // translation made under the binding, not one faulting page.
      guard unit.invalidateShared(device: device, pasid: pasid),
        unit.invalidateDeviceShared(device: device, pasid: pasid),
        unit.unbind(device: device, pasid: pasid)
      else { return false }
      removed = HostedSharedTuple(device: device, pasid: pasid)
      return true
    }
    if released, let removed, let process = tuples[removed] {
      tuples[removed] = nil
      if let count = processBindingCounts[process], count > 1 {
        processBindingCounts[process] = count - 1
      } else {
        processBindingCounts[process] = nil
      }
      if let count = deviceBindingCounts[removed.device], count > 1 {
        deviceBindingCounts[removed.device] = count - 1
      } else {
        deviceBindingCounts[removed.device] = nil
      }
    }
    return released
  }

  /// Convert the oldest hardware page request into tarwin-mm's
  /// authenticated request shape. A request whose binding has already
  /// retired is answered invalid immediately and skipped: it must never
  /// become valid again because a later binding reused the same tuple.
  public func takePageRequest() -> HostedSharedPageRequest? {
    while let hardware = unit.takePageRequest() {
      let tuple = HostedSharedTuple(device: hardware.device, pasid: hardware.pasid)
      guard let process = tuples[tuple] else {
        if unit.respond(to: hardware, .invalid) { staleRequestCount += 1 }
        continue
      }
      let production = SharedVirtualAddressingTable(
        continuing: bindingStorage, index: indexStorage)
      guard let epoch = production.pageTableEpoch(
        device: hardware.device, pasid: hardware.pasid, process: process)
      else {
        if unit.respond(to: hardware, .invalid) { staleRequestCount += 1 }
        continue
      }
      return HostedSharedPageRequest(
        request: DevicePageRequest(
          kind: .pageRequestInterface, device: hardware.device, pasid: hardware.pasid,
          process: process, address: hardware.address, write: hardware.write,
          execute: false, pageTableEpoch: epoch),
        hardware: hardware)
    }
    return nil
  }

  /// Answer a converted request. False means the hardware no longer has
  /// the request outstanding; callers must treat that as teardown evidence,
  /// not as permission to publish or reuse a translation.
  @discardableResult
  public func answer(
    _ request: HostedSharedPageRequest, _ response: HostedPageResponse
  ) -> Bool {
    unit.respond(to: request.hardware, response)
  }

  /// Take one hardware request, authenticate it through tarwin-mm's exact
  /// epoch and serve it through the caller's production user address
  /// space. A successful permission lookup answers success so the device
  /// retries and reaches the hosted translation; every authenticated
  /// refusal answers invalid without exposing memory. Requests of retired
  /// bindings are consumed as stale invalid answers.
  @discardableResult
  public func serviceNextPageRequest(space: borrowing UserAddressSpace)
    -> HostedSharedPageService
  {
    let staleBefore = staleRequestCount
    while let converted = takePageRequest() {
      let production = SharedVirtualAddressingTable(
        continuing: bindingStorage, index: indexStorage)
      let mapping = production.service(converted.request, space: space)
      let response: HostedPageResponse = mapping == nil ? .invalid : .success
      guard answer(converted, response) else { return .undelivered }
      if mapping != nil { return .serviced }
      return .invalid
    }
    return staleRequestCount > staleBefore ? .stale : .empty
  }

  /// Invalidate the exact range in every device binding of one process.
  /// This is the device half of memory revocation beside processor
  /// shootdown: unmap, protection narrowing, compression, swap and
  /// copy-on-write all call it before reusing backing. The walk visits
  /// only the process's own bindings through tarwin-mm's process-wide
  /// index. Nil means the range itself was malformed; false means hardware
  /// refused during invalidation after the range was valid.
  @discardableResult
  public func invalidateProcess(
    _ process: UInt64, address: UInt64, pageCount: Int
  ) -> Bool? {
    let page = UInt64(unit.pageBytes)
    let limit = UInt64(HostedAddressSpace.userLimit)
    guard process != 0, pageCount > 0, address & (page - 1) == 0, address < limit,
      UInt64(pageCount) <= (limit - address) / page
    else { return nil }

    var complete = true
    let production = SharedVirtualAddressingTable(
      continuing: bindingStorage, index: indexStorage)
    _ = production.forEachActiveBinding(process: process) { device, pasid in
      if !unit.invalidateShared(
        device: device, pasid: pasid, address: address, pageCount: pageCount)
        || !unit.invalidateDeviceShared(
          device: device, pasid: pasid, address: address, pageCount: pageCount)
      {
        complete = false
      }
    }
    return complete
  }

  /// Number of active hardware tuples. Diagnostics and tests use this to
  /// prove exact publication and teardown; it is fixed storage and does
  /// not scan the process registrations.
  public var activeBindingCount: Int { tuples.count }
}

import TarwinIPC
import TarwinObject

/// Initialized storage for one kernel-private Service object. The optional
/// payload lets the compiler own the header's memory lifetime: every slot is
/// initialized empty before the table exists, filled when a service is bound
/// and emptied when that binding is torn down.
public struct ServiceBindingObjectStorage: ~Copyable {
  fileprivate var header: ObjectHeader?
  public init() { self.header = nil }
}

/// Fixed bookkeeping for one kernel-private Service object binding. The
/// object header storage backing the same index starts empty; callers supply
/// initialized, pinned arrays for the table's whole lifetime.
public struct ServiceBindingSlot {
  fileprivate var endpoint: UInt64 = 0
  fileprivate var end: ChannelEnd = .a
  /// Bucket heads live in every slot, including occupied ones. The prev/next
  /// chain links only occupied slots; nextFree links only empty slots. Keeping
  /// all three in the slab avoids a side table or allocation in the kernel.
  fileprivate var bucketHead = -1, prev = -1, next = -1, nextFree = -1
  public init() {}
}

/// The outcome of resolving or creating the Service object bound to one
/// channel endpoint. `duplicate` means the endpoint is already bound;
/// `unavailable` means the object header storage for the slot could not be
/// initialized as a kernel object.
public enum ServiceBindResult {
  case bound(ServiceEnd)
  case duplicate
  case noSpace
  case unavailable
}

/// The outcome of tearing down the binding of one endpoint, carrying the
/// koid of the Service object that was unbound so its teardown can be passed
/// across CPUs (IP-049). `notFound` means the endpoint was never bound or
/// its binding already ended.
public enum ServiceUnbindResult: Equatable {
  case unbound(service: UInt64)
  case notFound
}

/// Bounded creator and index of the private Service objects required by
/// Tarwin §16.4. Composition resolves the peer channel endpoint, asks this
/// table for its binding (creating it on the first Service.receive), and
/// never publishes the service object in a handle table. The table owns the
/// object's sole kernel reference while bound: ServiceEnd values are borrowed
/// witnesses valid only under the owner's channel/service lock. Before
/// unbinding, composition must withdraw waiters and cancel active donations
/// for the endpoint; violating that ordering is a kernel invariant failure.
public struct ServiceBindingTable: ~Copyable {
  private let slots: IPCPinnedSlab<ServiceBindingSlot>
  private let objects: IPCPinnedSlab<ServiceBindingObjectStorage>
  private var freeHead = -1
  public private(set) var count = 0

  public init?(
    slots: UnsafeMutableBufferPointer<ServiceBindingSlot>,
    objects: UnsafeMutableBufferPointer<ServiceBindingObjectStorage>
  ) {
    guard slots.count != 0, slots.count == objects.count,
      unsafe slots.baseAddress != nil, unsafe objects.baseAddress != nil
    else { return nil }
    self.slots = unsafe IPCPinnedSlab(slots)
    self.objects = unsafe IPCPinnedSlab(objects)
    for index in slots.indices {
      self.slots[index].endpoint = 0
      self.slots[index].bucketHead = -1
      self.slots[index].prev = -1
      self.slots[index].next = -1
      self.slots[index].nextFree = index + 1 == slots.count ? -1 : index + 1
    }
    freeHead = 0
  }

  public var capacity: Int { slots.count }

  /// Split-mix the boot-unique endpoint koid before reducing it to a bucket.
  /// The exact endpoint remains authoritative after bucketing; mixing keeps
  /// allocator-order koids from recreating a slot-order scan.
  private func bucket(_ endpoint: UInt64) -> Int {
    fixedBucket(endpoint, slots: slots.count)
  }

  private mutating func link(_ index: Int, endpoint: UInt64) {
    let home = bucket(endpoint)
    slots[index].prev = -1
    slots[index].next = slots[home].bucketHead
    if slots[index].next >= 0 { slots[slots[index].next].prev = index }
    slots[home].bucketHead = index
  }

  private mutating func unlink(_ index: Int, endpoint: UInt64) {
    let home = bucket(endpoint)
    let previous = slots[index].prev
    let next = slots[index].next
    if previous >= 0 { slots[previous].next = next }
    else { slots[home].bucketHead = next }
    if next >= 0 { slots[next].prev = previous }
    slots[index].prev = -1
    slots[index].next = -1
  }

  private func index(ofEndpoint endpoint: UInt64) -> Int? {
    var index = slots[bucket(endpoint)].bucketHead
    while index >= 0 {
      if slots[index].endpoint == endpoint { return index }
      index = slots[index].next
    }
    return nil
  }

  /// The storage address of a live service header. The object slab is pinned
  /// and a live payload never moves until the binding lock releases it, so the
  /// pointer is valid exactly for the witness scope ServiceEnd documents.
  // Invariant: `index` is inside the slab and names a bound endpoint; the
  // caller does not let the pointer outlive the binding/table lock.
  private func objectPointer(at index: Int) -> UnsafeMutablePointer<ObjectHeader>? {
    guard slots.indices.contains(index), slots[index].endpoint != 0,
      objects[index].header != nil
    else { return nil }
    return unsafe withUnsafeMutablePointer(to: &objects[index].header!) { unsafe $0 }
  }

  /// The slot holding an endpoint's binding, below `capacity`: where an owner
  /// keeps its own per-binding state. Stable until the endpoint is unbound.
  public func slot(endpoint: UInt64) -> Int? {
    endpoint == 0 ? nil : index(ofEndpoint: endpoint)
  }

  /// Return the live binding for exactly this pair and end. Because object
  /// koids are never reused, matching the endpoint also rejects a witness
  /// presented for the opposite end or another channel pair.
  public func binding(
    endpoint: UInt64, pair: borrowing ChannelPair, end: ChannelEnd
  ) -> ServiceEnd? {
    guard endpoint != 0, pair.endpointKoid(end) == endpoint,
      let index = index(ofEndpoint: endpoint), let object = unsafe objectPointer(at: index)
    else { return nil }
    return unsafe ServiceEnd(object: UnsafePointer(object), pair: pair, end: end)
  }

  /// Mint and bind a Service object for one channel endpoint. The object has
  /// no rights: it is a scheduler and transport-binding identity, never a
  /// user capability. At most one service may be bound to an endpoint, while
  /// opposite ends of a duplex channel may carry independent services.
  public mutating func bind(
    source: borrowing KoidSource, ownerJob: UInt64,
    pair: borrowing ChannelPair, end: ChannelEnd
  ) -> ServiceBindResult {
    guard ownerJob != 0 else { return .unavailable }
    let endpoint = pair.endpointKoid(end)
    guard endpoint != 0 else { return .unavailable }
    guard index(ofEndpoint: endpoint) == nil else { return .duplicate }
    let free = freeHead
    guard free >= 0,
      let header = ObjectHeader(
        source: source, ownerJob: ownerJob, kind: TarwinKind.service, maximumRights: 0)
    else { return free >= 0 ? .unavailable : .noSpace }
    freeHead = slots[free].nextFree
    slots[free].nextFree = -1
    objects[free].header = consume header
    slots[free].endpoint = endpoint
    slots[free].end = end
    link(free, endpoint: endpoint)
    count += 1
    guard let object = unsafe objectPointer(at: free),
      let service = unsafe ServiceEnd(object: UnsafePointer(object), pair: pair, end: end)
    else {
      preconditionFailure("fresh service object did not form a binding witness")
    }
    return .bound(service)
  }

  private func destroy(_ index: Int) {
    guard let object = unsafe objectPointer(at: index) else { return }
    unsafe precondition(
      object.pointee.release() == .destroy,
      "private service object escaped its binding table")
    _ = objects[index].header.take()
  }

  /// Remove one endpoint binding after its waiters and active calls have been
  /// torn down. The freshly minted object is destroyed here; no handle or
  /// grant may ever keep it alive.
  @discardableResult
  public mutating func unbind(endpoint: UInt64) -> ServiceUnbindResult {
    guard let index = index(ofEndpoint: endpoint), let object = unsafe objectPointer(at: index) else {
      return .notFound
    }
    let service = unsafe object.pointee.koid
    unlink(index, endpoint: endpoint)
    destroy(index)
    slots[index].endpoint = 0
    slots[index].nextFree = freeHead
    freeHead = index
    count -= 1
    return .unbound(service: service)
  }

  /// Teardown convenience for channel-pair destruction. Returns the number of
  /// endpoint bindings removed (zero, one or two).
  @discardableResult
  public mutating func unbindPair(_ pair: borrowing ChannelPair) -> UInt32 {
    var removed: UInt32 = 0
    if case .unbound = unbind(endpoint: pair.endpointKoid(.a)) { removed += 1 }
    if case .unbound = unbind(endpoint: pair.endpointKoid(.b)) { removed += 1 }
    return removed
  }

  deinit {
    for index in slots.indices where slots[index].endpoint != 0 {
      destroy(index)
    }
  }
}

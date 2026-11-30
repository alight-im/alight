import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinMM
import TarwinNet
import TarwinObject
import TarwinSched
import TarwinSync
import TarwinTime

extension KernelState {
  private func addFootprintBytes(_ bytes: UInt64, to total: inout UInt64) {
    total = bytes >= UInt64.max - total ? UInt64.max : total + bytes
  }

  /// Recompute memory-object backing ownership from live access, not creation
  /// order. A backing object's family is every live process that can still
  /// reach it through a handle or a live mapping. A queued IPC grant adds a
  /// non-process owner even when a duplicate handle remains live; a live bound
  /// object with no process family is likewise externally held. nil records
  /// that owner so aliased frames cannot become private merely because the
  /// external reference is outside handle tables.
  /// Only a one-process family makes backing private to a process: killing
  /// any member of a larger family cannot reclaim the backing, and a dead
  /// creator is not a meaningful owner.
  /// Resident frame and compressed block identities are unioned across objects
  /// before charging, so clone/slice aliases count once when their whole live
  /// family is one process and never count in two processes at once.
  func memoryObjectFootprints() -> [TarwindProcessID: UInt64] {
    var families: [(object: MemoryObjectHandle, processes: Set<TarwindProcessID?>)] = []

    func register(_ object: MemoryObjectHandle) -> Int {
      if let index = families.firstIndex(where: { $0.object == object }) { return index }
      families.append((object, []))
      return families.count - 1
    }
    func add(_ process: TarwindProcessID, to object: MemoryObjectHandle) {
      let index = register(object)
      families[index].processes.insert(process)
    }
    func scanMappings(_ object: MemoryObjectHandle, bytes: UInt64) {
      guard bytes != 0 else { return }
      for (process, record) in processes {
        guard let space = record.userSpace,
          space.space.pointee.objectRangeIsMapped(object, offset: 0, length: bytes)
        else { continue }
        add(process, to: object)
      }
    }

    for header in headers where header.pointee.kind == TarwinKind.memory {
      let koid = header.pointee.koid
      guard let object = memoryComposition.object(forKoid: koid),
        let info = memoryComposition.objects.info(object)
      else { continue }
      _ = register(object)
      for (process, record) in processes where record.handleReader.containsObject(header) {
        add(process, to: object)
      }
      if externallyQueued(header) {
        families[register(object)].processes.insert(nil)
      }
      scanMappings(object, bytes: UInt64(info.pages) * UInt64(memoryComposition.objects.pageSize))
    }
    for internalObject in memoryComposition.internalObjectStates() {
      guard let info = memoryComposition.objects.info(internalObject.object) else { continue }
      _ = register(internalObject.object)
      scanMappings(
        internalObject.object,
        bytes: UInt64(info.pages) * UInt64(memoryComposition.objects.pageSize))
    }

    for index in families.indices where families[index].processes.isEmpty {
      families[index].processes.insert(nil)
    }

    var residentFamilies: [(page: ResidentPage, processes: Set<TarwindProcessID?>)] = []
    var compressedFamilies: [(page: CompressedPage, processes: Set<TarwindProcessID?>)] = []
    for family in families {
      guard let info = memoryComposition.objects.info(family.object) else { continue }
      for page in 0..<info.pages {
        if let resident = memoryComposition.objects.residentReference(family.object, page: page) {
          if let index = residentFamilies.firstIndex(where: { $0.page == resident }) {
            residentFamilies[index].processes.formUnion(family.processes)
          } else {
            residentFamilies.append((resident, family.processes))
          }
        }
        if let compressed = memoryComposition.objects.compressedReference(family.object, page: page) {
          if let index = compressedFamilies.firstIndex(where: { $0.page == compressed }) {
            compressedFamilies[index].processes.formUnion(family.processes)
          } else {
            compressedFamilies.append((compressed, family.processes))
          }
        }
      }
    }

    var totals: [TarwindProcessID: UInt64] = [:]
    for resident in residentFamilies {
      guard resident.processes.count == 1, let owner = resident.processes.first.flatMap({ $0 })
      else { continue }
      var total = totals[owner] ?? 0
      addFootprintBytes(UInt64(memoryComposition.objects.pageSize), to: &total)
      totals[owner] = total
    }
    for compressed in compressedFamilies {
      guard compressed.processes.count == 1, let owner = compressed.processes.first.flatMap({ $0 })
      else { continue }
      var total = totals[owner] ?? 0
      addFootprintBytes(compressed.page.storedBytes, to: &total)
      totals[owner] = total
    }
    return totals
  }


  private func uniqueChannelPairs() -> [UnsafeMutablePointer<ChannelPair>] {
    var scanned: [UnsafeMutablePointer<ChannelPair>] = []
    for pair in channelObjects.values where !scanned.contains(pair) { scanned.append(pair) }
    return scanned
  }

  private func externallyQueued(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    uniqueChannelPairs().contains { $0.pointee.containsObject(header) }
  }

  /// Kernel metadata of memory objects themselves: one occupied
  /// `MemoryObjectRecord`, that object's `MemoryObjectPage` entries (the
  /// hosted page-table analog), and one `MemoryComposition.Binding` for
  /// handle-named objects. Ownership follows exactly the backing's live
  /// family — the records exist for precisely as long as the object whose
  /// frames they describe. Mapping-owned internal objects have no binding
  /// and no handle, so their records are private only while exactly one
  /// process still maps them.
  func memoryObjectKernelMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var families: [(object: MemoryObjectHandle, processes: Set<TarwindProcessID?>, named: Bool)] = []

    func register(_ object: MemoryObjectHandle, named: Bool) -> Int {
      if let index = families.firstIndex(where: { $0.object == object }) { return index }
      families.append((object, [], named))
      return families.count - 1
    }
    func add(_ process: TarwindProcessID, to object: MemoryObjectHandle, named: Bool) {
      let index = register(object, named: named)
      families[index].processes.insert(process)
    }
    func scanMappings(_ object: MemoryObjectHandle, bytes: UInt64, named: Bool) {
      guard bytes != 0 else { return }
      for (process, record) in processes {
        guard let space = record.userSpace,
          space.space.pointee.objectRangeIsMapped(object, offset: 0, length: bytes)
        else { continue }
        add(process, to: object, named: named)
      }
    }

    for header in headers where header.pointee.kind == TarwinKind.memory {
      let koid = header.pointee.koid
      guard let object = memoryComposition.object(forKoid: koid),
        let info = memoryComposition.objects.info(object)
      else { continue }
      _ = register(object, named: true)
      for (process, record) in processes where record.handleReader.containsObject(header) {
        add(process, to: object, named: true)
      }
      if externallyQueued(header) {
        families[register(object, named: true)].processes.insert(nil)
      }
      scanMappings(
        object, bytes: UInt64(info.pages) * UInt64(memoryComposition.objects.pageSize), named: true)
    }
    for internalObject in memoryComposition.internalObjectStates() {
      guard let info = memoryComposition.objects.info(internalObject.object) else { continue }
      _ = register(internalObject.object, named: false)
      scanMappings(
        internalObject.object,
        bytes: UInt64(info.pages) * UInt64(memoryComposition.objects.pageSize), named: false)
    }

    var totals: [TarwindProcessID: UInt64] = [:]
    for family in families {
      guard let info = memoryComposition.objects.info(family.object) else { continue }
      var bytes = UInt64(MemoryLayout<MemoryObjectRecord>.stride)
      addFootprintBytes(
        UInt64(MemoryLayout<MemoryObjectPage>.stride) * UInt64(info.pages), to: &bytes)
      if family.named {
        addFootprintBytes(UInt64(MemoryLayout<MemoryComposition.Binding>.stride), to: &bytes)
      }
      var owners = family.processes
      if owners.isEmpty { owners.insert(nil) }
      guard owners.count == 1, let owner = owners.first.flatMap({ $0 }) else { continue }
      var total = totals[owner] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[owner] = total
    }
    return totals
  }

  /// Recompute IPC receive-buffer ownership from the live endpoint family.
  /// Each directional queue is charged to the process that can drain it: the
  /// sole live process able to reach that receiving endpoint. Duplicate
  /// handles in one process count once; an endpoint shared by processes,
  /// queued in IPC, or no longer reachable by a live process makes the queue
  /// external rather than falsely private. The hosted queue storage is
  /// allocated at channel creation, so the exact charge is its fixed payload,
  /// length-record and grant-slot capacity, not merely currently queued bytes.
  func ipcBufferFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    for pair in uniqueChannelPairs() {
      for end in [ChannelEnd.a, ChannelEnd.b] {
        let storage = pair.pointee.incomingStorage(at: end)
        var family = Set<TarwindProcessID?>()
        for (process, record) in processes where record.handleReader.containsObject(storage.endpoint) {
          family.insert(process)
        }
        if family.isEmpty || externallyQueued(storage.endpoint) { family.insert(nil) }
        guard family.count == 1, let owner = family.first.flatMap({ $0 }) else { continue }
        var total = totals[owner] ?? 0
        addFootprintBytes(storage.bytes, to: &total)
        totals[owner] = total
      }
    }
    return totals
  }


  /// The channel pair record is a fixed kernel allocation separate from the
  /// two endpoint object headers and from queue backing storage. Its lifetime
  /// is governed by the pair as a whole, so charge it only when every live
  /// endpoint family reduces to the same single process. A dead endpoint adds
  /// no owner, while a live endpoint shared across processes or queued in IPC
  /// makes the pair external.
  func channelPairMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    let bytes = UInt64(MemoryLayout<ChannelPair>.stride)
    for pair in uniqueChannelPairs() {
      var family = Set<TarwindProcessID?>()
      for end in [ChannelEnd.a, ChannelEnd.b] {
        let endpoint = pair.pointee.incomingStorage(at: end).endpoint
        for (process, record) in processes where record.handleReader.containsObject(endpoint) {
          family.insert(process)
        }
        if externallyQueued(endpoint) { family.insert(nil) }
      }
      if family.isEmpty { family.insert(nil) }
      guard family.count == 1, let owner = family.first.flatMap({ $0 }) else { continue }
      var total = totals[owner] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[owner] = total
    }
    return totals
  }

  private func uniqueEventEndpoints() -> [UnsafeMutablePointer<EventEndpoints>] {
    var scanned: [UnsafeMutablePointer<EventEndpoints>] = []
    for endpoints in eventObjects.values where !scanned.contains(endpoints) {
      scanned.append(endpoints)
    }
    return scanned
  }

  /// Event endpoint records are fixed kernel state distinct from the event
  /// object headers. A standalone event has one endpoint family; a pair uses
  /// the union of both live endpoint families. Dead endpoints contribute no
  /// owner, while sharing or IPC transit makes the record external.
  func eventMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    let bytes = UInt64(MemoryLayout<EventEndpoints>.stride)
    for endpoints in uniqueEventEndpoints() {
      var family = Set<TarwindProcessID?>()
      for (koid, candidate) in eventObjects where candidate == endpoints {
        guard let header = headers.first(where: { $0.pointee.koid == koid }) else { continue }
        let endpoint = UnsafePointer(header)
        for (process, record) in processes where record.handleReader.containsObject(endpoint) {
          family.insert(process)
        }
        if externallyQueued(endpoint) { family.insert(nil) }
      }
      if family.isEmpty { family.insert(nil) }
      guard family.count == 1, let owner = family.first.flatMap({ $0 }) else { continue }
      var total = totals[owner] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[owner] = total
    }
    return totals
  }

  /// An active async-observer entry is fixed object payload of the observed
  /// object: final source-object destruction withdraws every waiter and
  /// releases the slab. Waiter destination ports consume their own port slot
  /// capacity, already charged with that port, so they do not move ownership
  /// of the source object's observer list.
  func observerMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    let bytes = TarwinIPCObservers.SignalRegistry.metadataBytesPerObject
    for koid in signalRegistry.pointee.liveObservedObjects() {
      guard let stored = headers.first(where: { $0.pointee.koid == koid }) else { continue }
      let header = UnsafePointer(stored)
      var family = Set<TarwindProcessID?>()
      for (process, record) in processes where record.handleReader.containsObject(header) {
        family.insert(process)
      }
      if family.isEmpty || externallyQueued(header) { family.insert(nil) }
      guard family.count == 1, let owner = family.first.flatMap({ $0 }) else { continue }
      var total = totals[owner] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[owner] = total
    }
    return totals
  }

  /// Each live timer object owns one fixed slot in the shared timer table.
  /// Unused table capacity is global kernel slack, not an object payload; the
  /// occupied slot follows the movable timer handle family. Arming into a
  /// port does not transfer ownership: closing the last timer handle unregisters
  /// the slot even when its destination port belongs to another process.
  func timerMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    let bytes = UInt64(MemoryLayout<TarwinIPCObservers.TimerSlot>.stride)
    for koid in timerClocks.keys {
      guard let stored = headers.first(where: { $0.pointee.koid == koid }) else { continue }
      let header = UnsafePointer(stored)
      var family = Set<TarwindProcessID?>()
      for (process, record) in processes where record.handleReader.containsObject(header) {
        family.insert(process)
      }
      if family.isEmpty || externallyQueued(header) { family.insert(nil) }
      guard family.count == 1, let owner = family.first.flatMap({ $0 }) else { continue }
      var total = totals[owner] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[owner] = total
    }
    return totals
  }

  /// Endpoint worker records are fixed per-endpoint kernel state whose
  /// occupancy lasts from endpointCreate until object destruction removes
  /// the binding. The endpoint object is one movable kernel object, so the
  /// record follows live handle reachability with IPC transit external,
  /// exactly like timer slots and port payloads. Pump-side protocol state
  /// (connections, listeners, mailboxes and traffic-driven buffers) is
  /// dynamic memory outside this fixed-record audit.
  func endpointWorkerMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    networkWorker.forEachEndpointRecord { koid, bytes in
      guard let stored = headers.first(where: { $0.pointee.koid == koid }) else { return }
      let header = UnsafePointer(stored)
      var family = Set<TarwindProcessID?>()
      for (process, record) in processes where record.handleReader.containsObject(header) {
        family.insert(process)
      }
      if family.isEmpty || externallyQueued(header) { family.insert(nil) }
      guard family.count == 1, let owner = family.first.flatMap({ $0 }) else { return }
      var total = totals[owner] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[owner] = total
    }
    return totals
  }

  /// A port is one movable kernel object, unlike a channel pair. Its fixed
  /// payload is the port wrapper plus the complete preallocated completion
  /// slot slab; the user ring bytes are not kernel memory and are already
  /// represented in the owning address space. Follow live handle reachability,
  /// with IPC transit external, exactly as for other singular objects.
  func portMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    let bytes = UInt64(MemoryLayout<PortObject>.stride)
      + UInt64(256 * MemoryLayout<PortSlot>.stride)
    for object in portObjects.values {
      let header = object.pointee.header
      var family = Set<TarwindProcessID?>()
      for (process, record) in processes where record.handleReader.containsObject(header) {
        family.insert(process)
      }
      if family.isEmpty || externallyQueued(header) { family.insert(nil) }
      guard family.count == 1, let owner = family.first.flatMap({ $0 }) else { continue }
      var total = totals[owner] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[owner] = total
    }
    return totals
  }

  /// Fixed per-process handle-table storage. Unlike object reachability this
  /// storage cannot move between processes: the table is allocated with the
  /// process and destroyed with it, so its exact capacity is charged directly.
  func handleMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    for (process, record) in processes { totals[process] = record.handleTableStorageBytes }
    return totals
  }

  /// Object-header storage follows live reachability, not the minting job or
  /// creator. Duplicate handles in one process count once; cross-process
  /// sharing, IPC transit and kernel-only references are external. A dead or
  /// unreachable header therefore leaves process footprint even though the
  /// hosted arena reclamation itself is deferred.
  func objectMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    let bytes = UInt64(MemoryLayout<ObjectHeader>.stride)
    for header in headers {
      var family = Set<TarwindProcessID?>()
      for (process, record) in processes where record.handleReader.containsObject(UnsafePointer(header)) {
        family.insert(process)
      }
      if family.isEmpty || externallyQueued(UnsafePointer(header)) { family.insert(nil) }
      guard family.count == 1, let owner = family.first.flatMap({ $0 }) else { continue }
      var total = totals[owner] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[owner] = total
    }
    return totals
  }

  /// Fixed process execution, thread-slot and address-space decision storage.
  /// These allocations are inseparable from the live process record, so they
  /// use direct process ownership rather than object reachability.
  func processMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    for (process, record) in processes {
      var total = record.executionMetadataStorageBytes
      if let bytes = record.userSpace?.decisionStorageBytes { addFootprintBytes(bytes, to: &total) }
      totals[process] = total
    }
    return totals
  }

  /// Thread execution state belongs to the process executing the thread.
  /// A thread handle can move or outlive the process for inspection, but it
  /// does not move the machine execution whose state this storage represents.
  func threadMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    for registration in threadObjects.values {
      guard processes[registration.process] != nil else { continue }
      var total = totals[registration.process] ?? 0
      addFootprintBytes(UInt64(MemoryLayout<ThreadExecution>.stride), to: &total)
      totals[registration.process] = total
    }
    return totals
  }

  /// An occupied scheduler slot belongs to the process executing the
  /// registered thread, exactly like `ThreadExecution` storage. The slot is
  /// occupied from scheduler create until remove no matter how the thread
  /// migrates, sleeps or loses realtime admission; sleeping or migrating
  /// state does not release the storage. Slots for threads without a live
  /// executing process are external.
  func schedulerSlotMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    schedulerHeart.cpu.forEachOccupiedSlot { thread in
      guard let registration = threadObjects[thread], processes[registration.process] != nil
      else { return }
      var total = totals[registration.process] ?? 0
      addFootprintBytes(UInt64(BootstrapCPU.slotStorageBytes), to: &total)
      totals[registration.process] = total
    }
    return totals
  }

  /// Active wait-donation edge storage belongs to the process executing the
  /// waiting thread. The donation target may live in another process, but it
  /// neither allocates nor controls the waiter-side edge slot.
  func waitPropagationMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    waitPropagation.forEachActiveWaiter { waiter in
      guard let registration = threadObjects[waiter], processes[registration.process] != nil
      else { return }
      var total = totals[registration.process] ?? 0
      addFootprintBytes(UInt64(MemoryLayout<WaitPropagationSlot>.stride), to: &total)
      totals[registration.process] = total
    }
    return totals
  }

  /// A live job node's storage is sustained by everything that keeps the
  /// registration alive: user handles or IPC transit reach the object, and
  /// member processes (including descendants' members) hold the tree node
  /// open even after every handle closes. The honest family is the union of
  /// both. A sole live process family owns the node; sharing, transit, dead
  /// members, or no live family makes it external. The root job is boot
  /// infrastructure and is never charged to a process.
  func jobNodeMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    let bytes = UInt64(MemoryLayout<JobNode>.stride)
    jobTree.pointee.forEachJob { key in
      guard key != jobTree.pointee.root else { return }
      var family = Set<TarwindProcessID?>()
      if let header = headers.first(where: {
        $0.pointee.kind == TarwinKind.job && $0.pointee.koid == key.id
      }) {
        for (process, record) in processes
        where record.handleReader.containsObject(UnsafePointer(header)) {
          family.insert(process)
        }
        if externallyQueued(UnsafePointer(header)) { family.insert(nil) }
      } else {
        family.insert(nil)
      }
      jobTree.pointee.visitMembers(of: key) { member in
        if let process = processObjects[member.id], processes[process] != nil {
          family.insert(process)
        } else {
          family.insert(nil)
        }
      }
      guard !family.isEmpty else { family.insert(nil); return }
      guard family.count == 1, let owner = family.first.flatMap({ $0 }) else { return }
      var total = totals[owner] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[owner] = total
    }
    return totals
  }

  /// Every pending continuation occupies exactly one queue sleeper slot.
  /// That slot belongs to the process whose syscall is blocked; the wait key,
  /// object, port or donation target does not control its lifetime.
  func waitSleeperMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    for wait in pending.values {
      guard processes[wait.process] != nil else { continue }
      var total = totals[wait.process] ?? 0
      addFootprintBytes(UInt64(MemoryLayout<AddressSleeper>.stride), to: &total)
      totals[wait.process] = total
    }
    return totals
  }

  /// An armed internal timeout slot belongs to the process that owns the
  /// pending continuation. Unlike user timer objects, these slots are not
  /// movable kernel objects and cannot be armed independently of a wait.
  func operationTimeoutMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals: [TarwindProcessID: UInt64] = [:]
    timers.pointee.forEachActiveCookie { cookie in
      let continuation = TarwindContinuationID(value: cookie)
      guard let wait = pending[continuation], processes[wait.process] != nil else { return }
      var total = totals[wait.process] ?? 0
      addFootprintBytes(UInt64(MemoryLayout<TarwinTime.TimerSlot>.stride), to: &total)
      totals[wait.process] = total
    }
    return totals
  }

  func fixedMetadataFootprints() -> [TarwindProcessID: UInt64] {
    var totals = handleMetadataFootprints()
    for (process, bytes) in memoryObjectKernelMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in jobNodeMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in waitSleeperMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in operationTimeoutMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in schedulerSlotMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in waitPropagationMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in threadMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in observerMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in timerMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in endpointWorkerMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in eventMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in portMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in channelPairMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in processMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    for (process, bytes) in objectMetadataFootprints() {
      var total = totals[process] ?? 0
      addFootprintBytes(bytes, to: &total)
      totals[process] = total
    }
    return totals
  }

  func exactFootprint(
    of record: KernelProcess, memoryObjects: [TarwindProcessID: UInt64]? = nil,
    ipcBuffers: [TarwindProcessID: UInt64]? = nil,
    fixedMetadata: [TarwindProcessID: UInt64]? = nil
  ) -> UInt64 {
    var total = record.hosted?.space.footprint ?? 0
    if let process = processObjects[record.processHeader.pointee.koid] {
      if let bytes = (memoryObjects ?? memoryObjectFootprints())[process] {
        addFootprintBytes(bytes, to: &total)
      }
      if let bytes = (ipcBuffers ?? ipcBufferFootprints())[process] {
        addFootprintBytes(bytes, to: &total)
      }
      if let bytes = (fixedMetadata ?? fixedMetadataFootprints())[process] {
        addFootprintBytes(bytes, to: &total)
      }
    }
    return total
  }

  /// Memory-object ownership can change through memory, handle, channel,
  /// launch or process-lifecycle calls. The hosted kernel is serialized and
  /// fixed-capacity, so recomputing every family after each syscall mutation
  /// boundary is the conservative integration point; it cannot miss a
  /// transfer path, including one whose caller then blocks.
  func synchronizeAllFootprints() {
    let records = processes.map { $0.value }
    let memoryObjects = memoryObjectFootprints()
    let ipcBuffers = ipcBufferFootprints()
    let fixedMetadata = fixedMetadataFootprints()
    for record in records {
      guard processes.values.contains(where: { $0 === record }) else { continue }
      synchronizeFootprint(
        record, memoryObjects: memoryObjects, ipcBuffers: ipcBuffers,
        fixedMetadata: fixedMetadata)
    }
  }
}

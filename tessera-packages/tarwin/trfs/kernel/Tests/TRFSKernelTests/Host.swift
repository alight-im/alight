import TRFS
import TRFSKernel
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinObject
import TarwinSync

/// One completion port a test reads the completions of waiting locks from.
struct OnePort: IoPorts, ~Copyable {
  static let koid: UInt64 = 77
  var port: CompletionPort
  var retained = 0
  mutating func retainPort(_ k: UInt64) -> Bool {
    guard k == Self.koid else { return false }
    retained += 1
    return true
  }
  mutating func withLockedPort(_ k: UInt64, _ visit: (inout CompletionPort) -> Void) {
    precondition(k == Self.koid)
    visit(&port)
  }
  mutating func releasePort(_ k: UInt64) { retained -= 1 }
  mutating func wakePort(_ k: UInt64, count: Int) {}
}

/// The pinned storage a file space lives in: a kernel object space with its
/// read epoch, the registered Namespace resource, and the space itself.
final class Host {
  let koids: UnsafeMutablePointer<KoidSource>
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let resources: UnsafeMutablePointer<ResourceDirectory>
  let namespace: UnsafeMutablePointer<ObjectHeader>
  let other: UnsafeMutablePointer<ObjectHeader>
  let files: UnsafeMutablePointer<KernelFileSpace>
  let portSlots: UnsafeMutableBufferPointer<PortSlot>
  private var storage: [UnsafeMutableRawPointer] = []

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  init(objects: Int, lockFiles: Int = 4, waiters: Int = 4, watches: Int = 4, queueBytes: Int = 256) {
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    resources = .allocate(capacity: 1)
    namespace = .allocate(capacity: 1)
    other = .allocate(capacity: 1)
    files = .allocate(capacity: 1)
    portSlots = .allocate(capacity: 16)
    portSlots.initialize(repeating: PortSlot())
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 16)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, 2)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, 2)
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, 2), eventHeaders: slab(ObjectHeader.self, 4),
        eventRecords: slab(EventEndpoints.self, 2), eventIndex: slab(Int.self, 4),
        waitPins: slab(WaitPin.self, 2), pinIndex: slab(Int.self, 16))!)
    let kinds = slab(ResourceSlot.self, 16)
    kinds.initialize(repeating: ResourceSlot())
    resources.initialize(to: ResourceDirectory(slots: kinds)!)
    for header in [namespace, other] {
      header.initialize(
        to: ObjectHeader(
          source: koids.pointee, ownerJob: 1, kind: TarwinKind.resource,
          maximumRights: ResourceDirectory.maximumRights)!)
    }
    precondition(resources.pointee.register(namespace.pointee, kind: .namespace) == .created)
    resources.pointee.seal()
    func buckets(_ entries: Int) -> Int {
      var count = 1
      while count < entries * 2 { count *= 2 }
      return count
    }
    files.initialize(
      to: KernelFileSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        resources: UnsafePointer(resources),
        objectRecords: slab(FileObjectRecord.self, objects),
        objectHeaders: slab(ObjectHeader.self, objects), objectIndex: slab(Int.self, buckets(objects)),
        lockSlots: slab(FileLockSlot.self, lockFiles), lockIndex: slab(Int.self, buckets(lockFiles)),
        lockSegments: slab(TrfsLockSegment.self, lockFiles * 8),
        lockWaiters: slab(TrfsLockWaiter.self, lockFiles * waiters),
        lockPending: slab(FileLockPending.self, lockFiles * waiters),
        watchSlots: slab(FileWatchSlot.self, watches), watchIndex: slab(Int.self, buckets(watches)),
        watchBytes: slab(UInt8.self, watches * queueBytes * 2))!)
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    portSlots.deallocate()
  }


  func port() -> OnePort { OnePort(port: CompletionPort(storage: portSlots)!) }

  /// A File object of `object` on volume 1, mount 1, already published.
  func file(_ object: UInt64) -> FileObjectView {
    let slot = files.pointee.create(
      kind: TarwinKind.file, ownerJob: 1, volume: 1, mount: 1, object: object,
      rights: TrfsRights.read | TrfsRights.write, mode: TrfsOpenMode.read | TrfsOpenMode.write)!
    return files.pointee.view(files.pointee.header(of: slot))!
  }

  /// A Watch object on `object` with `mask`.
  func watch(_ object: UInt64, mask: UInt32, mount: UInt64 = 1) -> FileObjectView {
    let queue = files.pointee.takeWatch()
    precondition(queue != -1)
    files.pointee.armWatch(
      queue,
      TrfsWatch(
        volume: 1, mount: mount, object: object, mask: mask,
        storage: files.pointee.watchStorage(queue))!)
    let slot = files.pointee.create(
      kind: TarwinKind.watch, ownerJob: 1, volume: 1, mount: mount, object: object,
      rights: KernelFileSpace.watchRights, mask: mask, queue: queue)!
    return files.pointee.view(files.pointee.header(of: slot))!
  }

  /// Drop the creator's reference, as the last handle's close does.
  func close(_ object: FileObjectView, finish: (consuming IoReservation, UInt32) -> Void = { _, _ in })
  {
    files.pointee.publish(object.slot) { header in
      precondition(files.pointee.destroy(header, finish: finish))
    }
  }

  /// Run two grace periods: no reader is inside the epoch.
  func reclaimAll() -> Int { files.pointee.reclaim() + files.pointee.reclaim() }
}

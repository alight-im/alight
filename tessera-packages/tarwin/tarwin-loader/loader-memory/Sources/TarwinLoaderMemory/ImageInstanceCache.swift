import TarwinLoader
import TarwinSecurity

// The kernel's per-train image cache (Tarwin.md section 7.2, last
// paragraph: "the kernel caches verified, relocated-read-only-ready images
// per train and maps the same physical pages of code and read-only data into
// every process that loads them"). An instance is found by the running train
// and the image's build identifier; what is found is the pinned state
// `loadProcess` shares between the processes of the instance. Two processes
// that load one image under one train therefore get one instance (one code
// object, one data template, one code-signing record), and the same image
// under another train gets another.
//
// A load is: `acquire` (a hold on the instance and one attachment reserved
// for the load), then `loadProcess`, `loadBoundProcess` or `launchExecutable`
// with the hold's storage and train; a load that is refused, and a process
// that unloads, give the hold back with `release`. The cache's own exclusion
// (the caller's lock) covers `acquire` and `release` only, both logarithmic
// in the instances cached and independent of the processes holding them. A
// hold keeps the instance's storage in place, so the load itself runs under
// the instance's exclusion and loads of different images do not wait for
// one another. The attachment table is one for all instances: its free list
// is touched only here, and an instance's own list of attached processes
// only under that instance's exclusion.

/// One load's hold on a cached instance.
public struct ImageInstanceHold {
  /// The instance's slot in the cache.
  public let slot: Int
  /// The train the instance is cached under, as its code-signing record
  /// holds it: the `train` argument of the load.
  public let train: UInt32
  /// The instance's pinned state with this load's reserved attachment: the
  /// `storage` argument of the load and of its unload.
  public let storage: ImageInstanceStorage
  let instance: UInt64
  let serial: UInt64
}

public enum ImageInstanceAcquire {
  case held(ImageInstanceHold)
  /// Every instance slot holds an instance some process has loaded.
  case noInstance
  /// Every attachment is a load in progress or a process's.
  case noAttachment
}

public enum ImageInstanceRelease: Equatable {
  /// The hold is given back; other loads still hold the instance.
  case released
  /// It was the last hold: the instance left the cache and its slot is free.
  case evicted
  /// The hold is not one of this cache, was released before, or its process
  /// still has the instance loaded. Nothing changed.
  case refused
}

public struct ImageInstanceCache: ~Copyable {
  private var index: ImageSharingCache
  private let codes: UnsafeMutableBufferPointer<ImageCodeState>
  private let datas: UnsafeMutableBufferPointer<ImageDataState>
  private let records: UnsafeMutableBufferPointer<ImageInstanceRecord>
  private let attachments: UnsafeMutableBufferPointer<ImageAttachment>
  private var freeAttachment = -1
  /// Serials given out: one a hold, and the first hold's names the instance.
  private var serials: UInt64 = 0
  /// Loads holding an instance: reserved attachments.
  public private(set) var holds = 0

  /// The cache over storage the caller pins for its lifetime and gives to
  /// nothing else. An instance slot is one element of each of `nodes`,
  /// `codes`, `datas` and `records`; `attachments` bounds the loads of all
  /// instances together. Nil when the four slot buffers differ in size.
  public init?(
    nodes: UnsafeMutableBufferPointer<ImageSharingCacheNode>,
    codes: UnsafeMutableBufferPointer<ImageCodeState>,
    datas: UnsafeMutableBufferPointer<ImageDataState>,
    records: UnsafeMutableBufferPointer<ImageInstanceRecord>,
    attachments: UnsafeMutableBufferPointer<ImageAttachment>
  ) {
    guard nodes.count == codes.count, nodes.count == datas.count, nodes.count == records.count,
      imageCachePinnedMemoryOwnership(
        nodes: nodes, codes: codes, datas: datas, records: records, attachments: attachments)
    else { return nil }
    index = ImageSharingCache(nodes: nodes)
    self.codes = codes
    self.datas = datas
    self.records = records
    self.attachments = attachments
    for i in attachments.indices {
      attachments[i] = ImageAttachment()
      attachments[i].next = i + 1 < attachments.count ? i + 1 : -1
    }
    freeAttachment = attachments.isEmpty ? -1 : 0
  }

  /// Instances cached.
  public var count: Int { index.count }

  /// The train word of a code-signing record for the running train.
  public static func recordTrain(_ train: LoaderTrainVersion) -> UInt32 {
    UInt32(train.year) << 16 | UInt32(train.month) << 8 | UInt32(train.week)
  }

  private func storage(_ slot: Int, attachment: Int) -> ImageInstanceStorage {
    ImageInstanceStorage(
      code: codes.baseAddress! + slot, data: datas.baseAddress! + slot,
      attachments: attachments, record: records.baseAddress! + slot,
      reservedAttachment: attachment)
  }

  /// Hold the instance of the admitted image `code` belongs to under
  /// `runningTrain`, making its slot when no process has it loaded. The
  /// train is the running system's, established by the kernel, never the
  /// image's own note. The caller calls this only for an image the loader
  /// admitted (section 7.2 steps 1 and 2).
  public mutating func acquire(
    _ code: NativeExecutableSegment, runningTrain: LoaderTrainVersion
  ) -> ImageInstanceAcquire {
    let attachment = freeAttachment
    guard attachment >= 0 else { return .noAttachment }
    let serial = serials &+ 1
    guard serial != 0 else { return .noAttachment }
    let key = ImageSharingKey(buildID: code.buildIdentifier, runningTrain: runningTrain)
    let slot: Int
    switch index.acquireVerifiedReady(key, backingToken: { serial }) {
    case .existing(let found):
      slot = found
    case .inserted(let made):
      codes[made] = ImageCodeState()
      codes[made].pooled = true
      datas[made] = ImageDataState()
      records[made] = ImageInstanceRecord()
      slot = made
    case .full, .invalid:
      return .noInstance
    }
    guard let instance = index.backingToken(at: slot) else { return .noInstance }
    serials = serial
    freeAttachment = attachments[attachment].next
    attachments[attachment] = ImageAttachment()
    attachments[attachment].reservation = serial
    holds += 1
    return .held(
      ImageInstanceHold(
        slot: slot, train: Self.recordTrain(runningTrain),
        storage: storage(slot, attachment: attachment), instance: instance, serial: serial))
  }

  /// Give a hold back, after its load was refused or its process unloaded
  /// the instance. The last hold of an instance takes the instance out of
  /// the cache: by then no process has it and nothing of it exists.
  public mutating func release(_ hold: ImageInstanceHold) -> ImageInstanceRelease {
    guard let attachment = hold.storage.reservedAttachment, attachment >= 0,
      attachment < attachments.count, attachments[attachment].space == nil,
      hold.serial != 0, attachments[attachment].reservation == hold.serial,
      index.backingToken(at: hold.slot) == hold.instance,
      let references = index.references(at: hold.slot), references != 0
    else { return .refused }
    let slotStorage = storage(hold.slot, attachment: attachment)
    if references == 1 {
      // Nothing may outlive the entry: an instance that still has a
      // template, a code object or a record keeps its slot and its hold.
      guard slotStorage.isUnloaded else { return .refused }
    }
    guard index.release(at: hold.slot) else { return .refused }
    attachments[attachment] = ImageAttachment()
    attachments[attachment].next = freeAttachment
    freeAttachment = attachment
    holds -= 1
    guard references == 1 else { return .released }
    return index.evictUnreferenced(at: hold.slot) ? .evicted : .released
  }

  /// Whether the index is a well-formed tree and every attachment is either
  /// free or held. For tests and debug builds.
  public func validate() -> Bool {
    var free = 0
    var at = freeAttachment
    while at >= 0 {
      guard at < attachments.count, attachments[at].space == nil,
        attachments[at].reservation == 0, free < attachments.count
      else { return false }
      free += 1
      at = attachments[at].next
    }
    return index.validate() && free + holds == attachments.count
  }
}

import TarwinSecurity

// The frameworks of the running train, by module name, each judged once
// (Tarwin.md section 7.2: "the kernel caches verified,
// relocated-read-only-ready images per train"; steps 1 and 2; section 25.3
// rule 4, "revocation lists ship with every train and are enforced at
// load"). A process that loads a module asks the catalog; the first load of
// an image judges it (signature, expiry, train, CPU target, entitlement
// policy) and builds what every process shares of it (the page index its
// code is verified against at page-in and its export index); every later
// load is one lookup. A refusal is kept too, so an image that does not
// verify is not verified again by every launch that names it.
//
// The catalog is a table over storage the caller pins and serializes with
// its own lock. Judging takes milliseconds and never runs under that lock:
// `open` hands the work to the one caller that found the image unjudged,
// which judges outside the lock and reports with `settle`; a caller that
// meets an image being judged is told to ask again. No operation's cost
// depends on the number of frameworks installed or opened: a name is found
// through a hash of the installed names, and idle images are reclaimed from
// the least recently closed end of a list.
//
// What an answer was judged against (the revocation list, the trust store,
// developer mode, the day certificate validity is measured on) is one
// number, `epoch`. The kernel advances it when any of them changes; an
// answer of an earlier epoch is judged again by the next load, and images
// already loaded are not disturbed (the rule is enforced at load).

/// What the kernel pinned to share an admitted image: the executable
/// segment with its page index and, for a framework, its export index.
/// `token` is the judge's name for the storage behind both.
public struct ImageCatalogBuilt {
  public let code: NativeExecutableSegment
  public let exports: ImageExportIndex?
  public let token: UInt64

  public init(code: NativeExecutableSegment, exports: ImageExportIndex?, token: UInt64) {
    self.code = code
    self.exports = exports
    self.token = token
  }
}

/// An admitted image as every process that loads it sees it.
public struct ImageCatalogImage {
  /// The authenticated file and the module name it is installed under.
  public let file: UnsafeRawBufferPointer
  public let name: UnsafeRawBufferPointer
  public let image: InspectedImage
  /// The entitlements its signed note grants (section 25.4).
  public let entitlements: KernelEntitlements
  public let built: ImageCatalogBuilt

  /// Section 7.2 steps 1 and 2 for one process: the shared judgement and
  /// the one check that is the process's, its fixed `svec` scale
  /// (`TVISA-RT-0002`).
  public func admission(machine: UInt16, processVScale: UInt8?) -> LoaderExecutionAdmission {
    if let refusal = nativeImageProcessScaleRefusal(
      image, file: file, machine: machine, processVScale: processVScale)
    {
      return .refused(refusal)
    }
    return .admitted(image, entitlements)
  }
}

/// One open of a catalog image: it keeps the image and what was built for
/// it in place until `close`.
public struct ImageCatalogHold {
  public let slot: Int
  let serial: UInt64
}

/// An image to judge, handed to exactly one caller.
public struct ImageCatalogWork {
  public let file: UnsafeRawBufferPointer
  public let name: UnsafeRawBufferPointer
  /// What an earlier judgement built, still in use: the judge reports it
  /// back with an admission instead of building again.
  public let built: ImageCatalogBuilt?
}

public enum ImageCatalogOpen {
  /// The image is admitted for this epoch and held.
  case ready(ImageCatalogHold, ImageCatalogImage)
  /// The caller judges the image outside the catalog's lock and calls
  /// `settle` with the hold.
  case judge(ImageCatalogHold, ImageCatalogWork)
  /// Another open is judging the image: ask again once it settled.
  case judging
  /// The image was refused in this epoch.
  case refused(LoaderAdmissionRefusal)
  /// No framework is installed under that name.
  case absent
}

public enum ImageCatalogVerdict {
  /// `nativeImageSharedAdmission` admitted the image; `built` is the
  /// work's own when it had one, otherwise what the judge built.
  case admitted(InspectedImage, KernelEntitlements, ImageCatalogBuilt)
  case refused(LoaderAdmissionRefusal)
}

public enum ImageCatalogSettle {
  case ready(ImageCatalogHold, ImageCatalogImage)
  /// The hold is given back. `discard` is what no process uses any more.
  case refused(LoaderAdmissionRefusal, discard: ImageCatalogBuilt?)
  /// The hold is not one that was handed work. Nothing changed.
  case invalid
}

public enum ImageCatalogClose {
  case closed
  /// It was the last open of an image that is no longer admitted or
  /// installed: the kernel frees what was built for it.
  case discard(ImageCatalogBuilt)
  /// Not a hold of this catalog, or closed before. Nothing changed.
  case invalid
}

public enum ImageCatalogInsert: Equatable {
  case inserted(Int)
  /// A framework is installed under that name.
  case duplicate
  case full
  /// An empty name or file.
  case invalid
}

public enum ImageCatalogRemove {
  /// The image left; `discard` is what was built for it.
  case removed(discard: ImageCatalogBuilt?)
  /// Processes still hold the image: its name is free now and the image
  /// leaves with its last close.
  case withdrawn
  case absent
}

/// Pinned storage of one installed framework. The catalog alone reads it.
public struct ImageCatalogRecord {
  enum State: UInt8 { case free, unjudged, judging, admitted, refused }

  var name = UnsafeRawBufferPointer(start: nil, count: 0)
  var file = UnsafeRawBufferPointer(start: nil, count: 0)
  var hash: UInt64 = 0
  var state = State.free
  /// The epoch `state` was judged in.
  var epoch: UInt64 = 0
  var image: InspectedImage? = nil
  var entitlements: UInt64 = 0
  var refusal = LoaderAdmissionRefusal.invalid
  var built: ImageCatalogBuilt? = nil
  var opens = 0
  var serial: UInt64 = 1
  /// Removed while open: not in the name index any more.
  var withdrawn = false
  /// The next record of the same bucket, or of the free list.
  var chain = -1
  /// Neighbours in the list of admitted images nobody has open.
  var idleOlder = -1
  var idleNewer = -1
  var idle = false

  public init() {}
}

public struct ImageCatalog: ~Copyable {
  private let records: UnsafeMutableBufferPointer<ImageCatalogRecord>
  private let buckets: UnsafeMutableBufferPointer<Int32>
  private var free = -1
  private var idleOldest = -1
  private var idleNewest = -1
  /// Frameworks installed under a name.
  public private(set) var count = 0
  /// Admitted images nobody has open, which `reclaim` can take.
  public private(set) var idleCount = 0
  /// What judgements are valid for; see the head of this file.
  public private(set) var epoch: UInt64 = 1

  /// A catalog over storage pinned for its lifetime. `buckets` is a power
  /// of two of elements, at least one; `records` bounds the frameworks
  /// installed or still held. The two extents are proved disjoint before the
  /// first write so index initialization cannot rewrite catalog records, or
  /// the reverse.
  public init?(
    records: UnsafeMutableBufferPointer<ImageCatalogRecord>,
    buckets: UnsafeMutableBufferPointer<Int32>
  ) {
    guard !buckets.isEmpty, buckets.count.nonzeroBitCount == 1,
      records.count <= Int(Int32.max),
      let recordsExtent = pinnedBufferExtent(records), let bucketsExtent = pinnedBufferExtent(buckets),
      !recordsExtent.overlaps(bucketsExtent)
    else { return nil }
    self.records = records
    self.buckets = buckets
    for at in buckets.indices { buckets[at] = -1 }
    for at in records.indices {
      records[at] = ImageCatalogRecord()
      records[at].chain = at + 1 < records.count ? at + 1 : -1
    }
    free = records.isEmpty ? -1 : 0
  }

  /// Judgements made so far are judged again by the next load of their
  /// image: the revocation list, the trust store, developer mode or the day
  /// changed.
  public mutating func advanceEpoch() { epoch &+= 1 }

  private static func hash(_ name: UnsafeRawBufferPointer) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in name { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
    return hash ^ (hash >> 29)
  }

  private func bucket(_ hash: UInt64) -> Int { Int(hash & UInt64(buckets.count - 1)) }

  private func same(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer) -> Bool {
    guard a.count == b.count else { return false }
    for at in 0..<a.count where a[at] != b[at] { return false }
    return true
  }

  private func find(_ name: UnsafeRawBufferPointer, _ hash: UInt64) -> Int {
    var at = Int(buckets[bucket(hash)])
    while at >= 0 {
      if records[at].hash == hash, same(records[at].name, name) { return at }
      at = records[at].chain
    }
    return -1
  }

  private mutating func unlinkName(_ slot: Int) {
    let head = bucket(records[slot].hash)
    var at = Int(buckets[head])
    if at == slot {
      buckets[head] = Int32(records[slot].chain)
    } else {
      while at >= 0, records[at].chain != slot { at = records[at].chain }
      if at >= 0 { records[at].chain = records[slot].chain }
    }
    records[slot].chain = -1
    count -= 1
  }

  private mutating func release(_ slot: Int) {
    let serial = records[slot].serial &+ 1
    records[slot] = ImageCatalogRecord()
    records[slot].serial = serial
    records[slot].chain = free
    free = slot
  }

  private mutating func leaveIdle(_ slot: Int) {
    guard records[slot].idle else { return }
    let older = records[slot].idleOlder
    let newer = records[slot].idleNewer
    if older >= 0 { records[older].idleNewer = newer } else { idleOldest = newer }
    if newer >= 0 { records[newer].idleOlder = older } else { idleNewest = older }
    records[slot].idleOlder = -1
    records[slot].idleNewer = -1
    records[slot].idle = false
    idleCount -= 1
  }

  private mutating func enterIdle(_ slot: Int) {
    records[slot].idleOlder = idleNewest
    records[slot].idleNewer = -1
    if idleNewest >= 0 { records[idleNewest].idleNewer = slot } else { idleOldest = slot }
    idleNewest = slot
    records[slot].idle = true
    idleCount += 1
  }

  private func held(_ hold: ImageCatalogHold) -> Bool {
    hold.slot >= 0 && hold.slot < records.count && records[hold.slot].serial == hold.serial
      && records[hold.slot].state != .free && records[hold.slot].opens > 0
  }

  /// Whether immutable input bytes are outside the catalog's two mutable
  /// pinned extents. Insertion writes records and buckets, so borrowed name
  /// or file bytes overlapping either extent would be rewritten by the very
  /// operation meant to borrow them.
  func inputDisjoint(_ input: UnsafeRawBufferPointer) -> Bool {
    guard let inputExtent = relocationExtent(input.baseAddress, input.count),
      let recordsExtent = pinnedBufferExtent(records), let bucketsExtent = pinnedBufferExtent(buckets)
    else { return false }
    return !inputExtent.overlaps(recordsExtent) && !inputExtent.overlaps(bucketsExtent)
  }

  private func shared(_ slot: Int) -> ImageCatalogImage? {
    guard let image = records[slot].image, let built = records[slot].built else { return nil }
    return ImageCatalogImage(
      file: records[slot].file, name: records[slot].name, image: image,
      entitlements: KernelEntitlements(mask: records[slot].entitlements), built: built)
  }

  /// Install a framework under `name`. Both buffers stay pinned and
  /// unchanged until the image has left the catalog.
  public mutating func insert(name: UnsafeRawBufferPointer, file: UnsafeRawBufferPointer)
    -> ImageCatalogInsert
  {
    guard !name.isEmpty, !file.isEmpty, inputDisjoint(name), inputDisjoint(file)
    else { return .invalid }
    let hash = Self.hash(name)
    guard find(name, hash) < 0 else { return .duplicate }
    let slot = free
    guard slot >= 0 else { return .full }
    free = records[slot].chain
    records[slot].name = name
    records[slot].file = file
    records[slot].hash = hash
    records[slot].state = .unjudged
    let head = bucket(hash)
    records[slot].chain = Int(buckets[head])
    buckets[head] = Int32(slot)
    count += 1
    return .inserted(slot)
  }

  /// Take the framework installed under `name` out: no later load finds
  /// it. Processes that have it loaded keep it.
  public mutating func remove(name: UnsafeRawBufferPointer) -> ImageCatalogRemove {
    let slot = find(name, Self.hash(name))
    guard slot >= 0 else { return .absent }
    unlinkName(slot)
    guard records[slot].opens == 0 else {
      records[slot].withdrawn = true
      return .withdrawn
    }
    leaveIdle(slot)
    let built = records[slot].built
    release(slot)
    return .removed(discard: built)
  }

  /// Open the framework that provides `module`. The bytes of `module` are
  /// read during the call only.
  public mutating func open(module: UnsafeRawBufferPointer) -> ImageCatalogOpen {
    let slot = find(module, Self.hash(module))
    guard slot >= 0 else { return .absent }
    let current = records[slot].epoch == epoch
    switch records[slot].state {
    case .free: return .absent
    case .judging: return .judging
    case .refused where current: return .refused(records[slot].refusal)
    case .admitted where current:
      guard let image = shared(slot) else { return .refused(.invalid) }
      leaveIdle(slot)
      records[slot].opens += 1
      return .ready(ImageCatalogHold(slot: slot, serial: records[slot].serial), image)
    case .unjudged, .admitted, .refused:
      leaveIdle(slot)
      records[slot].state = .judging
      // The judgement is of the epoch it began in: a change of the trust
      // state while it runs leaves its answer stale, for the next load to
      // judge again.
      records[slot].epoch = epoch
      records[slot].opens += 1
      return .judge(
        ImageCatalogHold(slot: slot, serial: records[slot].serial),
        ImageCatalogWork(
          file: records[slot].file, name: records[slot].name, built: records[slot].built))
    }
  }

  /// The answer to the work `open` handed out with `hold`.
  public mutating func settle(_ hold: ImageCatalogHold, _ verdict: ImageCatalogVerdict)
    -> ImageCatalogSettle
  {
    guard held(hold), records[hold.slot].state == .judging else { return .invalid }
    let slot = hold.slot
    switch verdict {
    case .admitted(let image, let entitlements, let built):
      records[slot].state = .admitted
      records[slot].image = image
      records[slot].entitlements = entitlements.mask
      records[slot].built = built
      return .ready(
        hold,
        ImageCatalogImage(
          file: records[slot].file, name: records[slot].name, image: image,
          entitlements: entitlements, built: built))
    case .refused(let refusal):
      records[slot].state = .refused
      records[slot].refusal = refusal
      records[slot].image = nil
      records[slot].entitlements = 0
      if case .discard(let built) = close(hold) { return .refused(refusal, discard: built) }
      return .refused(refusal, discard: nil)
    }
  }

  /// The judge could not finish the work `open` handed out with `hold`
  /// (it had no memory to build the image's shared state in): the image is
  /// unjudged again, so the next load judges it, and the hold is given
  /// back. Nothing is recorded against the image.
  public mutating func abandon(_ hold: ImageCatalogHold) -> ImageCatalogClose {
    guard held(hold), records[hold.slot].state == .judging else { return .invalid }
    records[hold.slot].state = .unjudged
    records[hold.slot].image = nil
    records[hold.slot].entitlements = 0
    return close(hold)
  }

  /// Give an open back.
  public mutating func close(_ hold: ImageCatalogHold) -> ImageCatalogClose {
    guard held(hold) else { return .invalid }
    let slot = hold.slot
    records[slot].opens -= 1
    guard records[slot].opens == 0 else { return .closed }
    if records[slot].withdrawn {
      let built = records[slot].built
      release(slot)
      if let built { return .discard(built) }
      return .closed
    }
    if records[slot].state == .admitted {
      enterIdle(slot)
      return .closed
    }
    // Refused while processes still ran it: they are gone now.
    if let built = records[slot].built {
      records[slot].built = nil
      return .discard(built)
    }
    return .closed
  }

  /// Under memory pressure: forget the admitted image that has gone unused
  /// longest and hand back what was built for it. Its next load judges it
  /// again. Nil when every admitted image is open.
  public mutating func reclaim() -> ImageCatalogBuilt? {
    let slot = idleOldest
    guard slot >= 0 else { return nil }
    leaveIdle(slot)
    let built = records[slot].built
    records[slot].built = nil
    records[slot].image = nil
    records[slot].entitlements = 0
    records[slot].state = .unjudged
    return built
  }

  /// Whether the table's lists and index agree with its records. For tests
  /// and debug images: linear in the storage.
  public func validate() -> Bool {
    var named = 0
    for head in buckets.indices {
      var at = Int(buckets[head])
      var steps = 0
      while at >= 0 {
        guard at < records.count, records[at].state != .free, !records[at].withdrawn,
          bucket(records[at].hash) == head, steps <= records.count
        else { return false }
        named += 1
        steps += 1
        at = records[at].chain
      }
    }
    guard named == count else { return false }
    var idle = 0
    var at = idleOldest
    var older = -1
    while at >= 0 {
      guard at < records.count, records[at].idle, records[at].idleOlder == older,
        records[at].state == .admitted, records[at].opens == 0, records[at].built != nil,
        idle <= records.count
      else { return false }
      idle += 1
      older = at
      at = records[at].idleNewer
    }
    guard older == idleNewest, idle == idleCount else { return false }
    var unused = 0
    at = free
    while at >= 0 {
      guard at < records.count, records[at].state == .free, unused <= records.count
      else { return false }
      unused += 1
      at = records[at].chain
    }
    var live = 0
    for at in records.indices where records[at].state != .free {
      live += 1
      let record = records[at]
      guard record.idle == (record.state == .admitted && record.opens == 0 && !record.withdrawn),
        record.state != .judging || record.opens > 0,
        !record.withdrawn || record.opens > 0,
        record.state != .admitted || (record.built != nil && record.image != nil)
      else { return false }
    }
    return live + unused == records.count
  }
}

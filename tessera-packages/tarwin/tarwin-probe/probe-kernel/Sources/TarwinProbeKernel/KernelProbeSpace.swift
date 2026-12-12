import Synchronization
import TarwinCallKernel
import TarwinObject
import TarwinProbe
import TarwinProbeEntries
import TarwinSync
import TarwinSyscall

/// Whether an image is signed by this device's key in the probe role.
public enum ProbeImageStanding {
  case authentic
  case refused
  /// The verification workspace is in use; nothing was decided.
  case busy
}

/// The pages of a memory object pinned into the kernel for a probe map.
@safe
public struct ProbeMapMemory {
  /// Nonzero; names the pin to `unpinProbeMap`.
  public let token: UInt64
  /// The object's bytes, readable and writable by the kernel, at an
  /// address that does not change while the pin lasts.
  public let bytes: UnsafeMutableRawBufferPointer
  public init(token: UInt64, bytes: UnsafeMutableRawBufferPointer) {
    self.token = token
    unsafe self.bytes = bytes
  }
}

/// The canonical result of authenticating and inspecting one resident probe
/// image at the `Probe.attach` boundary. `.unsigned` covers every trust or
/// signature refusal, while `.malformed` means the bytes are not the canonical
/// image/manifest pair for the running kernel even if a legacy machine's
/// signature standing was positive.
public enum ProbeImageAdmission {
  case authentic(layout: ProbeImageLayout, manifest: ProbeManifest)
  case unsigned
  case malformed
  case busy
}

/// What `Probe.attach` needs from the kernel besides the call machine
/// (Tarwin §27.4): the device-key check, the page protection of an image's
/// text, and the memory objects that back maps.
public protocol ProbeCallMachine: CallMachine {
  /// Check the detached hybrid signature over exactly `image` against the
  /// trust store's two device public-key halves, with the secure element's
  /// this-device evidence and the revocation fact
  /// (`verifyProbeDeviceImageSignature`). Both buffers are kernel memory
  /// nothing else writes during the call.
  func probeImageStanding(image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer)
    -> ProbeImageStanding
  /// Make the pages holding `text` executable and not writable. False when
  /// the machine cannot.
  func sealProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool
  /// Make them writable and not executable again. No hit is inside.
  func unsealProbeText(_ text: UnsafeMutableRawBufferPointer)
  /// Pin the memory object `memory`, alive for the call, as the backing of
  /// a map of `bytes` bytes. Nil when the object is smaller or cannot be
  /// pinned.
  func pinProbeMap(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> ProbeMapMemory?
  func unpinProbeMap(_ token: UInt64)
  /// Two words of entropy: the key of a hash-table map's keyed hash.
  func probeMapKey() -> (UInt64, UInt64)
  /// Whether every CPU in the exact population `cpus` has its kernel-mode
  /// retired-instruction meter armed. This is exact-population evidence, not
  /// a prefix projection: the answer belongs to one machine composition and
  /// a mismatched population is false rather than an approximation derived
  /// from it. Meters are boot-time reservations and are never disarmed while
  /// probes can be attached; false is fail-closed because a hit whose before
  /// and after readings are both zero has no enforced bound.
  func probeInstructionMetersArmed(cpus: UInt64) -> Bool

  /// Authenticate and inspect exactly the resident image/signature pair as
  /// one canonical admission operation. Implementations built over the
  /// verified-probe trust store override this with the verifier's single
  /// parse-of-authenticated-bytes result; the default below preserves older
  /// machine adapters without letting attach duplicate ELF/manifest parsing.
  func probeImageAdmission(
    image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
    architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion
  ) -> ProbeImageAdmission
}

extension ProbeCallMachine {
  /// Legacy-machine canonical admission. This is deliberately implemented
  /// once here rather than in the attach call: even a machine that exposes
  /// only the older standing bit returns layout and manifest facts parsed by
  /// the same boundary every caller consumes. Verified machines replace the
  /// interior authentication step with their fixed workspace verifier.
  public func probeImageAdmission(
    image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
    architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion
  ) -> ProbeImageAdmission {
    switch unsafe probeImageStanding(image: image, signature: signature) {
    case .busy: return .busy
    case .refused: return .unsigned
    case .authentic: break
    }
    let length = UInt64(image.count)
    guard
      let layout = parseProbeELFImage(
        length: length, architecture: architecture, read: { unsafe image[Int($0)] }),
      let manifest = parseProbeManifest(
        layout.manifestLength, { unsafe image[Int(layout.manifestOffset + $0)] },
        architecture: architecture, hardening: hardening, train: train)
    else { return .malformed }
    return .authentic(layout: layout, manifest: manifest)
  }
}

/// The facts of the running kernel a signed manifest must match, and the
/// map memory one attachment may pin.
public struct ProbeKernelPolicy: Sendable {
  public let architecture: ProbeArchitecture
  public let hardening: UInt64
  public let train: ProbeTrainVersion
  public let cpus: UInt64
  public let byteQuota: UInt64
  public init(
    architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion, cpus: UInt64,
    byteQuota: UInt64
  ) {
    self.architecture = architecture
    self.hardening = hardening
    self.train = train
    self.cpus = cpus
    self.byteQuota = byteQuota
  }
}

/// The space's record for one Probe object.
public struct ProbeRecord: ~Copyable {
  // Stored in the fixed record from `publish` onward, initially claimed but
  // unarmed and armed only by the attach transaction's handle-installation
  // commit. Settlement consumes it after object destruction.
  fileprivate var attachment = ProbeAttachment()
  fileprivate var point: UInt64 = 0
  fileprivate var textBytes = 0
  fileprivate var mapCount = 0
  fileprivate var tokens: InlineArray<64, UInt64> = .init(repeating: 0)
  fileprivate var objects: InlineArray<64, UInt64> = .init(repeating: 0)
  // What the map's cell holds: 0 nothing, else a `ProbeMapKind`.
  fileprivate var owners: InlineArray<64, UInt8> = .init(repeating: 0)
  // Under the gate: the free, retired or grace chain, and the work chain.
  fileprivate var next = -1
  fileprivate var workNext = -1
  fileprivate var dead = false
}

/// The kernel's storage for Probe objects (Tarwin §27.4).
///
/// Nothing is allocated. Each object has a slot of every slab: its record
/// and header, room for its image, the loaded-image record the dispatcher
/// enters, and 64 map owners with their locks and bindings. An object is
/// found from its header address by arithmetic.
///
/// A probe stays attached until the last handle to its object is closed.
/// `destroy` is what the kernel's `CallMachine` hook calls for a `Probe`
/// header; it runs under whatever locks the releasing path holds, so it
/// only queues the object. `settle` detaches with no lock held: the hook
/// point stops entering the image, and once the hits already inside have
/// left, the text is unsealed and the maps are unpinned. While hits are
/// inside the object stays queued and `settle` is called again. A retired
/// slot returns to the pool after the object space's read epoch
/// (`reclaim`).
@safe
public struct KernelProbeSpace: ~Copyable, @unchecked Sendable {
  /// Bytes of one map owner's cell.
  public static var cellBytes: Int { 64 }
  /// Where a ring map's memory holds the count written, the count read and
  /// the first record (PR-049).
  public static var ringHeadOffset: Int { Int(ProbeRingMemoryLayout.headOffset) }
  public static var ringTailOffset: Int { Int(ProbeRingMemoryLayout.tailOffset) }
  public static var ringSlotsOffset: Int { Int(ProbeRingMemoryLayout.slotsOffset) }
  /// Where the text of a canonical image begins (PR-016).
  static var textOffset: Int { 0x1000 }

  /// Whether `storage` can hold `probeSlots` independent canonical probe
  /// image slots. Every slot must begin on a page boundary because byte zero
  /// of the resident image is later repurposed as the read-only helper-vector
  /// page directly below the text load at `textOffset`. Equal page-multiple
  /// slots preserve that invariant for every probe in the fixed pool rather
  /// than only for slot zero.
  public static func validImageStorage(
    _ storage: UnsafeMutableRawBufferPointer, probeSlots: Int
  ) -> Bool {
    guard probeSlots > 0, let base = storage.baseAddress,
      UInt(bitPattern: base) % 4096 == 0,
      storage.count % probeSlots == 0
    else { return false }
    let slotBytes = storage.count / probeSlots
    return slotBytes > textOffset && slotBytes % 4096 == 0
  }

  public let objects: UnsafePointer<KernelObjectSpace>
  let koids: UnsafePointer<KoidSource>
  let resources: UnsafePointer<ResourceDirectory>
  let hooks: UnsafePointer<ProbeHookDirectory>
  public let policy: ProbeKernelPolicy
  /// The largest image with its signature the space keeps.
  public let imageSlotBytes: Int
  private let records: ProbeSlab<ProbeRecord>
  private let headers: ProbeSlab<ObjectHeader>
  private let loaded: ProbeSlab<ProbeLoadedImage>
  private let bindings: ProbeSlab<ProbeMapBinding>
  private let locks: ProbeSlab<ProbeMapLock>
  private let cells: UnsafeMutableRawPointer
  private let images: UnsafeMutableRawPointer
  private let gate = KernelSpinLock()
  private let freeHead = Atomic<Int>(-1)
  private let workHead = Atomic<Int>(-1)
  private let retiredHead = Atomic<Int>(-1)
  private let graceHead = Atomic<Int>(-1)
  private let graceTicket = Atomic<UInt64>(0)
  private let live = Atomic<Int>(0)
  private let pending = Atomic<Int>(0)
  private let retired = Atomic<Int>(0)

  /// Everything is pinned for the kernel's life. `resources` is the sealed
  /// directory the task space is bound to and `hooks` the kernel's hook
  /// points. `records`, `headers` and `loaded` have one length, the most
  /// probes attached at once; `bindings` and `locks` have 64 times that;
  /// `cells` has `cellBytes` for each of those, aligned to eight bytes;
  /// `images` is that many equal runs of whole pages, writable and not
  /// executable. The image slab's base and every slot length are page
  /// aligned, the invariant checked by `validImageStorage`, because the first
  /// page of a resident canonical image becomes the read-only helper-vector
  /// page below its executable load. All are uninitialized storage the space
  /// alone touches.
  // Invariant: The caller's promises above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    resources: UnsafePointer<ResourceDirectory>, hooks: UnsafePointer<ProbeHookDirectory>,
    policy: ProbeKernelPolicy,
    records: UnsafeMutableBufferPointer<ProbeRecord>,
    headers: UnsafeMutableBufferPointer<ObjectHeader>,
    loaded: UnsafeMutableBufferPointer<ProbeLoadedImage>,
    bindings: UnsafeMutableBufferPointer<ProbeMapBinding>,
    locks: UnsafeMutableBufferPointer<ProbeMapLock>,
    cells: UnsafeMutableRawBufferPointer, images: UnsafeMutableRawBufferPointer
  ) {
    guard let records = unsafe ProbeSlab(records), let headers = unsafe ProbeSlab(headers),
      let loaded = unsafe ProbeSlab(loaded), let bindings = unsafe ProbeSlab(bindings),
      let locks = unsafe ProbeSlab(locks), let cellBase = cells.baseAddress,
      let imageBase = images.baseAddress
    else { return nil }
    let count = records.count
    guard headers.count == count, loaded.count == count, bindings.count == count * 64,
      locks.count == count * 64, cells.count >= count * 64 * Self.cellBytes,
      UInt(bitPattern: cellBase) % 8 == 0,
      unsafe Self.validImageStorage(images, probeSlots: count),
      policy.cpus != 0,
      MemoryLayout<ProbeElementMap>.size <= Self.cellBytes,
      MemoryLayout<ProbeHashMap>.size <= Self.cellBytes,
      MemoryLayout<ProbeRingMap>.size <= Self.cellBytes,
      MemoryLayout<ProbeElementMap>.alignment <= 8, MemoryLayout<ProbeHashMap>.alignment <= 8,
      MemoryLayout<ProbeRingMap>.alignment <= 8
    else { return nil }
    unsafe self.objects = objects
    unsafe self.koids = koids
    unsafe self.resources = resources
    unsafe self.hooks = hooks
    self.policy = policy
    imageSlotBytes = images.count / count
    self.records = records
    self.headers = headers
    self.loaded = loaded
    self.bindings = bindings
    self.locks = locks
    unsafe self.cells = cellBase
    unsafe self.images = imageBase
    var slot = count - 1
    while slot >= 0 {
      records.initialize(slot, to: ProbeRecord())
      records[slot].next = freeHead.load(ordering: .relaxed)
      freeHead.store(slot, ordering: .relaxed)
      slot -= 1
    }
    var lock = 0
    while lock < count * 64 {
      locks.initialize(lock, to: ProbeMapLock())
      lock += 1
    }
  }

  /// The probes attached.
  public var probeCount: Int { live.load(ordering: .relaxed) }
  /// The destroyed probes `settle` has yet to detach.
  public var pendingCount: Int { pending.load(ordering: .relaxed) }
  /// The detached probes whose slots `reclaim` has yet to return.
  public var retiredCount: Int { retired.load(ordering: .relaxed) }

  // MARK: The attach call's steps, on a slot it alone holds.

  /// A free slot, the caller's alone until `publish` or `give`.
  func take() -> Int? {
    gate.lock()
    let slot = freeHead.load(ordering: .relaxed)
    if slot != -1 {
      freeHead.store(records[slot].next, ordering: .relaxed)
      records[slot].next = -1
      records[slot].workNext = -1
      records[slot].dead = false
    }
    gate.unlock()
    return slot == -1 ? nil : slot
  }

  /// Return a slot nothing was published from.
  func give(_ slot: Int) {
    gate.lock()
    records[slot].next = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
    gate.unlock()
  }

  /// The slot's image room.
  // Invariant: `slot` came from `take`; the run is inside `images`.
  func image(_ slot: Int) -> UnsafeMutableRawBufferPointer {
    unsafe UnsafeMutableRawBufferPointer(
      start: images + slot * imageSlotBytes, count: imageSlotBytes)
  }

  /// Make the slot's object header: no handle, the creator's reference.
  // Invariant: `koids` is the pinned source the initializer was promised.
  func makeHeader(_ slot: Int, ownerJob: UInt64) -> UnsafePointer<ObjectHeader>? {
    guard
      let header = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.probe,
        maximumRights: ProbeObjectRights.maximum)
    else { return nil }
    headers.initialize(slot, to: header)
    return unsafe UnsafePointer(headers.address(slot))
  }

  /// Build the owner of map `index` over `memory` and bind it. False when
  /// the memory does not hold a map of `shape`.
  // Invariant: `slot` came from `take` and `index` is below 64, so the cell,
  // lock and binding are the slot's own; `memory` is pinned by its token.
  func bind<M: ProbeCallMachine>(
    _ slot: Int, _ index: Int, shape: ProbeMapShape, object: UInt64, memory: ProbeMapMemory,
    machine: M
  ) -> Bool {
    let at = slot * 64 + index
    let cell = unsafe cells + at * Self.cellBytes
    let lock = unsafe UnsafePointer(locks.address(at))
    guard let base = unsafe memory.bytes.baseAddress, UInt(bitPattern: base) % 8 == 0,
      let plan = ProbeMapBackingPlan(shape: shape, cpus: policy.cpus, byteQuota: policy.byteQuota),
      plan.bytes <= UInt64(Int.max - Self.ringSlotsOffset)
    else { return false }
    let bytes = Int(plan.bytes)
    let lead = shape.kind == .ring ? Self.ringSlotsOffset : 0
    guard unsafe memory.bytes.count >= lead + bytes else { return false }
    let slots = unsafe UnsafeMutableRawBufferPointer(start: base + lead, count: bytes)
    let bound: ProbeBoundMap
    switch shape.kind {
    case .arrayMap, .perCpu:
      guard
        let map = unsafe ProbeElementMap(
          shape: shape, cpus: policy.cpus, byteQuota: policy.byteQuota, slots: slots)
      else { return false }
      let owner = unsafe cell.initializeMemory(as: ProbeElementMap.self, to: map)
      unsafe bound = .elements(owner)
    case .hashTable:
      guard
        let map = unsafe ProbeHashMap(
          capacity: shape.capacity, byteQuota: policy.byteQuota, slots: slots)
      else { return false }
      let owner = unsafe cell.initializeMemory(as: ProbeHashMap.self, to: map)
      unsafe bound = .hash(owner, key: machine.probeMapKey())
    case .ring:
      guard let map = unsafe ProbeRingMap(shape: shape, byteQuota: policy.byteQuota, slots: slots),
        unsafe resetProbeRingMemoryCursors(memory.bytes, shape: shape)
      else { return false }
      let head = unsafe (base + Self.ringHeadOffset).assumingMemoryBound(to: Atomic<UInt64>.self)
      let tail = unsafe (base + Self.ringTailOffset).assumingMemoryBound(to: Atomic<UInt64>.self)
      let owner = unsafe cell.initializeMemory(as: ProbeRingMap.self, to: map)
      unsafe bound = .ring(owner, head: UnsafePointer(head), tail: UnsafePointer(tail))
    }
    unsafe bindings.initialize(at, to: ProbeMapBinding(map: bound, lock: lock))
    records[slot].owners[index] = shape.kind.rawValue
    records[slot].tokens[index] = memory.token
    records[slot].objects[index] = object
    if index >= records[slot].mapCount { records[slot].mapCount = index + 1 }
    return true
  }

  /// The position, plus one, of the bound map backed by `object`.
  func boundMap(_ slot: Int, object: UInt64) -> UInt64 {
    var index = 0
    while index < records[slot].mapCount {
      if records[slot].objects[index] == object, records[slot].owners[index] != 0 {
        return UInt64(index + 1)
      }
      index += 1
    }
    return 0
  }

  /// End every map owner of the slot and unpin its memory.
  // Invariant: A cell is deinitialized as the type `owners` says it holds.
  func releaseMaps<M: ProbeCallMachine>(_ slot: Int, machine: M) {
    var index = 0
    while index < records[slot].mapCount {
      let cell = unsafe cells + (slot * 64 + index) * Self.cellBytes
      switch ProbeMapKind(rawValue: records[slot].owners[index]) {
      case .arrayMap, .perCpu:
        unsafe cell.assumingMemoryBound(to: ProbeElementMap.self).deinitialize(count: 1)
      case .hashTable:
        unsafe cell.assumingMemoryBound(to: ProbeHashMap.self).deinitialize(count: 1)
      case .ring: unsafe cell.assumingMemoryBound(to: ProbeRingMap.self).deinitialize(count: 1)
      case nil: break
      }
      if records[slot].owners[index] != 0 { machine.unpinProbeMap(records[slot].tokens[index]) }
      records[slot].owners[index] = 0
      records[slot].tokens[index] = 0
      records[slot].objects[index] = 0
      index += 1
    }
    records[slot].mapCount = 0
  }

  /// Seal the text of the slot's verified image and make the record the
  /// dispatcher enters: the attachment's image word, zero when refused.
  // Invariant: `layout` was parsed from the slot's own image bytes, so the
  // text lies inside the slot; the bindings are the slot's first `maps`.
  func load<M: ProbeCallMachine>(
    _ slot: Int, layout: ProbeImageLayout, hook: ProbeHook, maps: Int, machine: M
  ) -> UInt64 {
    let room = unsafe image(slot)
    guard let base = room.baseAddress,
      layout.executableBytes <= UInt64(imageSlotBytes - Self.textOffset)
    else { return 0 }
    let text = unsafe UnsafeMutableRawBufferPointer(
      start: base + Self.textOffset, count: Int(layout.executableBytes))
    let start = UInt64(UInt(bitPattern: base))
    guard
      let record = unsafe ProbeLoadedImage(
        entry: start + layout.entry, textBase: start + UInt64(Self.textOffset),
        textBytes: layout.executableBytes, hook: hook,
        maps: UnsafeBufferPointer(start: bindings.address(slot * 64), count: maps)),
      unsafe machine.sealProbeText(text)
    else { return 0 }
    loaded.initialize(slot, to: record)
    records[slot].textBytes = Int(layout.executableBytes)
    return unsafe ProbeDispatcher.image(UnsafePointer(loaded.address(slot)))
  }

  /// Undo `load`. No hit is inside the image.
  // Invariant: The range is the one `load` sealed.
  func unload<M: ProbeCallMachine>(_ slot: Int, machine: M) {
    guard records[slot].textBytes != 0, let base = unsafe image(slot).baseAddress else { return }
    unsafe machine.unsealProbeText(
      UnsafeMutableRawBufferPointer(
        start: base + Self.textOffset, count: records[slot].textBytes))
    records[slot].textBytes = 0
  }

  /// The attach checks and hook-point claim succeeded: the object owns the
  /// attachment from now. The hook is deliberately still unarmed; hits may
  /// enter only when `commitAttachment` runs after the rest of the attach
  /// transaction has succeeded.
  func publish(_ slot: Int, _ attachment: consuming ProbeAttachment, point: UInt64) {
    records[slot].attachment = attachment
    records[slot].point = point
    live.wrappingAdd(1, ordering: .relaxed)
  }

  /// Arm the attachment owned by `header`. The system call invokes this only
  /// after the object's handle exists, the final non-recoverable transaction
  /// step. A refusal leaves the claim unpublished; rolling back the handle
  /// destroys the object, and ordinary destruction settlement removes that
  /// claim without waiting for a hit because none can have entered.
  // Invariant: `header` belongs to this space and its attachment was stored
  // by `publish`. Arming touches only hook-point atomics, so it is legal in
  // the attaching system's final handle-table mutation.
  @discardableResult
  func commitAttachment(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)),
      let point = unsafe hooks.pointee.point(records[slot].point)
    else { return false }
    return unsafe armSignedProbeImage(records[slot].attachment, at: point.pointee)
  }

  // MARK: Destruction.

  /// The last reference to `header` has gone (the `CallMachine.destroy`
  /// hook). False when the object is not this space's. Only queues.
  // Invariant: The address is only located in the slab.
  public func destroy(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    gate.lock()
    if !records[slot].dead {
      records[slot].dead = true
      records[slot].workNext = workHead.load(ordering: .relaxed)
      workHead.store(slot, ordering: .relaxed)
      pending.wrappingAdd(1, ordering: .relaxed)
    }
    gate.unlock()
    return true
  }

  /// Detach the probes destroyed since the last call and retire their
  /// slots. Called with no lock held; one compare when there is nothing to
  /// do. A probe with hits still inside stays queued for the next call.
  // Invariant: `hooks` is the pinned directory the initializer was
  // promised; the point is the one the attachment was published into.
  public func settle<M: ProbeCallMachine>(machine: M) {
    guard pending.load(ordering: .acquiring) != 0 else { return }
    var waiting = -1
    while true {
      gate.lock()
      let slot = workHead.load(ordering: .relaxed)
      if slot != -1 { workHead.store(records[slot].workNext, ordering: .relaxed) }
      gate.unlock()
      guard slot != -1 else { break }
      // No reference is left, so the slot is this call's alone.
      var attachment = ProbeAttachment()
      swap(&attachment, &records[slot].attachment)
      var detached = true
      if attachment.image != 0, let point = unsafe hooks.pointee.point(records[slot].point) {
        detached = unsafe detachProbe(
          &attachment, from: point.pointee, unpin: { _ in unload(slot, machine: machine) },
          unpinMap: { _ in })
      }
      guard detached else {
        swap(&attachment, &records[slot].attachment)
        records[slot].workNext = waiting
        waiting = slot
        continue
      }
      releaseMaps(slot, machine: machine)
      gate.lock()
      records[slot].next = retiredHead.load(ordering: .relaxed)
      retiredHead.store(slot, ordering: .relaxed)
      gate.unlock()
      retired.wrappingAdd(1, ordering: .relaxed)
      live.wrappingSubtract(1, ordering: .relaxed)
      pending.wrappingSubtract(1, ordering: .releasing)
    }
    // Those with hits inside go back on the chain.
    while waiting != -1 {
      let after = records[waiting].workNext
      gate.lock()
      records[waiting].workNext = workHead.load(ordering: .relaxed)
      workHead.store(waiting, ordering: .relaxed)
      gate.unlock()
      waiting = after
    }
  }

  /// Drive the read epoch: return the detached objects whose readers have
  /// all left to the pool, then start a grace period for those detached
  /// since. Call it from a timer tick or an idle CPU while `retiredCount`
  /// is nonzero. Returns the number returned.
  // Invariant: `objects` is the pinned object space the initializer was
  // promised; chain links are object slots.
  @discardableResult
  public func reclaim() -> Int {
    guard retired.load(ordering: .acquiring) != 0 else { return 0 }
    var freed = 0
    gate.lock()
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0, unsafe objects.pointee.reclaimer.domain.finishGracePeriod(ticket) {
      var slot = graceHead.load(ordering: .relaxed)
      while slot != -1 {
        let next = records[slot].next
        records[slot].next = freeHead.load(ordering: .relaxed)
        freeHead.store(slot, ordering: .relaxed)
        freed += 1
        slot = next
      }
      graceHead.store(-1, ordering: .relaxed)
      graceTicket.store(0, ordering: .relaxed)
    }
    if graceTicket.load(ordering: .relaxed) == 0, retiredHead.load(ordering: .relaxed) != -1,
      let next = unsafe objects.pointee.reclaimer.domain.beginGracePeriod()
    {
      graceHead.store(retiredHead.load(ordering: .relaxed), ordering: .relaxed)
      retiredHead.store(-1, ordering: .relaxed)
      graceTicket.store(next, ordering: .relaxed)
    }
    gate.unlock()
    if freed != 0 { retired.wrappingSubtract(freed, ordering: .relaxed) }
    return freed
  }
}

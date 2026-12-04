import GuestPlatform
import GuestSuite
import TRFS
import TRFSBlock
import TRFSCpuAes
import TarwinBlock
import TarwinBlockWire
import TarwinIPC

// On-target cases of the §34.1 Storage suite (§20): crash consistency of
// TRFS through power-cut simulation, the encryption paths, and I/O QoS. The
// kernel's own storage path runs on the machine as it is linked into a
// kernel: the TRFS volume, sector encryption, the block client, the block
// scheduler and the A.4 ring pair. Behind the rings stands a block device
// with a volatile write cache and the driver in front of it. The driver is
// given what a Tarwin block driver is given, ring records and the DMA spans
// granted for the commands in flight, and it refuses any other address.
// The guest runs unmapped, so a device address is a guest address.

@_silgen_name("guest_storage_xts_vectors") nonisolated(unsafe) private var vectorText: UInt8
@_silgen_name("guest_storage_xts_vectors_end") nonisolated(unsafe) private var vectorTextEnd: UInt8

private func tag(_ text: StaticString) -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)
}

/// Occurrences of `needle` in `bytes`.
private func occurrences(_ needle: UnsafeRawBufferPointer, in bytes: UnsafeRawBufferPointer) -> Int {
  guard needle.count > 0, bytes.count >= needle.count else { return 0 }
  var found = 0
  var at = 0
  let first = needle[0]
  let last = bytes.count &- needle.count
  while at <= last {
    if bytes[at] == first {
      var index = 1
      while index < needle.count, bytes[at &+ index] == needle[index] { index &+= 1 }
      if index == needle.count { found &+= 1 }
    }
    at &+= 1
  }
  return found
}

private struct Shuffle {
  var state: UInt64
  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
}

private let blockBytes = 512
private let deviceBlocks = 512
private let partitionFirst: UInt64 = 64
private let partitionBlocks: UInt64 = 40 * 8 + 3

/// What survives power: the media of one device.
private struct Media {
  let stable: UnsafeMutableRawBufferPointer

  init() {
    stable = .allocate(byteCount: deviceBlocks * blockBytes, alignment: 4096)
    wipe()
  }
  /// A device that never held a volume: each block a pattern of its own.
  func wipe() {
    var block = 0
    while block < deviceBlocks {
      let value = UInt8(truncatingIfNeeded: block &* 7 | 1)
      var index = 0
      while index < blockBytes {
        stable[block &* blockBytes &+ index] = value
        index &+= 1
      }
      block &+= 1
    }
  }
  func same(_ other: Media) -> Bool {
    var difference: UInt8 = 0
    var index = 0
    while index < stable.count {
      difference |= stable[index] ^ other.stable[index]
      index &+= 1
    }
    return difference == 0
  }
  func release() { stable.deallocate() }
}

private enum Cut {
  /// Nothing in the volatile cache reaches the media.
  case cacheLost
  /// Some cached blocks reach the media, in no order, and the write in
  /// flight reaches it in part.
  case torn
}

/// The device and its driver. `secrets` are the kernel's key bytes, cipher
/// schedules and private plaintext page: a grant that reaches into one of
/// them, or a written span that shows a plaintext marker, is counted.
private struct Drive: TrfsBlockLink, ~Copyable {
  struct Grant {
    var address: UInt64 = 0
    var bytes: UInt64 = 0
    var deviceWrites = false
    var live = false
  }
  let limits: BlockLimits
  let media: Media
  private let cache: UnsafeMutableRawBufferPointer
  private let dirty: UnsafeMutableBufferPointer<Bool>
  private var requests: RingEndpoint
  private var completions: RingEndpoint
  private var grants = InlineArray<8, Grant>(repeating: Grant())
  private var gone = false

  var secrets = InlineArray<4, (first: UInt64, bytes: UInt64)>(repeating: (0, 0))
  var markers = InlineArray<2, UnsafeRawBufferPointer>(
    repeating: UnsafeRawBufferPointer(start: nil, count: 0))
  /// The controller's keyslot for inline encryption: a key the hardware
  /// holds and uses, named to software only by its object reference.
  var hardwareKey: UnsafeMutablePointer<TrfsAes256XtsCipher>?
  var keyslot: UInt64 = 0

  var served = 0, refused = 0, violations = 0, exposed = 0, plaintext = 0, writes = 0
  var liveGrants = 0
  var lowest = UInt64.max, highest = UInt64(0)
  var classes = InlineArray<8, IoQos>(repeating: .standard)
  var operations = InlineArray<8, BlockOp>(repeating: .read)
  var recorded = 0
  var cutAtWrite = -1
  var cut = Cut.cacheLost

  init(limits: BlockLimits, media: Media, requests: consuming RingEndpoint,
    completions: consuming RingEndpoint)
  {
    self.limits = limits
    self.media = media
    self.requests = requests
    self.completions = completions
    cache = .allocate(byteCount: deviceBlocks * blockBytes, alignment: 4096)
    dirty = .allocate(capacity: deviceBlocks)
    dirty.initialize(repeating: false)
  }
  func release() {
    cache.deallocate()
    dirty.deallocate()
  }

  mutating func grant(data: UInt64, bytes: Int, deviceWrites: Bool, list: UInt64) -> Bool {
    var free = 0
    for index in 0..<8 where !grants[index].live { free &+= 1 }
    guard free >= 2 else { return false }
    add(Grant(address: data, bytes: UInt64(bytes), deviceWrites: deviceWrites, live: true))
    add(Grant(address: list, bytes: 16, deviceWrites: false, live: true))
    return true
  }
  private mutating func add(_ grant: Grant) {
    for index in 0..<4 where secrets[index].bytes != 0 {
      let first = secrets[index].first, end = first &+ secrets[index].bytes
      if grant.address < end, grant.address &+ grant.bytes > first { exposed &+= 1 }
    }
    for index in 0..<8 where !grants[index].live {
      grants[index] = grant
      liveGrants &+= 1
      return
    }
  }
  mutating func retire(data: UInt64, bytes: Int, list: UInt64) {
    for index in 0..<8 where grants[index].live {
      if (grants[index].address == data && grants[index].bytes == UInt64(bytes))
        || (grants[index].address == list && grants[index].bytes == 16)
      {
        grants[index].live = false
        liveGrants &-= 1
      }
    }
  }
  mutating func notify(queue: UInt32) {}
  mutating func fault(queue: UInt32) { gone = true }

  private func granted(_ address: UInt64, _ bytes: UInt64, _ deviceWrites: Bool) -> Bool {
    for index in 0..<8 where grants[index].live {
      let grant = grants[index]
      if address >= grant.address, bytes <= grant.bytes,
        address &- grant.address <= grant.bytes &- bytes, !deviceWrites || grant.deviceWrites
      {
        return true
      }
    }
    return false
  }

  private func block(_ memory: UnsafeMutableRawBufferPointer, _ lba: Int)
    -> UnsafeMutableRawBufferPointer
  {
    .init(rebasing: memory[(lba &* blockBytes)..<((lba &+ 1) &* blockBytes)])
  }

  /// Power is lost while the write of `blocks` blocks at `lba` is in flight.
  private mutating func powerCut(_ lba: Int, _ blocks: Int, _ data: UnsafeRawBufferPointer) {
    if case .torn = cut {
      var order = Shuffle(state: 0x9E37_79B9_7F4A_7C15 ^ UInt64(writes &+ 1) &* 0x1_0001)
      for index in 0..<deviceBlocks where dirty[index] && order.next() & 1 == 0 {
        block(media.stable, index).copyMemory(from: .init(block(cache, index)))
      }
      for index in 0..<(blocks / 2) {
        block(media.stable, lba &+ index).copyMemory(
          from: .init(rebasing: data[(index &* blockBytes)..<((index &+ 1) &* blockBytes)]))
      }
    }
    for index in 0..<deviceBlocks { dirty[index] = false }
    gone = true
  }

  /// The controller's cipher over one transfer of whole 4 KiB units.
  private mutating func inline(
    _ lba: UInt64, _ from: UnsafeRawBufferPointer, _ to: UnsafeMutableRawBufferPointer,
    decrypt: Bool
  ) -> Bool {
    guard let key = hardwareKey, keyslot != 0, lba >= partitionFirst,
      (lba &- partitionFirst) % 8 == 0, from.count % 4096 == 0, from.count == to.count
    else { return false }
    var unit = 0
    while unit &* 4096 < from.count {
      let range = (unit &* 4096)..<((unit &+ 1) &* 4096)
      guard
        key.pointee.unit(
          from: .init(rebasing: from[range]), to: .init(rebasing: to[range]),
          tweak: (lba &- partitionFirst) / 8 &+ UInt64(unit), decrypt: decrypt)
      else { return false }
      unit &+= 1
    }
    return true
  }

  private mutating func perform(_ request: BlockRequest) -> BlockStatus {
    if recorded < 8 {
      classes[recorded] = request.qos
      operations[recorded] = request.op
    }
    recorded &+= 1
    if request.op == .flush {
      guard limits.supports(request) else { return .unsupported }
      for index in 0..<deviceBlocks where dirty[index] {
        block(media.stable, index).copyMemory(from: .init(block(cache, index)))
        dirty[index] = false
      }
      return .ok
    }
    guard request.lba < UInt64(deviceBlocks), request.blocks <= UInt64(deviceBlocks) &- request.lba
    else {
      violations &+= 1
      return .unsupported
    }
    let lba = Int(request.lba), count = Int(request.blocks)
    if request.op == .discard {
      guard limits.supports(request), request.payload.vectors == 0 else {
        violations &+= 1
        return .unsupported
      }
      // The device keeps nothing of a discarded block.
      for index in lba..<(lba &+ count) {
        dirty[index] = false
        let stable = block(media.stable, index)
        for byte in 0..<blockBytes { stable[byte] = 0xd1 }
      }
      return .ok
    }
    let durable = request.op == .fua
    guard request.op == .read || request.op == .write || (durable && limits.supports(request)),
      request.payload.vectors == 1, granted(request.payload.list, 16, false),
      let entry = UnsafeRawPointer(bitPattern: UInt(request.payload.list))
    else {
      violations &+= 1
      return .unsupported
    }
    var vector = BlockDmaVector(
      address: UInt64(littleEndian: entry.loadUnaligned(as: UInt64.self)),
      bytes: UInt32(littleEndian: entry.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
    var order = UInt32(0)
    let valid = withUnsafeMutablePointer(to: &vector) { snapshot in
      withUnsafeMutablePointer(to: &order) { scratch in
        limits.checkDisjointVectors(
          request, snapshot: .init(start: snapshot, count: 1),
          scratch: .init(start: scratch, count: 1)
        ) { granted($0, $1, $2) }
      }
    }
    guard valid, Int(vector.bytes) == count &* blockBytes,
      let memory = UnsafeMutableRawPointer(bitPattern: UInt(vector.address))
    else {
      violations &+= 1
      return .unsupported
    }
    let data = UnsafeMutableRawBufferPointer(start: memory, count: Int(vector.bytes))
    lowest = min(lowest, request.lba)
    highest = max(highest, request.lba &+ request.blocks &- 1)
    if request.op == .read {
      for index in 0..<count {
        let from = dirty[lba &+ index] ? block(cache, lba &+ index) : block(media.stable, lba &+ index)
        UnsafeMutableRawBufferPointer(
          rebasing: data[(index &* blockBytes)..<((index &+ 1) &* blockBytes)]
        ).copyMemory(from: .init(from))
      }
      if keyslot != 0 {
        guard inline(request.lba, .init(data), data, decrypt: true) else { return .media }
      }
      return .ok
    }
    // What the driver is handed to write.
    var source = UnsafeRawBufferPointer(data)
    var sealed: UnsafeMutableRawBufferPointer?
    if keyslot != 0 {
      // The controller reads the span; the media get what its cipher makes.
      let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: data.count, alignment: 4096)
      guard inline(request.lba, .init(data), staging, decrypt: false) else {
        staging.deallocate()
        return .media
      }
      sealed = staging
      source = .init(staging)
    } else {
      for index in 0..<2 where markers[index].count != 0 {
        plaintext &+= occurrences(markers[index], in: .init(data))
      }
    }
    defer { sealed?.deallocate() }
    if cutAtWrite == writes {
      powerCut(lba, count, source)
      return .removed
    }
    writes &+= 1
    for index in 0..<count {
      let bytes = UnsafeRawBufferPointer(
        rebasing: source[(index &* blockBytes)..<((index &+ 1) &* blockBytes)])
      if durable {
        // Forced unit access: these blocks, and no other cached block.
        dirty[lba &+ index] = false
        block(media.stable, lba &+ index).copyMemory(from: bytes)
      } else {
        dirty[lba &+ index] = true
        block(cache, lba &+ index).copyMemory(from: bytes)
      }
    }
    return .ok
  }

  mutating func wait(queue: UInt32) -> TrfsBlockEvent {
    if gone { return .removed }
    var record = RingRecord()
    var any = false
    while case .transferred = requests.pop(into: &record) {
      any = true
      guard let request = BlockRequest(record: record, epoch: 1, queue: queue) else {
        violations &+= 1
        gone = true
        return .removed
      }
      let status = perform(request)
      if gone { return .removed }
      if status == .ok { served &+= 1 } else { refused &+= 1 }
      guard
        case .transferred = completions.push(
          BlockCompletion(id: request.id, epoch: 1, queue: queue, status: status).record())
      else {
        gone = true
        return .removed
      }
    }
    // Sleeping with nothing published would never end.
    if !any {
      violations &+= 1
      gone = true
    }
    return any ? .completion : .removed
  }
}

private typealias Channel = TrfsBlockChannel<Drive>
private typealias IO = TrfsBlockIO<Drive>

/// The kernel's side of one device: scheduler, channel, pins and the pages
/// a volume works in.
private struct Kernel {
  static let pages = 12
  static let pending = 4
  let memory: UnsafeMutableRawBufferPointer
  let slots: UnsafeMutableBufferPointer<BlockSlot>
  let submissions: UnsafeMutableBufferPointer<TrfsBlockSubmission>
  let channel: UnsafeMutablePointer<Channel>

  func page(_ index: Int, count: Int = 1) -> UnsafeMutableRawBufferPointer {
    .init(rebasing: memory[(index &* 4096)..<((index &+ count) &* 4096)])
  }
  func pin(_ index: Int, bytes: Int = 4096) -> SectorPin? {
    let span = UnsafeMutableRawBufferPointer(rebasing: memory[(index &* 4096)..<(index &* 4096 &+ bytes)])
    return SectorPin(physical: UInt64(UInt(bitPattern: span.baseAddress)), bytes: span)
  }
  /// The key bytes: tweak key, then data key.
  var keys: UnsafeMutableRawBufferPointer { page(0) }
  /// The volume's plaintext page, which no driver may be granted.
  var privatePage: SectorPin? { pin(1) }
  var ciphertext: SectorPin? { pin(2) }
  var scratch: UnsafeMutableRawBufferPointer { page(4) }
  var spare: UnsafeMutableRawBufferPointer { page(5) }
  var merge: UnsafeMutableRawBufferPointer { page(6) }

  init?(media: Media, limits: BlockLimits) {
    memory = .allocate(byteCount: Self.pages * 4096, alignment: 4096)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    slots = .allocate(capacity: Self.pending)
    for index in 0..<Self.pending { (slots.baseAddress! + index).initialize(to: BlockSlot()) }
    submissions = .allocate(capacity: Self.pending)
    submissions.initialize(repeating: TrfsBlockSubmission())
    channel = .allocate(capacity: 1)
    let rings = UnsafeMutableRawBufferPointer(rebasing: memory[(8 * 4096)..<(11 * 4096)])
    let listSpan = UnsafeMutableRawBufferPointer(
      rebasing: memory[(3 * 4096)..<(3 * 4096 + 16 * Self.pending)])
    guard let mapping = RingMapping(initializing: rings, count: 64, stride: 64),
      let driverRequests = mapping.endpoint(completion: false, producer: false),
      let driverCompletions = mapping.endpoint(completion: true, producer: true),
      let requests = mapping.endpoint(completion: false, producer: true),
      let completions = mapping.endpoint(completion: true, producer: false),
      let scheduler = BlockQueue(
        limits: limits, queueCount: 1, pendingLimit: Self.pending, depth: UInt32(Self.pending),
        slots: slots),
      let list = SectorPin(physical: UInt64(UInt(bitPattern: listSpan.baseAddress)), bytes: listSpan)
    else {
      Self.free(memory, slots, submissions, channel)
      return nil
    }
    var drive = Drive(
      limits: limits, media: media, requests: driverRequests, completions: driverCompletions)
    drive.secrets[0] = (UInt64(UInt(bitPattern: memory.baseAddress)), 2 * 4096)
    guard
      let made = TrfsBlockChannel(
        scheduler: scheduler, rings: TrfsBlockRings(requests: requests, completions: completions),
        link: drive, vectorList: list, submissions: submissions)
    else {
      Self.free(memory, slots, submissions, channel)
      return nil
    }
    channel.initialize(to: made)
    var index = 0
    while index < 64 {
      keys[index] = UInt8(truncatingIfNeeded: index &* 73 &+ 11)
      index &+= 1
    }
  }
  private static func free(
    _ memory: UnsafeMutableRawBufferPointer, _ slots: UnsafeMutableBufferPointer<BlockSlot>,
    _ submissions: UnsafeMutableBufferPointer<TrfsBlockSubmission>,
    _ channel: UnsafeMutablePointer<Channel>
  ) {
    memory.deallocate()
    slots.deinitialize()
    slots.deallocate()
    submissions.deallocate()
    channel.deallocate()
  }
  func release() {
    channel.pointee.link.release()
    channel.deinitialize(count: 1)
    Self.free(memory, slots, submissions, channel)
  }

  var tweakKey: UnsafeRawBufferPointer { .init(rebasing: keys[0..<32]) }
  var dataKey: UnsafeRawBufferPointer { .init(rebasing: keys[32..<64]) }
  var partition: TrfsPartitionIdentity? { TrfsPartitionIdentity(low: 0x51, high: 0x9) }
  func io(_ qos: IoQos = .standard) -> IO? {
    guard let partition else { return nil }
    return IO(
      channel: channel, partition: partition, firstLBA: partitionFirst,
      lbaCount: partitionBlocks, qos: qos, queue: 0)
  }
  func binding(_ io: IO, keyObject: UInt64) -> TrfsVolumeCryptoBinding? {
    guard let partition else { return nil }
    return TrfsVolumeCryptoBinding(
      partition: partition, keyEpoch: 1, keyObject: keyObject, blocks: io.blocks)
  }
  /// Privileged provisioning: blank anchors, as plaintext through `media`.
  func provision<M: TrfsMedia>(_ media: M) -> Bool {
    for index in 0..<4096 { spare[index] = 0 }
    return media.write(0, from: .init(spare)) && media.write(1, from: .init(spare))
  }
  var privatePageIsErased: Bool {
    let bytes = page(1)
    var any: UInt8 = 0
    for index in 0..<4096 { any |= bytes[index] }
    return any == 0
  }
}

private let keyObject: UInt64 = 77

/// Runs `body` over an encrypted volume's media made with cipher `C`, whose
/// schedules the driver must never be granted.
private func sealed<C: XtsCipher, R>(
  _ kernel: Kernel, _ cipher: consuming C, _ failure: R,
  _ body: (TrfsEncryptedMedia<IO, C>) -> R
) -> R {
  let storage = UnsafeMutablePointer<C>.allocate(capacity: 1)
  storage.initialize(to: cipher)
  defer {
    storage.deinitialize(count: 1)
    storage.deallocate()
  }
  kernel.channel.pointee.link.secrets[1] = (
    UInt64(UInt(bitPattern: storage)), UInt64(MemoryLayout<C>.stride)
  )
  guard let io = kernel.io(), let binding = kernel.binding(io, keyObject: keyObject),
    let cache = kernel.privatePage, let stage = kernel.ciphertext,
    let media = TrfsEncryptedMedia(
      io: io, cipher: storage, privatePage: cache, ciphertext: stage, binding: binding)
  else { return failure }
  return body(media)
}

private func portable(_ kernel: Kernel) -> TrfsAes256XtsCipher? {
  TrfsAes256XtsCipher(keyObject: keyObject, tweakKey: kernel.tweakKey, dataKey: kernel.dataKey)
}

/// Runs one Storage case with its raw observations buffered, then prefixes
/// them with the strict storage health capture. The body returns true only
/// when its finite sequence reached its end; an early exit is incomplete,
/// or failed-incomplete once a failure has been observed.
private func measuredStorageBehavior(
  _ context: inout CaseContext, behavior: StaticString,
  _ body: (inout CaseContext) -> Bool
) {
  let outer = context.capture
  context.capture = Capture()
  let completed = body(&context)
  let failed = context.failed
  let raw = context.capture
  context.capture = outer
  context.capture.text("tarwin-storage-health\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  let outcome: StaticString
  if completed {
    outcome = failed ? "completed-failed" : "completed-passed"
  } else {
    outcome = failed ? "failed-incomplete" : "incomplete"
  }
  context.capture.text("storage-behavior")
  context.capture.byte(9)
  context.capture.text(behavior)
  context.capture.byte(9)
  context.capture.text(outcome)
  context.capture.byte(10)
  context.capture.text("end\ttarwin-storage-health\n")
  context.capture.text(raw.bytes)
}

// MARK: storage.power-cut

private let ledger: StaticString = "ledger-private"
private let other: StaticString = "other"
private let moved: StaticString = "moved"
private let last: StaticString = "last"

private func content(_ page: UnsafeMutableRawBufferPointer, _ generation: Int) {
  for index in 0..<4096 {
    page[index] = UInt8(truncatingIfNeeded: index / (generation &+ 5) &+ generation &* 3 &+ 3)
  }
}
private func holds(_ page: UnsafeMutableRawBufferPointer, _ generation: Int) -> Bool {
  for index in 0..<4096
  where page[index] != UInt8(truncatingIfNeeded: index / (generation &+ 5) &+ generation &* 3 &+ 3) {
    return false
  }
  return true
}

private let historySteps = 8

/// One history of publications. Each step is acknowledged when its call
/// returns; `roots` receives the volume's snapshot after each. Returns the
/// number of steps acknowledged.
private func history<M: TrfsMedia>(
  _ media: M, _ kernel: Kernel, _ roots: inout InlineArray<8, TrfsDigest?>
) -> Int {
  guard kernel.provision(media), var volume = TrfsVolume(media: media, scratch: kernel.scratch),
    volume.formatBlank()
  else { return 0 }
  roots[0] = volume.snapshot?.digest
  guard let file = volume.create(1, nameBytes: tag(ledger), kind: .file) else { return 1 }
  roots[1] = volume.snapshot?.digest
  content(kernel.spare, 0)
  guard volume.writePage(file, index: 0, bytes: .init(kernel.spare)) else { return 2 }
  roots[2] = volume.snapshot?.digest
  content(kernel.spare, 1)
  guard volume.writePage(file, index: 0, bytes: .init(kernel.spare)) else { return 3 }
  roots[3] = volume.snapshot?.digest
  guard let directory = volume.create(1, nameBytes: tag(other), kind: .directory) else { return 4 }
  roots[4] = volume.snapshot?.digest
  guard volume.moveFile(1, nameBytes: tag(ledger), to: directory, asBytes: tag(moved)) else {
    return 5
  }
  roots[5] = volume.snapshot?.digest
  content(kernel.spare, 2)
  guard volume.writePage(file, index: 1, bytes: .init(kernel.spare)) else { return 6 }
  roots[6] = volume.snapshot?.digest
  guard volume.create(1, nameBytes: tag(last), kind: .file) != nil else { return 7 }
  roots[7] = volume.snapshot?.digest
  return 8
}

/// Whether a mounted volume reads as the history left it after `step`.
private func reads<M: TrfsMedia>(_ volume: borrowing TrfsVolume<M>, _ kernel: Kernel, after step: Int)
  -> Bool
{
  guard let root = volume.snapshot else { return false }
  let top = volume.lookup(1, nameBytes: tag(ledger), in: root)
  let directory = volume.lookup(1, nameBytes: tag(other), in: root)
  let end = volume.lookup(1, nameBytes: tag(last), in: root)
  guard step >= 7 ? end != .absent && end != .damaged : end == .absent else { return false }
  if step == 0 { return top == .absent && directory == .absent }
  var file: UInt64 = 0
  if step >= 5 {
    guard top == .absent, case .directory(let inside) = directory,
      case .file(let found) = volume.lookup(inside, nameBytes: tag(moved), in: root)
    else { return false }
    file = found
  } else {
    guard case .file(let found) = top else { return false }
    guard step >= 4 ? directory != .absent && directory != .damaged : directory == .absent else {
      return false
    }
    file = found
  }
  guard let length = volume.length(file, in: root) else { return false }
  if step == 1 { return length == 0 }
  guard length == (step >= 6 ? 8192 : 4096),
    volume.readPage(file, index: 0, in: root, into: kernel.spare) == 4096,
    holds(kernel.spare, step == 2 ? 0 : 1)
  else { return false }
  if step >= 6 {
    guard volume.readPage(file, index: 1, in: root, into: kernel.spare) == 4096,
      holds(kernel.spare, 2)
    else { return false }
  }
  return true
}

private struct CutTally {
  var writes = 0
  var interrupted = true, removed = true, retired = true, erased = true
  var acknowledgedKept = true, readable = true, confined = true
  var landed = 0, blank = 0
}

private func powerCuts(_ limits: BlockLimits, _ cut: Cut, _ checks: inout Observations)
  -> CutTally
{
  var tally = CutTally()
  let media = Media()
  defer { media.release() }
  var whole = InlineArray<8, TrfsDigest?>(repeating: nil)
  var again = InlineArray<8, TrfsDigest?>(repeating: nil)
  // The whole history, twice: what each step publishes does not depend on
  // the run, so a cut history can be judged against it.
  for run in 0..<2 {
    media.wipe()
    guard let kernel = Kernel(media: media, limits: limits), let cipher = portable(kernel) else {
      checks.fail("the kernel's block path is set up")
      return tally
    }
    let steps = sealed(kernel, cipher, 0) { media in
      run == 0 ? history(media, kernel, &whole) : history(media, kernel, &again)
    }
    if steps != historySteps { tally.interrupted = false }
    tally.writes = kernel.channel.pointee.link.writes
    kernel.release()
  }
  var deterministic = tally.interrupted
  for step in 0..<historySteps where whole[step] != again[step] || whole[step] == nil {
    deterministic = false
  }
  for step in 1..<historySteps where whole[step] == whole[step &- 1] { deterministic = false }
  guard deterministic else {
    checks.fail("the uncut history publishes the same eight snapshots on every run")
    return tally
  }

  for at in 0..<tally.writes {
    media.wipe()
    var roots = InlineArray<8, TrfsDigest?>(repeating: nil)
    var acknowledged = 0
    do {
      guard let kernel = Kernel(media: media, limits: limits), let cipher = portable(kernel) else {
        tally.interrupted = false
        continue
      }
      kernel.channel.pointee.link.cutAtWrite = at
      kernel.channel.pointee.link.cut = cut
      acknowledged = sealed(kernel, cipher, 0) { history($0, kernel, &roots) }
      if acknowledged == historySteps { tally.interrupted = false }
      if !kernel.channel.pointee.removed { tally.removed = false }
      if kernel.channel.pointee.link.liveGrants != 0 { tally.retired = false }
      if !kernel.privatePageIsErased { tally.erased = false }
      if kernel.channel.pointee.link.exposed != 0 || kernel.channel.pointee.link.violations != 0 {
        tally.confined = false
      }
      kernel.release()
    }
    for step in 0..<acknowledged where roots[step] != whole[step] { tally.acknowledgedKept = false }

    // Reboot on what reached the media.
    guard let kernel = Kernel(media: media, limits: limits), let cipher = portable(kernel) else {
      tally.readable = false
      continue
    }
    let outcome: Int = sealed(kernel, cipher, -2) { media in
      guard var volume = TrfsVolume(media: media, scratch: kernel.scratch) else { return -2 }
      guard volume.mount() else { return -1 }
      let found = volume.snapshot?.digest
      // The last acknowledged publication, or the one in flight.
      var step = -2
      if acknowledged > 0, found == whole[acknowledged &- 1] {
        step = acknowledged &- 1
      } else if acknowledged < historySteps, found == whole[acknowledged] {
        step = acknowledged
      }
      guard step >= 0, reads(volume, kernel, after: step) else { return -2 }
      // The volume still takes a publication.
      guard volume.create(1, nameBytes: tag("after"), kind: .file) != nil else { return -2 }
      return step
    }
    kernel.release()
    if outcome == -1 {
      // Nothing was acknowledged, so nothing may be mounted.
      if acknowledged != 0 { tally.acknowledgedKept = false }
      tally.blank &+= 1
    } else if outcome < 0 {
      tally.readable = false
    } else if outcome == acknowledged {
      tally.landed &+= 1
    }
  }
  return tally
}

private func powerCut(_ context: inout CaseContext) -> Bool {
  var plain = CutTally(), durable = CutTally(), tornPlain = CutTally(), tornDurable = CutTally()
  let observations = measured(&context) { checks in
    guard
      let cached = BlockLimits(
        capacity: UInt64(deviceBlocks), blockBytes: UInt32(blockBytes), maxVectors: 4, flush: true,
        fua: false, discard: false, zero: false, readOnly: false),
      let forced = BlockLimits(
        capacity: UInt64(deviceBlocks), blockBytes: UInt32(blockBytes), maxVectors: 4, flush: true,
        fua: true, discard: true, zero: false, readOnly: false)
    else {
      checks.fail("the device limits are stated")
      return
    }
    plain = powerCuts(cached, .cacheLost, &checks)
    durable = powerCuts(forced, .cacheLost, &checks)
    tornPlain = powerCuts(cached, .torn, &checks)
    tornDurable = powerCuts(forced, .torn, &checks)
    let all = [plain, durable, tornPlain, tornDurable]
    var writes = true, interrupted = true, removed = true, retired = true, erased = true
    var kept = true, readable = true, confined = true
    for tally in all {
      if tally.writes <= historySteps { writes = false }
      if !tally.interrupted { interrupted = false }
      if !tally.removed { removed = false }
      if !tally.retired { retired = false }
      if !tally.erased { erased = false }
      if !tally.acknowledgedKept { kept = false }
      if !tally.readable { readable = false }
      if !tally.confined { confined = false }
    }
    checks.expect(writes, "the history reaches the device as more writes than it has publications")
    checks.expect(interrupted, "a power cut at every device write interrupts the history")
    checks.expect(removed, "after the cut the device is gone for the kernel and no command is left outstanding")
    checks.expect(retired, "every DMA grant was retired when the device was lost")
    checks.expect(erased, "the volume's plaintext page was erased when the device was lost")
    checks.expect(kept, "every publication acknowledged before the cut is the one the run without a cut made")
    checks.expect(
      readable,
      "after every cut the volume mounts as the last acknowledged publication or the one in flight, reads as that publication and takes another")
    checks.expect(confined, "no cut made the driver reach outside its grants or into kernel secrets")
    checks.expect(
      durable.writes <= plain.writes, "forced-unit-access anchors do not add device writes")
    checks.completeSegment(0)
  }
  context.capture.note("device writes, cached anchors", UInt64(plain.writes))
  context.capture.note("device writes, forced-unit-access anchors", UInt64(durable.writes))
  context.capture.note("cuts after which the publication in flight was found, cache lost", UInt64(plain.landed &+ durable.landed))
  context.capture.note("cuts after which the publication in flight was found, torn", UInt64(tornPlain.landed &+ tornDurable.landed))
  context.capture.note("cuts that left no volume", UInt64(plain.blank &+ durable.blank &+ tornPlain.blank &+ tornDurable.blank))
  return observations.completedSegments == 1
}

// MARK: storage.encryption

private func hexValue(_ byte: UInt8) -> UInt8? {
  switch byte {
  case 48...57: return byte &- 48
  case 97...102: return byte &- 87
  case 65...70: return byte &- 55
  default: return nil
  }
}

/// The NIST vectors of whole 16-byte blocks through `make`'s cipher, both
/// directions. Returns how many were reproduced and how many were not.
private func nistVectors<C: XtsCipher>(
  _ make: (_ tweakKey: UnsafeRawBufferPointer, _ dataKey: UnsafeRawBufferPointer) -> C?
) -> (reproduced: Int, wrong: Int) {
  let text = withUnsafePointer(to: &vectorText) { first in
    withUnsafePointer(to: &vectorTextEnd) { end in
      UnsafeRawBufferPointer(start: first, count: UnsafeRawPointer(end) - UnsafeRawPointer(first))
    }
  }
  let work = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 64 + 64, alignment: 16)
  defer { work.deallocate() }
  let key = UnsafeMutableRawBufferPointer(rebasing: work[0..<64])
  let plain = UnsafeMutableRawBufferPointer(rebasing: work[64..<128])
  let cipher = UnsafeMutableRawBufferPointer(rebasing: work[128..<192])
  let out = UnsafeMutableRawBufferPointer(rebasing: work[192..<256])
  var reproduced = 0, wrong = 0
  var bits = 0, unit: UInt64 = 0, have = 0
  var at = 0
  func field(_ name: StaticString, _ line: Range<Int>) -> Int? {
    let count = name.utf8CodeUnitCount
    guard line.count >= count &+ 3 else { return nil }
    for index in 0..<count where text[line.lowerBound &+ index] != name.utf8Start[index] {
      return nil
    }
    guard text[line.lowerBound &+ count] == 0x20, text[line.lowerBound &+ count &+ 1] == 0x3d,
      text[line.lowerBound &+ count &+ 2] == 0x20
    else { return nil }
    return line.lowerBound &+ count &+ 3
  }
  func decimal(_ range: Range<Int>) -> UInt64 {
    var value: UInt64 = 0
    for index in range {
      guard text[index] >= 48, text[index] <= 57 else { break }
      value = value &* 10 &+ UInt64(text[index] &- 48)
    }
    return value
  }
  func hex(_ range: Range<Int>, into bytes: UnsafeMutableRawBufferPointer) -> Int {
    var count = 0
    var index = range.lowerBound
    while index &+ 1 < range.upperBound, count < bytes.count,
      let high = hexValue(text[index]), let low = hexValue(text[index &+ 1])
    {
      bytes[count] = high << 4 | low
      count &+= 1
      index &+= 2
    }
    return count
  }
  while at < text.count {
    var end = at
    while end < text.count, text[end] != 10, text[end] != 13 { end &+= 1 }
    let line = at..<end
    at = end &+ 1
    if let value = field("COUNT", line) {
      _ = value
      have = 0
    } else if let value = field("DataUnitLen", line) {
      bits = Int(decimal(value..<end))
      have |= 1
    } else if let value = field("Key", line) {
      if hex(value..<end, into: key) == 64 { have |= 2 }
    } else if let value = field("DataUnitSeqNumber", line) {
      unit = decimal(value..<end)
      have |= 4
    } else if let value = field("PT", line) {
      if hex(value..<end, into: plain) &* 8 == bits { have |= 8 }
    } else if let value = field("CT", line) {
      if hex(value..<end, into: cipher) &* 8 == bits { have |= 16 }
    }
    guard have == 31 else { continue }
    have = 0
    // Ciphertext stealing is outside TRFS's whole-block data unit.
    guard bits % 128 == 0, bits > 0, bits <= 512 else { continue }
    let bytes = bits / 8
    // IEEE 1619: the data key, then the tweak key.
    guard
      var made = make(
        UnsafeRawBufferPointer(rebasing: key[32..<64]), UnsafeRawBufferPointer(rebasing: key[0..<32]))
    else {
      wrong &+= 1
      continue
    }
    let target = UnsafeMutableRawBufferPointer(rebasing: out[0..<bytes])
    var same = made.unit(
      from: .init(rebasing: plain[0..<bytes]), to: target, tweak: unit, decrypt: false)
    for index in 0..<bytes where target[index] != cipher[index] { same = false }
    same =
      same
      && made.unit(from: .init(rebasing: cipher[0..<bytes]), to: target, tweak: unit, decrypt: true)
    for index in 0..<bytes where target[index] != plain[index] { same = false }
    if same { reproduced &+= 1 } else { wrong &+= 1 }
  }
  return (reproduced, wrong)
}

private let fileMarker: StaticString = "TARWIN-PLAINTXT!"
private let nameMarker: StaticString = "plain-secret-name"
private let secretBytes = 3 * 4096 + 80

/// A volume with a private name and private contents, written and flushed.
private func writeSecrets<M: TrfsMedia>(_ media: M, _ kernel: Kernel) -> Bool {
  guard kernel.provision(media), var volume = TrfsVolume(media: media, scratch: kernel.scratch),
    volume.formatBlank(), let file = volume.create(1, nameBytes: tag(nameMarker), kind: .file)
  else { return false }
  let source = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
  defer { source.deallocate() }
  let text = tag(fileMarker)
  for index in 0..<secretBytes { source[index] = text[index & 15] }
  return TrfsFileData.write(
    volume: &volume, file: file, offset: 0,
    bytes: UnsafeRawBufferPointer(rebasing: source[0..<secretBytes]), mergePage: kernel.merge)
    == secretBytes && volume.flush()
}

/// Whether a mounted volume holds what `writeSecrets` wrote.
private func readSecrets<M: TrfsMedia>(_ media: M, _ kernel: Kernel) -> Bool {
  guard var volume = TrfsVolume(media: media, scratch: kernel.scratch), volume.mount(),
    let root = volume.snapshot,
    case .file(let file) = volume.lookup(1, nameBytes: tag(nameMarker), in: root),
    volume.length(file, in: root) == UInt64(secretBytes)
  else { return false }
  let text = tag(fileMarker)
  var page = 0
  while page &* 4096 < secretBytes {
    let expected = min(4096, secretBytes &- page &* 4096)
    guard volume.readPage(file, index: UInt64(page), in: root, into: kernel.spare) == expected
    else { return false }
    for index in 0..<expected where kernel.spare[index] != text[index & 15] { return false }
    page &+= 1
  }
  return true
}

private func mediaShows(_ media: Media) -> Int {
  occurrences(tag(fileMarker), in: .init(media.stable))
    &+ occurrences(tag(nameMarker), in: .init(media.stable))
}

private struct DriverView {
  var plaintext = 0, exposed = 0, violations = 0, refused = 0, served = 0
  var lowest = UInt64.max, highest = UInt64(0)
  init(_ kernel: Kernel) {
    plaintext = kernel.channel.pointee.link.plaintext
    exposed = kernel.channel.pointee.link.exposed
    violations = kernel.channel.pointee.link.violations
    refused = kernel.channel.pointee.link.refused
    served = kernel.channel.pointee.link.served
    lowest = kernel.channel.pointee.link.lowest
    highest = kernel.channel.pointee.link.highest
  }
  /// Served, refused nothing, and confined to the partition and its grants.
  var clean: Bool {
    served > 0 && refused == 0 && violations == 0 && exposed == 0 && lowest >= partitionFirst
      && highest < partitionFirst &+ partitionBlocks
  }
}

private func watch(_ kernel: Kernel) {
  kernel.channel.pointee.link.markers[0] = tag(fileMarker)
  kernel.channel.pointee.link.markers[1] = tag(nameMarker)
}

private func cpuAesPresent() -> Bool {
  #if arch(riscv64)
    return TrfsCpuAes.present(
      riscvScalarCrypto: guestIsaStringLists("zkne") && guestIsaStringLists("zknd"))
  #else
    return TrfsCpuAes.present()
  #endif
}

private func encryption(_ context: inout CaseContext) -> Bool {
  var vectors = 0
  var instructions = false
  let observations = measured(&context) { checks in
    guard
      let limits = BlockLimits(
        capacity: UInt64(deviceBlocks), blockBytes: UInt32(blockBytes), maxVectors: 4, flush: true,
        fua: true, discard: true, zero: false, readOnly: false)
    else {
      checks.fail("the device limits are stated")
      return
    }
    instructions = cpuAesPresent()

    // The cipher itself, against the NIST vectors.
    let table = nistVectors { TrfsAes256XtsCipher(keyObject: 1, tweakKey: $0, dataKey: $1) }
    vectors = table.reproduced
    checks.expect(
      table.reproduced > 0 && table.wrong == 0,
      "the portable cipher reproduces every whole-block NIST XTS-AES-256 vector in both directions")
    if instructions {
      let fast = nistVectors {
        TrfsCpuAesXtsCipher(
          keyObject: 1, tweakKey: $0, dataKey: $1, bracket: TrfsOwnedVectorState(),
          riscvScalarCrypto: true)
      }
      checks.expect(
        fast.reproduced == table.reproduced && fast.wrong == 0,
        "the cipher on the CPU's AES instructions reproduces the same NIST vectors")
    }

    // Path 2: the kernel encrypts before a buffer reaches the driver.
    let software = Media(), accelerated = Media(), clear = Media(), inline = Media()
    defer {
      software.release()
      accelerated.release()
      clear.release()
      inline.release()
    }
    guard let first = Kernel(media: software, limits: limits), let cipher = portable(first) else {
      checks.fail("the kernel's block path is set up")
      return
    }
    watch(first)
    let wrote = sealed(first, cipher, false) { writeSecrets($0, first) }
    let softwareView = DriverView(first)
    first.release()
    checks.expect(wrote, "an encrypted volume is formatted, written and flushed through the block path")
    checks.expect(softwareView.clean, "the driver served every command inside the partition and its grants")
    checks.expect(
      softwareView.plaintext == 0,
      "no span the driver was handed to write shows a private name or private contents")
    checks.expect(mediaShows(software) == 0, "the media show neither the private name nor the private contents")

    // The control: the same volume in the clear is visible to the same driver.
    if let kernel = Kernel(media: clear, limits: limits), let io = kernel.io(),
      let staging = kernel.ciphertext, let media = TrfsPlainBlockMedia(io: io, staging: staging)
    {
      watch(kernel)
      let wrote = writeSecrets(media, kernel)
      let view = DriverView(kernel)
      kernel.release()
      checks.expect(
        wrote && view.plaintext > 0 && mediaShows(clear) > 0,
        "the same volume stored in the clear shows both to the driver and on the media")
    } else {
      checks.fail("the control volume is set up")
    }

    // The same volume through the CPU's AES instructions.
    if instructions, let kernel = Kernel(media: accelerated, limits: limits) {
      watch(kernel)
      let made = TrfsCpuAesXtsCipher(
        keyObject: keyObject, tweakKey: kernel.tweakKey, dataKey: kernel.dataKey,
        bracket: TrfsOwnedVectorState(), riscvScalarCrypto: true)
      var wrote = false
      if let made { wrote = sealed(kernel, made, false) { writeSecrets($0, kernel) } }
      let view = DriverView(kernel)
      kernel.release()
      checks.expect(
        wrote && view.clean && view.plaintext == 0,
        "with the CPU's AES instructions the driver is handed ciphertext only")
      checks.expect(
        accelerated.same(software),
        "the media written with the CPU's AES instructions equal the media written with the portable cipher")
    } else if !instructions {
      // The portable cipher stays the cipher of such a processor.
      var keys = InlineArray<64, UInt8>(repeating: 0)
      for index in 0..<64 { keys[index] = UInt8(truncatingIfNeeded: index &* 5 &+ 1) }
      let refused = withUnsafeBytes(of: &keys) { bytes in
        TrfsCpuAesXtsCipher(
          keyObject: 1, tweakKey: .init(rebasing: bytes[0..<32]),
          dataKey: .init(rebasing: bytes[32..<64]), bracket: TrfsOwnedVectorState()) == nil
      }
      checks.expect(refused, "a processor without AES instructions is refused the instruction cipher")
    } else {
      checks.fail("the kernel's block path is set up")
    }

    // A reboot reads the volume back; another key or partition does not.
    if let kernel = Kernel(media: software, limits: limits), let cipher = portable(kernel) {
      let read = sealed(kernel, cipher, false) { readSecrets($0, kernel) }
      checks.expect(read, "the volume mounts with its key after a reboot and reads back")
      kernel.keys[40] ^= 0x10
      if let wrong = portable(kernel) {
        let mounted = sealed(kernel, wrong, true) { media in
          guard var volume = TrfsVolume(media: media, scratch: kernel.scratch) else { return false }
          return volume.mount()
        }
        checks.expect(!mounted, "the volume does not mount under another key")
      }
      kernel.keys[40] ^= 0x10
      if let io = kernel.io(), let cache = kernel.privatePage, let stage = kernel.ciphertext,
        var cipher = portable(kernel), let elsewhere = TrfsPartitionIdentity(low: 0x52, high: 0x9)
      {
        let foreign = TrfsVolumeCryptoBinding(
          partition: elsewhere, keyEpoch: 1, keyObject: keyObject, blocks: io.blocks)
        let otherKey = kernel.binding(io, keyObject: keyObject &+ 1)
        let short = kernel.partition.flatMap {
          TrfsVolumeCryptoBinding(partition: $0, keyEpoch: 1, keyObject: keyObject, blocks: io.blocks &- 1)
        }
        let refused = withUnsafeMutablePointer(to: &cipher) { cipher in
          [foreign, otherKey, short].allSatisfy { binding in
            guard let binding else { return false }
            return TrfsEncryptedMedia(
              io: io, cipher: cipher, privatePage: cache, ciphertext: stage, binding: binding) == nil
          }
        }
        checks.expect(
          refused,
          "a key bound to another partition, another key object or another geometry is refused before it is used")
      } else {
        checks.fail("the bindings are made")
      }
      kernel.release()
    } else {
      checks.fail("the kernel's block path is set up")
    }

    // Path 1: a controller with a hardware-held key. Software names the key
    // by its object reference and holds none of its bytes.
    if let kernel = Kernel(media: inline, limits: limits), let io = kernel.io(),
      let binding = kernel.binding(io, keyObject: keyObject), let plaintextPin = kernel.ciphertext,
      let hardware = portable(kernel)
    {
      let slot = UnsafeMutablePointer<TrfsAes256XtsCipher>.allocate(capacity: 1)
      slot.initialize(to: hardware)
      kernel.channel.pointee.link.hardwareKey = slot
      // From here the kernel holds no key bytes at all.
      for index in 0..<64 { kernel.keys[index] = 0 }
      var asked: UInt64 = 0
      // Path 3: a controller that cannot take a wrapped key is not used.
      let refused = TrfsInlineEncryptedMedia(io: io, plaintext: plaintextPin, binding: binding) { _ in
        false
      }
      checks.expect(
        refused == nil && kernel.channel.pointee.link.keyslot == 0
          && kernel.channel.pointee.link.served == 0,
        "inline encryption is not used when the controller does not take the wrapped key, and nothing reaches the device")
      let media = TrfsInlineEncryptedMedia(io: io, plaintext: plaintextPin, binding: binding) {
        asked = $0.keyObject
        kernel.channel.pointee.link.keyslot = $0.keyObject
        return true
      }
      var wrote = false
      if let media { wrote = writeSecrets(media, kernel) }
      let view = DriverView(kernel)
      checks.expect(
        wrote && asked == keyObject && view.clean,
        "with a hardware-held key the controller is programmed with the key's object reference and serves the volume")
      checks.expect(
        mediaShows(inline) == 0 && inline.same(software),
        "the media written through the controller equal the media the kernel's own cipher writes")
      slot.deinitialize(count: 1)
      slot.deallocate()
      kernel.channel.pointee.link.hardwareKey = nil
      kernel.release()
    } else {
      checks.fail("the inline path is set up")
    }
    checks.completeSegment(0)
  }
  context.capture.note("NIST whole-block vectors reproduced", UInt64(vectors))
  context.capture.note(instructions ? "cpu-aes present" : "cpu-aes absent")
  return observations.completedSegments == 1
}

// MARK: storage.qos

private struct Slots {
  let slots: UnsafeMutableBufferPointer<BlockSlot>
  init(_ count: Int) {
    slots = .allocate(capacity: count)
    for index in 0..<count { (slots.baseAddress! + index).initialize(to: BlockSlot()) }
  }
  func release() {
    slots.deinitialize()
    slots.deallocate()
  }
}

private func command(_ op: BlockOp, _ lba: UInt64, _ blocks: UInt64, _ qos: IoQos, _ queue: UInt32 = 0)
  -> BlockCommand
{
  BlockCommand(op: op, lba: lba, blocks: blocks, qos: qos, queue: queue)
}

/// How many lower-class commands leave the device between the arrival of a
/// UserInteractive 4 KiB read and its issue, at most over the hardware
/// queues, when it arrives behind `backlog` queued Utility and Background
/// commands. Nil when the scheduler did not behave as a scheduler at all.
private func interactiveWait(queues: UInt32, depth: UInt32, backlog: Int, seed: UInt64)
  -> Int?
{
  let pending = backlog &+ Int(queues) &+ 1
  let slab = Slots(pending)
  defer { slab.release() }
  guard
    let limits = BlockLimits(
      capacity: 1 << 24, blockBytes: 512, maxVectors: 64, flush: true, fua: true, discard: true,
      zero: true, readOnly: false),
    var queue = BlockQueue(
      limits: limits, queueCount: queues, pendingLimit: pending, depth: depth, slots: slab.slots)
  else { return nil }
  var order = Shuffle(state: seed)
  var flight = [[UInt64]](repeating: [], count: Int(queues))
  // Lower-class work, issued as far as the scheduler lets it go.
  for index in 0..<backlog {
    let draw = order.next()
    let id = queue.enqueue(
      command(
        draw & 1 == 0 ? .read : .write, UInt64(index) &* 64, 8 &+ (draw >> 8) % 48,
        draw & 2 == 0 ? .utility : .background, UInt32(truncatingIfNeeded: draw >> 16) % queues))
    guard id != 0 else { return nil }
  }
  for hardware in 0..<queues {
    while true {
      let id = queue.dispatch(hardware)
      if id == 0 { break }
      flight[Int(hardware)].append(id)
    }
  }
  var worst = 0
  for hardware in 0..<queues {
    let read = queue.enqueue(
      command(.read, (1 << 23) &+ UInt64(hardware) &* 64, 8, .interactive, hardware))
    guard read != 0 else { return nil }
    var waited = 0
    while true {
      let id = queue.dispatch(hardware)
      if id == read { break }
      if id != 0 {
        // Lower-class work issued after the read arrived: the read waits
        // for it as for work that was in flight when it arrived.
        flight[Int(hardware)].append(id)
        continue
      }
      guard let done = flight[Int(hardware)].popLast(), queue.complete(hardware, 1, done) else {
        return nil
      }
      waited &+= 1
      guard waited <= backlog else { return nil }
    }
    worst = max(worst, waited)
    guard queue.complete(hardware, 1, read) else { return nil }
  }
  return worst
}

private func qos(_ context: inout CaseContext) -> Bool {
  var worst = 0, configurations = 0, held = 0
  let observations = measured(&context) { checks in
    guard
      let limits = BlockLimits(
        capacity: 1 << 20, blockBytes: 512, maxVectors: 64, flush: true, fua: true, discard: true,
        zero: true, readOnly: false)
    else {
      checks.fail("the device limits are stated")
      return
    }

    // Precedence among queued requests.
    do {
      let slab = Slots(16)
      defer { slab.release() }
      guard
        var queue = BlockQueue(
          limits: limits, queueCount: 1, pendingLimit: 16, depth: 8, slots: slab.slots)
      else {
        checks.fail("a scheduler is made")
        return
      }
      let utility = queue.enqueue(command(.write, 0, 8, .utility))
      let background = queue.enqueue(command(.write, 64, 8, .background))
      let overlapped = queue.enqueue(command(.read, 4, 8, .interactive))
      let initiated = queue.enqueue(command(.read, 128, 8, .initiated))
      let interactive = queue.enqueue(command(.read, 192, 8, .interactive))
      let firstOut = queue.dispatch(0), secondOut = queue.dispatch(0)
      checks.expect(
        utility != 0 && background != 0 && overlapped != 0 && firstOut == interactive
          && secondOut == initiated,
        "UserInteractive and UserInitiated requests are issued before Utility and Background requests queued earlier")
      let third = queue.dispatch(0)
      checks.expect(
        third == utility && queue.dispatch(0) == 0,
        "one lower-class request follows, and a read that overlaps an earlier write stays behind it whatever its class")
      checks.expect(
        queue.complete(0, 1, utility) && queue.dispatch(0) == overlapped,
        "the overlapping read is issued once the write it follows completed")
    }

    // The target: at most one in-flight request per queue ahead of a
    // UserInteractive 4 KiB read.
    var bounded = true, ran = true
    var seed: UInt64 = 0x243F_6A88_85A3_08D3
    for queues in [UInt32(1), 2, 4] {
      for depth in [UInt32(1), 2, 8, 32] {
        for backlog in [1, 7, 60] {
          seed = seed &* 6364136223846793005 &+ 1442695040888963407
          guard
            let result = interactiveWait(
              queues: queues, depth: depth, backlog: backlog &* Int(queues), seed: seed | 1)
          else {
            ran = false
            continue
          }
          configurations &+= 1
          worst = max(worst, result)
          if result > 1 { bounded = false }
        }
      }
    }
    checks.expect(ran, "every scheduler configuration accepted and completed its work")
    checks.expect(
      bounded,
      "a UserInteractive 4 KiB read waits for at most one lower-class request on its queue")

    // The Background share: not throttled on an idle device, held while
    // foreground work is pending, released when the device is idle again.
    do {
      let slab = Slots(32)
      defer { slab.release() }
      guard
        var queue = BlockQueue(
          limits: limits, queueCount: 1, pendingLimit: 32, depth: 16, slots: slab.slots)
      else {
        checks.fail("a scheduler is made")
        return
      }
      var free = true
      for index in 0..<64 {
        let id = queue.enqueue(command(.write, UInt64(index) &* 256, 256, .background))
        if id == 0 || queue.dispatch(0) != id || !queue.complete(0, 1, id) { free = false }
      }
      checks.expect(free, "Background writes on an idle device are each issued at once")
      // Background completes beside foreground work, which puts it over
      // its share; then foreground work keeps coming.
      var read = queue.enqueue(command(.read, 1 << 19, 8, .interactive))
      let beside = queue.enqueue(command(.write, 0, 256, .background))
      let issued = queue.dispatch(0) == read && queue.dispatch(0) == beside
      let finished = queue.complete(0, 1, beside)
      let waiting = queue.enqueue(command(.write, 512, 256, .background))
      let utility = queue.enqueue(command(.write, 4096, 256, .utility))
      checks.expect(
        issued && finished && waiting != 0 && utility != 0 && queue.dispatch(0) == utility
          && queue.complete(0, 1, utility),
        "Utility work is issued beside foreground work without a bandwidth share")
      var released = false
      var foregroundBlocks = 0
      while foregroundBlocks < 1 << 16 {
        let next = queue.dispatch(0)
        if next == waiting {
          released = true
          break
        }
        guard next == 0 else { break }
        let following = queue.enqueue(
          command(.read, (1 << 19) &+ UInt64(foregroundBlocks &+ 8), 8, .interactive))
        guard following != 0, queue.complete(0, 1, read), queue.dispatch(0) == following else { break }
        read = following
        foregroundBlocks &+= 8
      }
      held = foregroundBlocks
      checks.expect(
        released && foregroundBlocks > 0,
        "Background work over its share is held while foreground work is pending, and is issued after a bounded amount of foreground work")
      // Over its share again, with foreground work in flight.
      let more = queue.complete(0, 1, waiting)
      let again = queue.enqueue(command(.write, 1024, 256, .background))
      let stays = queue.dispatch(0) == 0
      // The foreground work ends: the device is idle.
      let idle = queue.complete(0, 1, read)
      checks.expect(
        more && again != 0 && stays && idle && queue.dispatch(0) == again,
        "the held Background work is issued as soon as no foreground work is pending")
    }

    // A command carries the class of the thread it is issued for, through
    // the client, the rings and into the driver's record.
    let media = Media()
    defer { media.release() }
    if let small = BlockLimits(
      capacity: UInt64(deviceBlocks), blockBytes: UInt32(blockBytes), maxVectors: 4, flush: true,
      fua: false, discard: false, zero: false, readOnly: false),
      let kernel = Kernel(media: media, limits: small), let io = kernel.io(.interactive),
      let stage = kernel.ciphertext
    {
      let moved =
        io.transfer(2, physical: stage.physical, count: 4096, read: true) == 4096
        && io.at(.background).transfer(3, physical: stage.physical, count: 4096, read: false) == 4096
        && io.at(.utility).flush()
      let seen = kernel.channel.pointee.link.recorded == 3
        && kernel.channel.pointee.link.classes[0] == .interactive
        && kernel.channel.pointee.link.classes[1] == .background
        && kernel.channel.pointee.link.classes[2] == .utility
        && kernel.channel.pointee.link.operations[0] == .read
        && kernel.channel.pointee.link.operations[1] == .write
        && kernel.channel.pointee.link.operations[2] == .flush
      kernel.release()
      checks.expect(
        moved && seen, "each request reaches the driver carrying the class of the work it serves")
    } else {
      checks.fail("the kernel's block path is set up")
    }
    checks.completeSegment(0)
  }
  context.capture.note("scheduler configurations measured", UInt64(configurations))
  context.capture.note("most lower-class completions a UserInteractive read waited for", UInt64(worst))
  context.capture.note("foreground blocks completed before held Background work was issued", UInt64(held))
  return observations.completedSegments == 1
}

func storageCases() -> [GuestCase] {
  [
    GuestCase("storage.power-cut") { context in
      measuredStorageBehavior(&context, behavior: "crash-consistency-power-cut", powerCut)
    },
    GuestCase("storage.encryption") { context in
      measuredStorageBehavior(&context, behavior: "encryption-paths", encryption)
    },
    GuestCase("storage.qos") { context in
      measuredStorageBehavior(&context, behavior: "io-qos", qos)
    },
  ]
}

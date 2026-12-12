#if os(Linux) && arch(x86_64)
import Glibc
import Synchronization
import TVMM

// What the machine runtime and the device models need from an embedder on a
// Linux host: the serialized lane, guest RAM as bytes, threads, and the
// console and disk the virtio devices are backed by.

/// The machine's lane: one lock and one condition. Work a device schedules
/// from inside a body (a queue to service again) runs before that body's
/// caller leaves the lane, never inside the device call that scheduled it.
final class Lane: TvmmMachineLane, @unchecked Sendable {
  private var mutex = pthread_mutex_t()
  private var condition = pthread_cond_t()
  private var deferred: [() -> Void] = []
  private var draining = false

  init() {
    pthread_mutex_init(&mutex, nil)
    pthread_cond_init(&condition, nil)
  }
  deinit {
    pthread_cond_destroy(&condition)
    pthread_mutex_destroy(&mutex)
  }

  func serialized<T>(_ body: () -> T) -> T {
    pthread_mutex_lock(&mutex)
    defer { pthread_mutex_unlock(&mutex) }
    let result = body()
    drain()
    return result
  }
  func sleep() {
    drain()
    pthread_cond_wait(&condition, &mutex)
  }
  func wakeAll() { pthread_cond_broadcast(&condition) }

  /// Inside a body: run `work` on the lane after the current device call
  /// has returned.
  func later(_ work: @escaping () -> Void) { deferred.append(work) }

  private func drain() {
    guard !draining else { return }
    draining = true
    var next = 0
    while next < deferred.count {
      deferred[next]()
      next += 1
    }
    deferred.removeAll(keepingCapacity: true)
    draining = false
  }
}

/// A thread running one closure; `join` waits for it.
final class HostThread {
  private var thread = pthread_t()
  private final class Body {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
  }
  init?(_ run: @escaping @Sendable () -> Void) {
    let body = Unmanaged.passRetained(Body(run))
    let made = pthread_create(
      &thread, nil,
      { argument in
        Unmanaged<Body>.fromOpaque(argument!).takeRetainedValue().run()
        return nil
      }, body.toOpaque())
    guard made == 0 else {
      body.release()
      return nil
    }
  }
  func join() { pthread_join(thread, nil) }
}

/// Guest RAM, one aperture, as this process sees it. The memory is mapped
/// for the life of the machine, so every range inside the aperture is
/// pinned in the sense the device models mean.
final class GuestRam: @unchecked Sendable {
  /// Where the guest has its RAM. The memory behind it is one run of
  /// `aperture.size` bytes: what lies above the aperture's gap follows
  /// what lies below it directly, and an offset into that run (a
  /// snapshot's page number, a dirty bit's index) names a byte of RAM
  /// wherever the guest has it.
  let aperture: GuestAperture
  private let base: UnsafeMutableRawPointer
  /// A locked instruction on this word is the full fence the virtio
  /// notification check needs.
  private let fence = Atomic<UInt64>(0)

  /// One bit per 4 KiB page the VMM itself has written since the bits
  /// were last taken; nil until an incremental snapshot needs them. The
  /// hypervisor's dirty log has only the guest's own writes (§23.3). Kept
  /// on the machine lane, where every device model writes.
  private var written: [UInt64]?

  /// Gives the host back the storage of a range of the memory, by offset
  /// and length in host pages; the range then reads as zeroes.
  private let release: (UInt64, UInt64) -> Bool

  init(
    aperture: GuestAperture, base: UnsafeMutableRawPointer,
    release: @escaping (UInt64, UInt64) -> Bool = { _, _ in false }
  ) {
    self.aperture = aperture
    self.base = base
    self.release = release
  }

  /// Give the host back the storage of `count` guest bytes at `guest`,
  /// whole pages of RAM (§24.2 ballooning and free-page reporting): what
  /// they held is gone, and they read as zeroes until written again. That
  /// is a change of their contents no guest write made, so it counts as
  /// the VMM's own. False when the host kept them.
  func discard(_ guest: UInt64, _ count: UInt64) -> Bool {
    guard count != 0, guest % 4096 == 0, count % 4096 == 0, let offset = offset(guest, count),
      release(offset, count)
    else { return false }
    wrote(guest, count)
    return true
  }

  /// Put `bytes`, whole pages of a snapshot's memory image, at `offset` of
  /// the memory, which nothing has written yet. A page of zeroes is left alone: the
  /// memory already reads so, and stays without storage, as the page was
  /// when the snapshot was taken of a guest that had given it back.
  func fill(offset: UInt64, _ bytes: [UInt8]) -> Bool {
    guard bytes.count % 4096 == 0, offset % 4096 == 0, offset <= aperture.size,
      UInt64(bytes.count) <= aperture.size - offset
    else { return false }
    let target = base + Int(offset)
    bytes.withUnsafeBytes { source in
      var page = 0
      while page < source.count {
        var any: UInt64 = 0
        var word = page
        while word < page + 4096 {
          any |= source.loadUnaligned(fromByteOffset: word, as: UInt64.self)
          word += 8
        }
        if any != 0 {
          (target + page).copyMemory(from: source.baseAddress! + page, byteCount: 4096)
        }
        page += 4096
      }
    }
    return true
  }

  /// How much of the guest's RAM the host holds storage for right now.
  func residentBytes() -> UInt64 {
    let chunk = 64 << 20
    var vector = [UInt8](repeating: 0, count: chunk >> 12)
    var resident: UInt64 = 0
    var offset = 0
    let length = Int(aperture.size)
    while offset < length {
      let count = min(chunk, length - offset)
      guard mincore(base + offset, count, &vector) == 0 else { return resident }
      for page in 0..<((count + 4095) >> 12) where vector[page] & 1 != 0 { resident += 4096 }
      offset += count
    }
    return resident
  }

  /// Record that the VMM wrote `count` bytes at `guest`, which are RAM.
  private func wrote(_ guest: UInt64, _ count: UInt64) {
    guard written != nil, count != 0, let offset = offset(guest, count) else { return }
    let first = offset >> 12
    let last = (offset + count - 1) >> 12
    for page in first...last { written![Int(page >> 6)] |= 1 << (page & 63) }
  }

  /// The pages the VMM wrote since the last call, which then start anew;
  /// nil on the first call, which starts the tracking.
  func takeWritten() -> [UInt64]? {
    let words = Int((aperture.size >> 12) + 63) / 64
    defer { written = [UInt64](repeating: 0, count: words) }
    return written
  }

  /// Where in the memory `count` guest bytes at `guest` are, nil unless
  /// all are RAM: none in the aperture's gap, and no run across it.
  func offset(_ guest: UInt64, _ count: UInt64) -> UInt64? {
    guard guest >= aperture.base, count <= aperture.length,
      guest - aperture.base <= aperture.length - count
    else { return nil }
    guard aperture.gapLength != 0, guest + count > aperture.gapBase else {
      return guest - aperture.base
    }
    let above = aperture.gapBase + aperture.gapLength
    guard guest >= above else { return nil }
    return guest - aperture.base - aperture.gapLength
  }

  /// The host address of `count` guest bytes, nil unless all are RAM.
  func pointer(_ guest: UInt64, _ count: UInt64) -> UnsafeMutableRawPointer? {
    guard let offset = offset(guest, count) else { return nil }
    return base + Int(offset)
  }

  /// Put `bytes` exactly at `offset` of the contiguous memory image. Unlike
  /// snapshot fill this writes zero pages too: live migration may copy one
  /// page again after the running guest changed it back to zero, and the
  /// destination must replace the earlier nonzero bytes rather than treating
  /// zero as an optimization hint.
  func writeImage(offset: UInt64, _ bytes: [UInt8]) -> Bool {
    guard bytes.count % 4096 == 0, offset % 4096 == 0, offset <= aperture.size,
      UInt64(bytes.count) <= aperture.size - offset
    else { return false }
    let target = base + Int(offset)
    bytes.withUnsafeBytes { source in
      if let from = source.baseAddress, !bytes.isEmpty {
        target.copyMemory(from: from, byteCount: bytes.count)
      }
    }
    return true
  }

  /// `count` bytes of the memory at `offset`, for a snapshot's image;
  /// empty unless all are in it.
  func image(offset: UInt64, count: Int) -> [UInt8] {
    guard count > 0, offset <= aperture.size, UInt64(count) <= aperture.size - offset else {
      return []
    }
    return [UInt8](UnsafeRawBufferPointer(start: base + Int(offset), count: count))
  }

  // x86-64 loads and stores are already acquire and release.
  func load16(_ guest: UInt64) -> UInt16 {
    pointer(guest, 2)?.loadUnaligned(as: UInt16.self) ?? 0
  }
  func store16(_ guest: UInt64, _ value: UInt16) {
    guard let target = pointer(guest, 2) else { return }
    target.storeBytes(of: value, as: UInt16.self)
    wrote(guest, 2)
  }
  func store32(_ guest: UInt64, _ value: UInt32) {
    guard let target = pointer(guest, 4) else { return }
    target.storeBytes(of: value, as: UInt32.self)
    wrote(guest, 4)
  }
  func read(_ guest: UInt64, count: Int) -> [UInt8] {
    guard count > 0, let source = pointer(guest, UInt64(count)) else { return [] }
    return [UInt8](UnsafeRawBufferPointer(start: source, count: count))
  }
  func write(_ guest: UInt64, _ bytes: ArraySlice<UInt8>) -> Bool {
    guard let target = pointer(guest, UInt64(bytes.count)) else { return false }
    bytes.withUnsafeBytes { source in
      if let from = source.baseAddress { target.copyMemory(from: from, byteCount: source.count) }
    }
    wrote(guest, UInt64(bytes.count))
    return true
  }
  func store8(_ guest: UInt64, _ value: UInt8) {
    guard let target = pointer(guest, 1) else { return }
    target.storeBytes(of: value, as: UInt8.self)
    wrote(guest, 1)
  }
  func fullFence() { fence.add(1, ordering: .sequentiallyConsistent) }
}

/// What every device host shares: RAM, the lane and message delivery.
class DeviceHost: PinnedQueueMemory {
  let memory: GuestRam
  let lane: Lane
  private let deliver: (UInt64, UInt32) -> Bool
  var ram: GuestAperture { memory.aperture }

  init(memory: GuestRam, lane: Lane, deliver: @escaping (UInt64, UInt32) -> Bool) {
    self.memory = memory
    self.lane = lane
    self.deliver = deliver
  }

  func load16Acquire(_ guest: UInt64) -> UInt16 { memory.load16(guest) }
  func store16Release(_ guest: UInt64, _ value: UInt16) { memory.store16(guest, value) }
  func read(_ guest: UInt64, count: Int) -> [UInt8] { memory.read(guest, count: count) }
  func store32(_ guest: UInt64, _ value: UInt32) { memory.store32(guest, value) }
  func beforeNotificationCheck() { memory.fullFence() }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func setBusMaster(_ enabled: Bool) -> Bool { true }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    for span in spans where span.length != 0 {
      guard memory.pointer(span.address, span.length) != nil else { return .invalid }
    }
    return body()
  }
  func readByte(_ address: UInt64) -> UInt8 {
    memory.pointer(address, 1)?.load(as: UInt8.self) ?? 0
  }
  func writeByte(_ address: UInt64, _ value: UInt8) {
    memory.store8(address, value)
  }
  func inject(message: UInt64, data: UInt32) -> Bool { deliver(message, data) }
  /// The machine has no interrupt lines (§23.4: the local APIC only).
  func setINTx(asserted: Bool) {}
}

@_silgen_name("getrandom")
private func hostRandom(_ buffer: UnsafeMutableRawPointer?, _ count: Int, _ flags: UInt32) -> Int
/// `GRND_NONBLOCK`: an unseeded source answers at once that it has nothing.
private let randomWithoutWaiting: UInt32 = 1

/// The host's entropy for the guest (§24.3 virtio-rng): the kernel's
/// random source, read without waiting. Before the host's source is
/// seeded it has nothing to give, and the device waits for it rather
/// than hand the guest anything else.
/// The TPM's random numbers (TPM2_GetRandom): the host's, and none rather
/// than fewer when its generator is not seeded yet.
final class TpmEntropy: VirtualTPMEntropySource {
  func randomBytes(_ count: Int) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: count)
    var filled = 0
    while filled < count {
      let got = bytes.withUnsafeMutableBytes {
        hostRandom($0.baseAddress! + filled, count - filled, randomWithoutWaiting)
      }
      guard got > 0 else { return nil }
      filled += got
    }
    return bytes
  }
}

/// The TPM's monotonic time source: the host kernel's `CLOCK_MONOTONIC`.
/// A failure of that primitive is a machine-composition invariant violation,
/// never something the guest may observe as invented or resetting TPM time.
final class TpmClock: VirtualTPMClockSource {
  func monotonicNanoseconds() -> UInt64 {
    var time = timespec()
    precondition(clock_gettime(CLOCK_MONOTONIC, &time) == 0, "CLOCK_MONOTONIC is unavailable")
    precondition(time.tv_sec >= 0, "CLOCK_MONOTONIC is negative")
    let seconds = UInt64(time.tv_sec)
    let (secondsInNanoseconds, overflow) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
    let (nanoseconds, additionOverflow) = secondsInNanoseconds.addingReportingOverflow(UInt64(time.tv_nsec))
    precondition(!overflow && !additionOverflow, "CLOCK_MONOTONIC is outside the TPM time representation")
    return nanoseconds
  }
}

final class EntropySource: DeviceHost, EntropyHost, @unchecked Sendable {
  var device: VirtioRNG?
  /// The thread that waits for the host's source to be seeded, if one
  /// was ever needed; a seeded source stays so. Guarded by the lane.
  private var waiter: HostThread?
  private let stopped = Atomic<Bool>(false)

  func pin(layout: SplitQueueLayout) -> Bool { true }
  func reset() -> Bool { true }

  func entropy(_ capacity: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: capacity)
    let count = bytes.withUnsafeMutableBytes {
      hostRandom($0.baseAddress, $0.count, randomWithoutWaiting)
    }
    return count > 0 ? Array(bytes[..<count]) : []
  }

  func schedule(waitingForEntropy: Bool) {
    guard waitingForEntropy else {
      lane.later { [weak self] in _ = self?.device?.resume() }
      return
    }
    // The source is not seeded yet: one thread waits until it is, in
    // steps so the machine's end is not held up, then has the device try
    // again.
    guard waiter == nil else { return }
    waiter = HostThread { [weak self] in
      var probe: UInt8 = 0
      while true {
        guard let self, !self.stopped.load(ordering: .relaxed) else { return }
        if hostRandom(&probe, 1, randomWithoutWaiting) == 1 { break }
        usleep(100_000)
      }
      guard let self else { return }
      self.lane.serialized { _ = self.device?.resume() }
    }
  }

  /// The machine ended: the device is let go and no thread is left waiting.
  func stop() {
    stopped.store(true, ordering: .relaxed)
    let thread = lane.serialized { () -> HostThread? in
      device = nil
      return waiter
    }
    thread?.join()
  }
}

/// The guest's memory balloon (§24.2, §24.3 virtio-balloon, VM-053): a
/// page the guest puts in the balloon, and a range it reports free, goes
/// back to the host at once, and comes back zero-filled when the guest
/// next touches it. Taking a page out of the balloon needs nothing of the
/// host: the page is the guest's again and is given storage when written.
final class MemoryBalloon: DeviceHost, BalloonHost, @unchecked Sendable {
  var device: VirtioBalloon?
  /// Bytes given back to the host since the machine started, by either
  /// way. Guarded by the lane.
  private(set) var releasedBytes: UInt64 = 0

  func reset() -> Bool { true }

  func applyBalloon(_ queue: BalloonQueue, pages: [UInt64]) -> Bool {
    guard queue == .inflate else { return queue == .deflate }
    // Runs of adjacent pages go back in one step each. The driver sends
    // them in the order it allocated them, which is mostly descending or
    // ascending, so runs are joined in either direction.
    var start: UInt64 = 0
    var count: UInt64 = 0
    for page in pages {
      if count != 0, page == start + count {
        count += 4096
      } else if count != 0, page + 4096 == start {
        start = page
        count += 4096
      } else {
        if count != 0 { give(start, count) }
        start = page
        count = 4096
      }
    }
    if count != 0 { give(start, count) }
    return true
  }

  func discardReported(_ extents: [Segment]) -> Bool {
    for extent in extents { give(extent.address, extent.length) }
    return true
  }

  /// A range the host would not take stays as it is, which the guest
  /// cannot tell from one it took: its contents were the guest's to lose.
  private func give(_ guest: UInt64, _ count: UInt64) {
    if memory.discard(guest, count) { releasedBytes &+= count }
  }

  func schedule(queue: Int, waiting: Bool) {
    lane.later { [weak self] in _ = self?.device?.resume(queue: queue) }
  }
}

/// Open the regular file behind a virtio-pmem device. A new or empty file
/// is made exactly `bytes` long; a nonempty existing file must already
/// have exactly that length, so an invocation can never truncate another
/// memory's contents away (VM-068).
enum PersistentMemoryFile {
  static func openBacking(path: String, bytes: UInt64) -> Int32? {
    guard bytes != 0, bytes % 4096 == 0, bytes <= UInt64(Int64.max) else { return nil }
    let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    // One directly addressed memory has one machine at a time; the lock is
    // released by closing this descriptor.
    guard descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
      if descriptor >= 0 { close(descriptor) }
      return nil
    }
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
      close(descriptor)
      return nil
    }
    if off_t(bytes) == status.st_size { return descriptor }
    guard status.st_size == 0, ftruncate(descriptor, off_t(bytes)) == 0 else {
      close(descriptor)
      return nil
    }
    return descriptor
  }
}

private enum PmemFlushStage {
  case idle
  case requested
  case running
  case complete(PmemFlushCompletion)
}

private struct PmemFlushTarget: @unchecked Sendable {
  var base: UnsafeMutableRawPointer
  var length: Int
  var descriptor: Int32

  func flush() -> Bool {
    var synced = false
    while true {
      if msync(base, length, MS_SYNC) == 0 {
        synced = true
        break
      }
      if errno != EINTR { break }
    }
    var durable = false
    while true {
      if fdatasync(descriptor) == 0 {
        durable = true
        break
      }
      if errno != EINTR { break }
    }
    return synced && durable
  }
}

private final class PmemResumeBox: @unchecked Sendable {
  var resume: (() -> Void)?
}

/// One backing-flush operation at a time, off the machine's device lane.
/// The worker owns the host operation generation: a request becomes one
/// completion exactly once, reset waits for and consumes any operation of
/// the old generation, and destruction stops only after a running operation
/// has finished (VM-068).
private final class PmemFlushShared: @unchecked Sendable {
  var mutex = pthread_mutex_t()
  var condition = pthread_cond_t()
  var stage = PmemFlushStage.idle
  var stopping = false

  init() {
    pthread_mutex_init(&mutex, nil)
    pthread_cond_init(&condition, nil)
  }
  deinit {
    pthread_cond_destroy(&condition)
    pthread_mutex_destroy(&mutex)
  }

  func isRequested() -> Bool {
    if case .requested = stage { return true }
    return false
  }
  func isIdle() -> Bool {
    if case .idle = stage { return true }
    return false
  }
  func isActive() -> Bool {
    if case .requested = stage { return true }
    if case .running = stage { return true }
    return false
  }
}

private final class PmemFlushWorker: @unchecked Sendable {
  private let shared = PmemFlushShared()
  private var thread: HostThread?
  private var joined = false

  init?(
    perform: @escaping @Sendable () -> Bool,
    completed: @escaping @Sendable () -> Void
  ) {
    thread = nil
    let state = shared
    let made = HostThread {
      while true {
        pthread_mutex_lock(&state.mutex)
        while !state.stopping && !state.isRequested() {
          pthread_cond_wait(&state.condition, &state.mutex)
        }
        if state.stopping && !state.isRequested() {
          pthread_mutex_unlock(&state.mutex)
          return
        }
        state.stage = .running
        pthread_mutex_unlock(&state.mutex)

        let succeeded = perform()

        pthread_mutex_lock(&state.mutex)
        state.stage = .complete(succeeded ? .success : .failure)
        pthread_cond_broadcast(&state.condition)
        pthread_mutex_unlock(&state.mutex)
        completed()
      }
    }
    guard let made else { return nil }
    thread = made
  }

  deinit { stop() }

  func stop() {
    guard !joined else { return }
    joined = true
    pthread_mutex_lock(&shared.mutex)
    shared.stopping = true
    pthread_cond_broadcast(&shared.condition)
    pthread_mutex_unlock(&shared.mutex)
    thread?.join()
  }

  func begin() -> Bool {
    pthread_mutex_lock(&shared.mutex)
    defer { pthread_mutex_unlock(&shared.mutex) }
    guard !shared.stopping, shared.isIdle() else { return false }
    shared.stage = .requested
    pthread_cond_signal(&shared.condition)
    return true
  }

  func finish() -> PmemFlushCompletion? {
    pthread_mutex_lock(&shared.mutex)
    defer { pthread_mutex_unlock(&shared.mutex) }
    guard case .complete(let completion) = shared.stage else { return nil }
    shared.stage = .idle
    return completion
  }

  /// Consume a completed operation when the generation is quiesced. False
  /// while one is requested or running; the caller retries after the lane
  /// wakes for the worker's completion.
  func quiesce() -> Bool {
    pthread_mutex_lock(&shared.mutex)
    defer { pthread_mutex_unlock(&shared.mutex) }
    if shared.isActive() { return false }
    if case .complete = shared.stage { shared.stage = .idle }
    return true
  }
}

/// The host side of virtio-pmem (§24.3, VM-068). The memory object's pages
/// are the backing file's shared pages, so the guest writes the file in
/// place. Flushes run on the worker above rather than stopping every device
/// behind a large file's writeback; the worker's completion schedules the
/// retained virtqueue head on the machine lane.
final class PersistentMemory: DeviceHost, PersistentMemoryHost, @unchecked Sendable {
  private let descriptor: Int32
  /// The open backing file, for the memory-object placement that happens
  /// before the device is composed.
  var fileDescriptor: Int32 { descriptor }
  let persistentMemory: GuestAperture
  var device: VirtioPmem?
  private let flushes: PmemFlushWorker

  init?(
    path: String, bytes: UInt64, base: UnsafeMutableRawPointer,
    aperture: GuestAperture, memory: GuestRam, lane: Lane,
    deliver: @escaping (UInt64, UInt32) -> Bool
  ) {
    guard bytes <= UInt64(Int.max), let descriptor = PersistentMemoryFile.openBacking(
      path: path, bytes: bytes)
    else { return nil }
    self.descriptor = descriptor
    persistentMemory = aperture
    let target = PmemFlushTarget(base: base, length: Int(bytes), descriptor: descriptor)
    let resume = PmemResumeBox()
    guard
      let flushes = PmemFlushWorker(
        perform: { target.flush() },
        completed: {
          lane.serialized {
            lane.wakeAll()
            resume.resume?()
          }
        })
    else {
      close(descriptor)
      return nil
    }
    self.flushes = flushes
    super.init(memory: memory, lane: lane, deliver: deliver)
    resume.resume = { [weak self] in _ = self?.device?.resume() }
  }

  deinit {
    // The worker can be inside fdatasync; it finishes that operation before
    // the descriptor it names is closed. HostMachine also stops it before
    // the runtime objects it completes into are torn down.
    flushes.stop()
    close(descriptor)
  }

  func stopFlushes() { flushes.stop() }

  /// An independently descriptor-owning view of this backing for the
  /// explicit live-migration storage stream. Persistent memory is machine
  /// storage, unlike a read-only disk whose bytes are external identity.
  func migrationStorageObject() -> HostMigrationStorageObject? {
    guard
      let object = MigrationStorageObject(
        kind: .persistentMemory, index: 0, byteCount: persistentMemory.length)
    else { return nil }
    return HostMigrationStorageObject.borrowing(object: object, descriptor: descriptor)
  }

  func pin(layout: SplitQueueLayout) -> Bool { true }

  func reset() -> Bool {
    // Sleeping here yields the lane, so the worker's completion can enter
    // it, wake this reset and schedule nothing behind it. The loop cannot
    // miss that wake: the completion enters the lane only after the sleep
    // has released it.
    while !flushes.quiesce() { lane.sleep() }
    return true
  }

  func beginFlush() -> Bool { flushes.begin() }

  func finishFlush() -> PmemFlushCompletion? { flushes.finish() }

  // A snapshot's copy of the memory (§24.4, VM-069). Capture and revert
  // are called with the machine stopped or before it first runs: the guest
  // is not writing the shared pages during either one.

  private static let chunk = 1 << 20

  private func readBacking(offset: UInt64, count: Int) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: count)
    let whole = bytes.withUnsafeMutableBytes { raw in
      var done = 0
      while done < raw.count {
        let got = pread(
          descriptor, raw.baseAddress! + done, raw.count - done, off_t(offset) + off_t(done))
        if got < 0 && errno == EINTR { continue }
        guard got > 0 else { return false }
        done += got
      }
      return true
    }
    return whole ? bytes : nil
  }

  private func writeBacking(offset: UInt64, bytes: [UInt8]) -> Bool {
    bytes.withUnsafeBytes { raw in
      var done = 0
      while done < raw.count {
        let written = pwrite(
          descriptor, raw.baseAddress! + done, raw.count - done, off_t(offset) + off_t(done))
        if written < 0 && errno == EINTR { continue }
        guard written > 0 else { return false }
        done += written
      }
      return true
    }
  }

  private func writeZeroes(offset: UInt64, count: UInt64) -> Bool {
    var position = offset
    while position < offset + count {
      let length = Int(min(UInt64(Self.chunk), offset + count - position))
      guard writeBacking(offset: position, bytes: [UInt8](repeating: 0, count: length))
      else { return false }
      position += UInt64(length)
    }
    return true
  }

  /// Zero one data extent, by the file system where it can and by writing
  /// zeroes where it cannot.
  private func zeroData(offset: UInt64, count: UInt64) -> Bool {
    var zeroed = false
    while true {
      if punchHole(descriptor, 0x11, off_t(offset), off_t(count)) == 0 {
        zeroed = true
        break
      }
      if errno != EINTR { break }
    }
    return zeroed || writeZeroes(offset: offset, count: count)
  }

  /// Make a range of the backing read as zero while leaving every page of
  /// the file safe for the shared memory mapping to touch. Only its data
  /// extents are zeroed: holes already read as the zeroes the range needs,
  /// so reverting a sparse memory never costs the backing's whole size.
  private func zeroBacking(offset: UInt64, count: UInt64) -> Bool {
    guard count != 0 else { return true }
    let end = offset + count
    var position = offset
    while position < end {
      let data = lseek(descriptor, off_t(position), 3)  // SEEK_DATA
      if data < 0 {
        if errno == ENXIO { return true }
        // A file system that cannot say what is data gets the conservative
        // answer: all of the rest may have to be made zero.
        return zeroData(offset: position, count: end - position)
      }
      let start = UInt64(data)
      if start >= end { return true }
      let hole = lseek(descriptor, data, 4)  // SEEK_HOLE
      let dataEnd = hole > data ? min(end, UInt64(hole)) : end
      guard zeroData(offset: start, count: dataEnd - start) else { return false }
      position = dataEnd
    }
    return true
  }

  /// Put what the memory holds into `volume` as the new file `name`: the
  /// file system's clone where it has one, and otherwise a copy of the
  /// backing's data, its holes left holes.
  func capture(into volume: any TvmmSnapshotVolume, as name: String) -> Bool {
    let length = persistentMemory.length
    if let directory = volume as? LinuxSnapshotDirectory,
      directory.clone(descriptor: descriptor, as: name)
    {
      return volume.size(name) == length
    }
    guard volume.create(name), volume.resize(name, bytes: length) else { return false }
    var position: UInt64 = 0
    while position < length {
      var end = length
      let data = lseek(descriptor, off_t(position), 3)  // SEEK_DATA
      if data >= 0 {
        position = UInt64(data)
        let hole = lseek(descriptor, data, 4)  // SEEK_HOLE
        if hole > data { end = min(length, UInt64(hole)) }
      } else if errno == ENXIO {
        break
      }
      while position < end {
        let count = Int(min(UInt64(Self.chunk), end - position))
        guard let bytes = readBacking(offset: position, count: count) else { return false }
        if bytes.contains(where: { $0 != 0 }) {
          guard volume.write(name, offset: position, bytes) else { return false }
        }
        position += UInt64(count)
      }
    }
    return true
  }

  /// Make the memory hold what `volume`'s file `name` holds, which is a
  /// capture of a memory of this size. False for any other file, with the
  /// memory untouched, and when the memory cannot be written, with its
  /// content then undefined.
  func revert(from volume: any TvmmSnapshotVolume, name: String) -> Bool {
    let length = persistentMemory.length
    guard volume.size(name) == length else { return false }
    if let directory = volume as? LinuxSnapshotDirectory,
      directory.clone(name, onto: descriptor)
    {
      return true
    }
    let directory = volume as? LinuxSnapshotDirectory
    var position: UInt64 = 0
    while position < length {
      var end = length
      if let directory {
        guard let run = directory.data(in: name, from: position) else {
          return zeroBacking(offset: position, count: length - position)
        }
        if run.start > position {
          guard zeroBacking(offset: position, count: run.start - position) else { return false }
          position = run.start
        }
        end = min(length, run.end)
      }
      while position < end {
        let count = Int(min(UInt64(Self.chunk), end - position))
        guard let bytes = volume.read(name, offset: position, count: count) else { return false }
        if bytes.contains(where: { $0 != 0 }) {
          guard writeBacking(offset: position, bytes: bytes) else { return false }
        } else {
          guard zeroBacking(offset: position, count: UInt64(count)) else { return false }
        }
        position += UInt64(count)
      }
    }
    return true
  }

  func schedule() {
    lane.later { [weak self] in _ = self?.device?.resume() }
  }
}

@_silgen_name("ppoll")
private func hostPPoll(
  _ descriptors: UnsafeMutablePointer<pollfd>?, _ count: UInt,
  _ timeout: UnsafePointer<timespec>?, _ mask: UnsafeRawPointer?
) -> Int32

/// The host alarm generation behind the precise-time clock. One worker owns
/// the timing of every clock: arming only replaces shared worker state and
/// pokes a pipe, while the worker re-reads the hosting clock and sleeps with
/// `ppoll` until the nearest deadline. A callback carries the generation it
/// was armed with; the device lane decides whether that generation is still
/// current, so replacement never has to wait for a sleeping worker.
final class PrecisionClockAlarmWorker: @unchecked Sendable {
  struct Alarm: Equatable {
    let kind: VirtioRTCClockKind
    let time: UInt64
    let generation: UInt64
  }

  private var mutex = pthread_mutex_t()
  private var alarms: [UInt16: Alarm] = [:]
  private var stopping = false
  private let wakeRead: Int32
  private let wakeWrite: Int32
  private let expired: (UInt16, UInt64, Alarm) -> Void
  private let reading: (VirtioRTCClockKind) -> UInt64?
  private var thread: HostThread?

  convenience init?(expired: @escaping (UInt16, UInt64, Alarm) -> Void) {
    self.init(reading: nil, expired: expired)
  }

  init?(
    reading customReading: ((VirtioRTCClockKind) -> UInt64?)?,
    expired: @escaping (UInt16, UInt64, Alarm) -> Void
  ) {
    var descriptors = [Int32](repeating: 0, count: 2)
    guard pipe(&descriptors) == 0 else { return nil }
    wakeRead = descriptors[0]
    wakeWrite = descriptors[1]
    self.expired = expired
    reading = customReading ?? Self.hostReading
    pthread_mutex_init(&mutex, nil)
    let readFlags = fcntl(wakeRead, F_GETFL)
    let writeFlags = fcntl(wakeWrite, F_GETFL)
    guard readFlags >= 0, writeFlags >= 0,
      fcntl(wakeRead, F_SETFD, FD_CLOEXEC) == 0,
      fcntl(wakeWrite, F_SETFD, FD_CLOEXEC) == 0,
      fcntl(wakeRead, F_SETFL, readFlags | O_NONBLOCK) == 0,
      fcntl(wakeWrite, F_SETFL, writeFlags | O_NONBLOCK) == 0,
      start()
    else {
      close(wakeRead)
      close(wakeWrite)
      pthread_mutex_destroy(&mutex)
      return nil
    }
  }

  deinit {
    stop()
    close(wakeRead)
    close(wakeWrite)
    pthread_mutex_destroy(&mutex)
  }

  private func start() -> Bool {
    guard let made = HostThread({ [unowned self] in self.run() }) else { return false }
    thread = made
    return true
  }

  private func wake() {
    var byte: UInt8 = 1
    _ = withUnsafePointer(to: &byte) { write(wakeWrite, $0, 1) }
  }

  func arm(clockID: UInt16, alarm: Alarm) {
    pthread_mutex_lock(&mutex)
    alarms[clockID] = alarm
    pthread_mutex_unlock(&mutex)
    wake()
  }

  func cancel(clockID: UInt16) {
    pthread_mutex_lock(&mutex)
    alarms.removeValue(forKey: clockID)
    pthread_mutex_unlock(&mutex)
    wake()
  }

  func cancelAll() {
    pthread_mutex_lock(&mutex)
    alarms.removeAll()
    pthread_mutex_unlock(&mutex)
    wake()
  }

  func stop() {
    pthread_mutex_lock(&mutex)
    let alreadyStopped = stopping
    stopping = true
    pthread_mutex_unlock(&mutex)
    guard !alreadyStopped else { return }
    wake()
    thread?.join()
    thread = nil
  }

  fileprivate static func hostReading(_ clock: VirtioRTCClockKind) -> UInt64? {
    let source: clockid_t
    switch clock {
    case .utc: source = CLOCK_REALTIME
    case .monotonic: source = CLOCK_MONOTONIC
    }
    var time = timespec()
    guard clock_gettime(source, &time) == 0, time.tv_sec >= 0,
      time.tv_nsec >= 0, time.tv_nsec < 1_000_000_000
    else { return nil }
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func takeExpired(_ alarm: Alarm, clockID: UInt16) {
    pthread_mutex_lock(&mutex)
    if alarms[clockID] == alarm { alarms.removeValue(forKey: clockID) }
    pthread_mutex_unlock(&mutex)
  }

  private func drainWakePipe() {
    var bytes = [UInt8](repeating: 0, count: 64)
    while true {
      let count = bytes.withUnsafeMutableBytes { read(wakeRead, $0.baseAddress, $0.count) }
      if count <= 0 { break }
    }
  }

  private func run() {
    var descriptor = pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0)
    while true {
      pthread_mutex_lock(&mutex)
      let stop = stopping
      let snapshot = alarms
      pthread_mutex_unlock(&mutex)
      if stop { return }

      var expiredNow: [(UInt16, Alarm)] = []
      var nearestDelay: UInt64?
      var clockFailure = false
      for (clockID, alarm) in snapshot {
        guard let now = reading(alarm.kind) else {
          clockFailure = true
          continue
        }
        if now >= alarm.time {
          expiredNow.append((clockID, alarm))
        } else {
          let delay = alarm.time - now
          nearestDelay = min(nearestDelay ?? delay, delay)
        }
      }

      if !expiredNow.isEmpty {
        for (clockID, alarm) in expiredNow {
          // Removal is internal worker bookkeeping only. The lane generation
          // remains the authority, so a replacement made while the callback
          // waits for the lane cannot be fired by this older expiration.
          takeExpired(alarm, clockID: clockID)
          expired(clockID, alarm.generation, alarm)
        }
        continue
      }

      descriptor.revents = 0
      let ready: Int32
      if clockFailure {
        var retry = timespec(tv_sec: 1, tv_nsec: 0)
        ready = hostPPoll(&descriptor, 1, &retry, nil)
      } else if let delay = nearestDelay {
        // A far deadline is reevaluated at least hourly; the pipe still wakes
        // the worker immediately for replacement or teardown. Clamping keeps
        // the conversion into the host timespec representation bounded.
        let bounded = min(delay, 3_600_000_000_000)
        var timeout = timespec(
          tv_sec: Int(bounded / 1_000_000_000), tv_nsec: Int(bounded % 1_000_000_000))
        ready = hostPPoll(&descriptor, 1, &timeout, nil)
      } else {
        ready = hostPPoll(&descriptor, 1, nil, nil)
      }
      if ready > 0, descriptor.revents & Int16(POLLIN) != 0 { drainWakePipe() }
    }
  }
}

/// The machine's precise-time clock (§24.3 "PTP clock"): UTC read from the
/// hosting kernel and monotonic time read from the machine's exact counter
/// clock where the host has one, with alarms generated by its worker against
/// the same clock readings the device returns. A cross-timestamp uses the
/// host kernel's simultaneous time sample; its counter half is that sample's
/// host counter translated to the guest's first-vCPU counter by the gate.
final class PrecisionClock: DeviceHost, VirtioRTCHost, @unchecked Sendable {
  var device: VirtioRTC?
  private var alarms: PrecisionClockAlarmWorker?
  private let machineClock: (() -> TvmmHostTimeSample?)?
  private let counterClock: (() -> TvmmHostClockSample?)?

  init(
    memory: GuestRam, lane: Lane, deliver: @escaping (UInt64, UInt32) -> Bool,
    machineClock: (() -> TvmmHostTimeSample?)? = nil,
    counterClock: (() -> TvmmHostClockSample?)? = nil
  ) {
    self.machineClock = machineClock
    self.counterClock = counterClock
    super.init(memory: memory, lane: lane, deliver: deliver)
  }
  /// Lane-owned generation state. `next` never moves backwards across reset,
  /// while `current` is the only generation a worker callback may fire.
  private var nextGeneration: [UInt16: UInt64] = [:]
  private var currentGeneration: [UInt16: UInt64] = [:]
  /// The counter half is monotonic even while its host-to-guest translation
  /// carries bounded sampling noise. A virtio device reset does not reset
  /// the machine's hardware counter, so this ordering state survives one.
  private var lastCounterCycles: UInt64?

  private func generation(for clockID: UInt16) -> UInt64? {
    let last = nextGeneration[clockID] ?? 0
    guard last != UInt64.max else { return nil }
    let generation = last + 1
    nextGeneration[clockID] = generation
    currentGeneration[clockID] = generation
    return generation
  }

  private func invalidate(clockID: UInt16) {
    currentGeneration[clockID] = 0
  }

  func reset() -> Bool {
    for clockID in Array(currentGeneration.keys) { invalidate(clockID: clockID) }
    alarms?.cancelAll()
    return true
  }

  private func makeAlarms() -> PrecisionClockAlarmWorker? {
    if let alarms { return alarms }
    let worker = PrecisionClockAlarmWorker(
      reading: { [weak self] kind in
        guard let self else { return nil }
        if kind == .monotonic, let machineClock = self.machineClock {
          return machineClock()?.monotonic
        }
        return PrecisionClockAlarmWorker.hostReading(kind)
      }) { [weak self] clockID, generation, alarm in
      guard let self else { return }
      self.lane.serialized {
        guard self.currentGeneration[clockID] == generation else { return }
        guard let device = self.device else {
          self.invalidate(clockID: clockID)
          return
        }
        if device.alarmFired(clockID: clockID) {
          // Virtio alarms are one expiration, not a repeating timer. The
          // guest-visible enabled bit remains what it was; only the host
          // generation is consumed.
          self.invalidate(clockID: clockID)
        } else if self.currentGeneration[clockID] == generation {
          // UTC can be stepped backwards between the worker's observation
          // and the lane's validation. Rearming the same generation preserves
          // exactly-once expiry without giving a stale replacement life.
          self.alarms?.arm(clockID: clockID, alarm: alarm)
        }
        self.lane.wakeAll()
      }
    }
    guard let worker else { return nil }
    alarms = worker
    return worker
  }

  func stopAlarms() {
    alarms?.stop()
  }

  func clockReading(clockID: UInt16, clock: VirtioRTCClock) -> UInt64? {
    // Once monotonic time is composed over the machine's counter clock every
    // reading of it is that clock's. Falling back after a failed sample would
    // change the clock's epoch underneath the guest.
    if clock.kind == .monotonic, let machineClock { return machineClock()?.monotonic }
    let source: clockid_t
    switch clock.kind {
    case .utc: source = CLOCK_REALTIME
    case .monotonic: source = CLOCK_MONOTONIC
    }
    var time = timespec()
    guard clock_gettime(source, &time) == 0, time.tv_sec >= 0,
      time.tv_nsec >= 0, time.tv_nsec < 1_000_000_000
    else { return nil }
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  func crossTimestamp(
    clockID: UInt16, clock: VirtioRTCClock, counter: VirtioRTCCounter
  ) -> VirtioRTCCrossTimestamp? {
    guard counter == .x86Tsc, let counterClock, let sample = counterClock() else { return nil }
    let reading: UInt64
    switch clock.kind {
    case .monotonic:
      reading = sample.monotonic
    case .utc:
      guard let realtime = sample.realtime else { return nil }
      reading = realtime
    }
    // The gate's translation bracket is approximate by a few host counter
    // cycles. Clamping estimation noise keeps the architectural counter
    // sequence nondecreasing in request order without inventing a different
    // clock/counter pair.
    let cycles = max(lastCounterCycles ?? 0, sample.counterCycles)
    lastCounterCycles = cycles
    return VirtioRTCCrossTimestamp(clockReading: reading, counterCycles: cycles)
  }

  func setAlarm(
    clockID: UInt16, clock: VirtioRTCClock, time: UInt64, enabled: Bool
  ) -> VirtioRTCAlarmHostAnswer {
    guard enabled else {
      alarms?.cancel(clockID: clockID)
      invalidate(clockID: clockID)
      return .disabled
    }
    guard clock.alarm, let now = clockReading(clockID: clockID, clock: clock) else {
      return .failure
    }
    if time <= now {
      alarms?.cancel(clockID: clockID)
      invalidate(clockID: clockID)
      return .expired
    }
    // Worker or generation exhaustion is definite pre-commit failure: the
    // previous host alarm, if any, remains exactly as it was.
    guard let worker = makeAlarms(), let generation = generation(for: clockID) else {
      return .failure
    }
    worker.arm(
      clockID: clockID,
      alarm: PrecisionClockAlarmWorker.Alarm(kind: clock.kind, time: time, generation: generation))
    return .armed
  }

  func schedule(queue: Int, waiting: Bool) {
    lane.later { [weak self] in _ = self?.device?.resume(queue: queue) }
  }
}

/// The console port: guest output goes to one descriptor, and a thread
/// feeds guest input from another.
final class ConsolePort: DeviceHost, ConsoleHost, @unchecked Sendable {
  private let output: Int32
  private var input: [UInt8] = []
  private var inputStart = 0
  /// Input held for a guest that is not reading; the reader thread waits
  /// when it is full.
  private static let inputLimit = 1 << 16
  var device: VirtioConsole?
  private var reader: HostThread?
  private var stopPipe: (read: Int32, write: Int32) = (-1, -1)

  init(
    memory: GuestRam, lane: Lane, output: Int32,
    deliver: @escaping (UInt64, UInt32) -> Bool
  ) {
    self.output = output
    super.init(memory: memory, lane: lane, deliver: deliver)
  }

  func reset() -> Bool { true }

  func receive(_ capacity: Int) -> [UInt8] {
    let count = min(capacity, input.count - inputStart)
    guard count > 0 else { return [] }
    let wasFull = input.count - inputStart >= Self.inputLimit
    let bytes = Array(input[inputStart..<inputStart + count])
    inputStart += count
    if inputStart == input.count {
      input.removeAll(keepingCapacity: true)
      inputStart = 0
    }
    if wasFull { lane.wakeAll() }
    return bytes
  }

  /// Emergency output is the same host console descriptor. Unlike a batch of
  /// virtqueue output its one byte either reaches that descriptor or the
  /// configuration write is refused; a closed reader must not be reported as
  /// output the guest's emergency path produced.
  func emergencyWrite(_ byte: UInt8) -> Bool {
    var byte = byte
    while true {
      let result = write(output, &byte, 1)
      if result == 1 { return true }
      if result < 0, errno == EINTR { continue }
      if result < 0, errno == EAGAIN {
        var wait = pollfd(fd: output, events: Int16(POLLOUT), revents: 0)
        poll(&wait, 1, -1)
        continue
      }
      return false
    }
  }

  /// The guest's output is written whole: a console that dropped or
  /// reordered bytes under backpressure would be worse than one that waits.
  func transmit(_ bytes: [UInt8]) -> Bool {
    var sent = 0
    while sent < bytes.count {
      let result = bytes.withUnsafeBytes { write(output, $0.baseAddress! + sent, bytes.count - sent) }
      if result > 0 {
        sent += result
      } else if errno == EAGAIN {
        var wait = pollfd(fd: output, events: Int16(POLLOUT), revents: 0)
        poll(&wait, 1, -1)
      } else if errno != EINTR {
        break  // the reader of the console is gone; the guest runs on
      }
    }
    return true
  }

  func schedule(queue: Int, waitingForPort: Bool) {
    // Waiting for input: the reader thread resumes the queue when bytes
    // arrive. Output never waits.
    guard !waitingForPort else { return }
    lane.later { [self] in _ = device?.resume(queue: queue) }
  }

  /// Start feeding the guest from `descriptor` until it ends or `stop`.
  func read(from descriptor: Int32) -> Bool {
    var ends: [Int32] = [-1, -1]
    guard pipe(&ends) == 0 else { return false }
    stopPipe = (ends[0], ends[1])
    let stop = ends[0]
    reader = HostThread { [self] in
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        var waits = [
          pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0),
          pollfd(fd: stop, events: Int16(POLLIN), revents: 0),
        ]
        let ready = poll(&waits, 2, -1)
        if ready < 0, errno == EINTR { continue }
        guard ready > 0, waits[1].revents == 0 else { return }
        let count = Glibc.read(descriptor, &buffer, buffer.count)
        if count < 0, errno == EINTR || errno == EAGAIN { continue }
        guard count > 0 else { return }
        let stopped: Bool = lane.serialized {
          while input.count - inputStart >= Self.inputLimit, !stopping { lane.sleep() }
          guard !stopping else { return true }
          input.append(contentsOf: buffer[..<count])
          _ = device?.resume(queue: 0)
          return false
        }
        if stopped { return }
      }
    }
    return reader != nil
  }

  private var stopping = false

  /// End the reader thread. Outside the lane.
  func stop() {
    lane.serialized {
      stopping = true
      lane.wakeAll()
    }
    if stopPipe.write >= 0 {
      var byte: UInt8 = 0
      _ = write(stopPipe.write, &byte, 1)
      reader?.join()
      close(stopPipe.read)
      close(stopPipe.write)
      stopPipe = (-1, -1)
    }
    device = nil
  }
}

/// `fallocate(2)`, which Glibc's module does not declare.
@_silgen_name("fallocate")
private func punchHole(_ descriptor: Int32, _ mode: Int32, _ offset: off_t, _ length: off_t) -> Int32

/// One disk image file behind a virtio-blk device. Requests complete
/// inside the call: the page cache is the only queue.
final class DiskImage: DeviceHost, BlockHost {
  private let descriptor: Int32
  /// The image's size when it was opened; the device's capacity is of it.
  private let length: UInt64
  let features: BlockFeatures
  var device: VirtioBlock?

  /// Nil unless `path` opens as a regular file or block device of whole
  /// sectors.
  init?(
    path: String, memory: GuestRam, lane: Lane, deliver: @escaping (UInt64, UInt32) -> Bool
  ) {
    var readOnly = false
    var fd = open(path, O_RDWR | O_CLOEXEC)
    if fd < 0, errno == EACCES || errno == EROFS {
      fd = open(path, O_RDONLY | O_CLOEXEC)
      readOnly = true
    }
    guard fd >= 0 else { return nil }
    let length = lseek(fd, 0, SEEK_END)
    // The device has 4 KiB blocks; a partial last block is not offered.
    guard length >= 4096 else {
      close(fd)
      return nil
    }
    descriptor = fd
    self.length = UInt64(length)
    // An image the guest can write, in a regular file, gives up and zeroes
    // ranges (VM-051): the file system does both without the bytes passing
    // through here, or `applyBlockRanges` does what it can without it.
    var status = stat()
    let ranged = !readOnly && fstat(fd, &status) == 0 && status.st_mode & S_IFMT == S_IFREG
    features = BlockFeatures(
      capacity: UInt64(length) / 4096 * 8, readOnly: readOnly, flush: true, discard: ranged,
      zero: ranged, maxRanges: ranged ? Self.rangeLimit : 0,
      maxSectors: ranged ? Self.rangeSectorLimit : 0, unmapZeroes: ranged)
    super.init(memory: memory, lane: lane, deliver: deliver)
  }
  deinit { close(descriptor) }

  /// An independently descriptor-owning migration view of one writable
  /// disk backing. Read-only disks are machine-creation inputs rather than
  /// machine-owned mutable storage and are deliberately absent from the
  /// migration storage plan, exactly as they are absent from snapshots.
  func migrationStorageObject(index: Int) -> HostMigrationStorageObject? {
    guard !features.readOnly, index >= 0, index < 64,
      let object = MigrationStorageObject(
        kind: .disk, index: UInt32(index), byteCount: length)
    else { return nil }
    return HostMigrationStorageObject.borrowing(object: object, descriptor: descriptor)
  }

  func reset() -> Bool { true }

  func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>) {
    _ = memory.write(address, contents)
  }

  func readBlocks(offset: UInt64, length: UInt64) -> BlockReadAnswer {
    guard length <= UInt64(Int32.max), offset <= UInt64(Int64.max) - length else { return .failed }
    var bytes = [UInt8](repeating: 0, count: Int(length))
    var done = 0
    while done < bytes.count {
      let result = bytes.withUnsafeMutableBytes {
        pread(descriptor, $0.baseAddress! + done, $0.count - done, off_t(offset) + off_t(done))
      }
      if result > 0 {
        done += result
      } else if result == 0 || errno != EINTR {
        return .failed
      }
    }
    return .data(bytes)
  }

  func writeBlocks(offset: UInt64, bytes: [UInt8]) -> BlockIoAnswer {
    guard offset <= UInt64(Int64.max) - UInt64(bytes.count) else { return .failed }
    var done = 0
    while done < bytes.count {
      let result = bytes.withUnsafeBytes {
        pwrite(descriptor, $0.baseAddress! + done, $0.count - done, off_t(offset) + off_t(done))
      }
      if result > 0 {
        done += result
      } else if result == 0 || errno != EINTR {
        return .failed
      }
    }
    return .completed
  }

  func flushBlocks() -> BlockIoAnswer { fdatasync(descriptor) == 0 ? .completed : .failed }

  /// The most ranges one discard or write-zeroes request may name, and
  /// the most sectors one range may hold: a request the file system cannot
  /// serve by itself is at most this much written here.
  static let rangeLimit: UInt64 = 64
  static let rangeSectorLimit: UInt64 = 1 << 16

  /// Discard gives the ranges' storage back to the host's file system, and
  /// is done with when the file system cannot: what a discarded range then
  /// reads as is the device's to choose. Write-zeroes makes the ranges read
  /// as zero whatever the file system can do, giving their storage back
  /// when the guest allows it.
  func applyBlockRanges(operation: BlockOperation, ranges: [BlockRange]) -> BlockIoAnswer {
    guard features.discard, operation == .discard || operation == .writeZeroes else {
      return .failed
    }
    for range in ranges {
      guard range.offset <= length, range.length <= length - range.offset else { return .failed }
    }
    for range in ranges where range.length != 0 {
      if operation == .discard {
        while punchHole(descriptor, 0x03, off_t(range.offset), off_t(range.length)) != 0 {
          if errno == EINTR { continue }
          guard errno == EOPNOTSUPP else { return .failed }
          break
        }
      } else if range.unmap {
        guard zero(offset: range.offset, count: range.length) else { return .failed }
      } else {
        guard zeroKeepingStorage(offset: range.offset, count: range.length) else { return .failed }
      }
    }
    return .completed
  }

  /// Make a range read as zero and stay allocated: the file system's zero
  /// range where it has one, and written zeroes where it has not.
  private func zeroKeepingStorage(offset: UInt64, count: UInt64) -> Bool {
    // FALLOC_FL_ZERO_RANGE, keeping the size.
    if punchHole(descriptor, 0x11, off_t(offset), off_t(count)) == 0 { return true }
    return writeZeroes(offset: offset, count: count)
  }

  private func writeZeroes(offset: UInt64, count: UInt64) -> Bool {
    var position = offset
    while position < offset + count {
      let chunk = Int(min(UInt64(Self.chunk), offset + count - position))
      guard case .completed = writeBlocks(
        offset: position, bytes: [UInt8](repeating: 0, count: chunk))
      else { return false }
      position += UInt64(chunk)
    }
    return true
  }

  func schedule(queue: Int, waiting: Bool) {
    lane.later { [self] in _ = device?.resume(queue: queue) }
  }
  // A snapshot's copy of the image (§24.4, VM-047). Both are called with
  // the machine stopped or not yet run: no request is in flight.

  private static let chunk = 1 << 20

  /// Put what the image holds into `volume` as the new file `name`: the
  /// file system's clone where it has one, and otherwise a copy of the
  /// image's data, its holes left holes.
  func capture(into volume: any TvmmSnapshotVolume, as name: String) -> Bool {
    if let directory = volume as? LinuxSnapshotDirectory,
      directory.clone(descriptor: descriptor, as: name)
    {
      return volume.size(name) == length
    }
    guard volume.create(name), volume.resize(name, bytes: length) else { return false }
    var position: UInt64 = 0
    while position < length {
      // The next run of data; a file that cannot say is all data.
      var end = length
      let data = lseek(descriptor, off_t(position), 3)  // SEEK_DATA
      if data >= 0 {
        position = UInt64(data)
        let hole = lseek(descriptor, data, 4)  // SEEK_HOLE
        if hole > data { end = min(length, UInt64(hole)) }
      } else if errno == ENXIO {
        break
      }
      while position < end {
        let count = Int(min(UInt64(Self.chunk), end - position))
        guard case .data(let bytes) = readBlocks(offset: position, length: UInt64(count)) else {
          return false
        }
        if bytes.contains(where: { $0 != 0 }) {
          guard volume.write(name, offset: position, bytes) else { return false }
        }
        position += UInt64(count)
      }
    }
    return true
  }

  /// Make the image hold what `volume`'s file `name` holds, which is a
  /// capture of an image of this size. False for any other file, with the
  /// image untouched, and when the image cannot be written, with its
  /// content then undefined.
  func revert(from volume: any TvmmSnapshotVolume, name: String) -> Bool {
    guard !features.readOnly, volume.size(name) == length else { return false }
    if let directory = volume as? LinuxSnapshotDirectory,
      directory.clone(name, onto: descriptor)
    {
      return true
    }
    let directory = volume as? LinuxSnapshotDirectory
    var position: UInt64 = 0
    while position < length {
      // Where the volume can say which of the file is data, only that is
      // read: what lies between is zero.
      var end = length
      if let directory {
        guard let run = directory.data(in: name, from: position) else {
          return zero(offset: position, count: length - position)
        }
        if run.start > position {
          guard zero(offset: position, count: run.start - position) else { return false }
          position = run.start
        }
        end = min(length, run.end)
      }
      while position < end {
        let count = Int(min(UInt64(Self.chunk), end - position))
        guard let bytes = volume.read(name, offset: position, count: count) else { return false }
        if bytes.contains(where: { $0 != 0 }) {
          guard case .completed = writeBlocks(offset: position, bytes: bytes) else { return false }
        } else {
          guard zero(offset: position, count: UInt64(count)) else { return false }
        }
        position += UInt64(count)
      }
    }
    return true
  }

  /// Make a range of the image read as zero: a hole where the image can
  /// have holes, and written zeroes where it cannot.
  private func zero(offset: UInt64, count: UInt64) -> Bool {
    // Punch a hole, keeping the size.
    if punchHole(descriptor, 0x03, off_t(offset), off_t(count)) == 0 { return true }
    return writeZeroes(offset: offset, count: count)
  }
}
#endif

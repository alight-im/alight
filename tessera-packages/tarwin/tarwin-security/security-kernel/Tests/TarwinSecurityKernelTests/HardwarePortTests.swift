import Foundation
import TarwinSecurity
import XCTest

@testable import TarwinSecurityKernel

/// Translation hardware modelled on the host's own: the protected run is a
/// file mapped read-only, a CPU's alias address is a page of reserved
/// address space, and publishing an alias maps the file page its entry
/// names there, writable, as a page-table walk would. A thread runs for a
/// CPU inside `run(cpu:)`.
final class HostTranslation: ProtectedAliasHardware, ProtectionKeyHardware, @unchecked Sendable {
  static let pageBytes = Int(getpagesize())
  static let present: UInt64 = 1

  let cpuCount: Int
  let pageCount: Int
  let file: Int32
  /// The run's read-only mapping.
  let run: UnsafeMutableRawPointer
  /// `cpuCount` pages of address space with nothing mapped.
  let aliases: UnsafeMutableRawPointer
  let entries: UnsafeMutablePointer<UInt64>
  private let masks: UnsafeMutablePointer<Int>
  private static let key: pthread_key_t = {
    var key = pthread_key_t()
    pthread_key_create(&key, nil)
    return key
  }()

  var publishFails = false
  var withdrawFails = false
  var keyFails = false
  private var keyCostsNothing = false
  private(set) var published = 0
  private(set) var withdrawn = 0

  init(cpuCount: Int, pageCount: Int) throws {
    self.cpuCount = cpuCount
    self.pageCount = pageCount
    var template = Array("/tmp/tarwin-protected-XXXXXX".utf8CString)
    file = mkstemp(&template)
    guard file >= 0 else { throw XCTSkip("no temporary file") }
    unlink(template)
    let bytes = pageCount * Self.pageBytes
    guard ftruncate(file, off_t(bytes)) == 0,
      let run = mmap(nil, bytes, PROT_READ, MAP_SHARED, file, 0), run != MAP_FAILED,
      let aliases = mmap(
        nil, cpuCount * Self.pageBytes, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0),
      aliases != MAP_FAILED
    else { throw XCTSkip("no mapping") }
    self.run = run
    self.aliases = aliases
    entries = .allocate(capacity: cpuCount)
    entries.initialize(repeating: 0, count: cpuCount)
    masks = .allocate(capacity: cpuCount)
    masks.initialize(repeating: 0, count: cpuCount)
  }

  deinit {
    munmap(run, pageCount * Self.pageBytes)
    munmap(aliases, cpuCount * Self.pageBytes)
    close(file)
    entries.deallocate()
    masks.deallocate()
  }

  func run<R>(cpu: Int, _ body: () throws -> R) rethrows -> R {
    let before = pthread_getspecific(Self.key)
    pthread_setspecific(Self.key, UnsafeRawPointer(bitPattern: cpu + 1))
    defer { pthread_setspecific(Self.key, before) }
    return try body()
  }

  func currentCPU() -> Int? {
    guard let value = pthread_getspecific(Self.key) else { return nil }
    return Int(bitPattern: value) - 1
  }

  var interruptsMasked: Bool { currentCPU().map { masks[$0] > 0 } ?? false }

  func maskInterrupts() -> Int {
    guard let cpu = currentCPU() else { return 0 }
    let before = masks[cpu]
    masks[cpu] = before + 1
    return before
  }

  func restoreInterrupts(_ state: Int) {
    guard let cpu = currentCPU() else { return }
    masks[cpu] = state
  }

  func spinPause() { sched_yield() }

  func aliasAddress(cpu: Int) -> UInt { UInt(bitPattern: aliases) + UInt(cpu * Self.pageBytes) }

  func writableLeaf(physical: UInt64) -> UInt64 { physical | Self.present }

  private func entry(translating address: UInt) -> UnsafeMutablePointer<UInt64>? {
    let offset = Int(address) - Int(bitPattern: aliases)
    guard offset >= 0, offset % Self.pageBytes == 0, offset / Self.pageBytes < cpuCount else {
      return nil
    }
    return entries + offset / Self.pageBytes
  }

  /// The walk: the address translates to what its entry names.
  func aliasPublished(address: UInt) -> Bool {
    guard !publishFails, interruptsMasked, let entry = entry(translating: address),
      entry.pointee & Self.present != 0
    else { return false }
    let frame = off_t(entry.pointee & ~Self.present)
    published += 1
    return mmap(
      UnsafeMutableRawPointer(bitPattern: address), Self.pageBytes, PROT_READ | PROT_WRITE,
      MAP_SHARED | MAP_FIXED, file, frame) != MAP_FAILED
  }

  func aliasWithdrawn(address: UInt) -> Bool {
    guard !withdrawFails, let entry = entry(translating: address), entry.pointee == 0 else {
      return false
    }
    withdrawn += 1
    return mmap(
      UnsafeMutableRawPointer(bitPattern: address), Self.pageBytes, PROT_NONE,
      MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0) != MAP_FAILED
  }

  // The key: the host has one set of permissions for all its threads, so
  // the keyed tests run one CPU at a time.
  func openWrites() -> Bool {
    guard !keyFails, interruptsMasked else { return false }
    if keyCostsNothing { return true }
    return mprotect(run, pageCount * Self.pageBytes, PROT_READ | PROT_WRITE) == 0
  }

  func closeWrites() -> Bool {
    guard !keyFails else { return false }
    if keyCostsNothing { return true }
    return mprotect(run, pageCount * Self.pageBytes, PROT_READ) == 0
  }

  /// A key register write costs the same whatever it guards; this host's
  /// change of a mapping's permissions does not. The benchmark of the keyed
  /// port leaves the run writable and measures the port alone.
  func keyIsFree() {
    keyCostsNothing = mprotect(run, pageCount * Self.pageBytes, PROT_READ | PROT_WRITE) == 0
  }

  /// Whether the kernel of this host lets a write reach `address`.
  func writable(_ address: UInt) -> Bool {
    let zero = open("/dev/zero", O_RDONLY)
    defer { close(zero) }
    guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return false }
    let before = pointer.load(as: UInt8.self)
    guard read(zero, pointer, 1) == 1 else { return false }
    pointer.storeBytes(of: before, as: UInt8.self)
    return true
  }

  /// Whether anything is mapped for reading at `address`.
  func readable(_ address: UInt) -> Bool {
    var pipes: [Int32] = [0, 0]
    guard pipe(&pipes) == 0 else { return false }
    defer {
      close(pipes[0])
      close(pipes[1])
    }
    return write(pipes[1], UnsafeRawPointer(bitPattern: address), 1) == 1
  }
}

/// Protected data over a hardware port of the host model, with the pinned
/// kernel memory both need.
final class HardwareFixture<Port: ProtectedMemoryPort>: @unchecked Sendable {
  let hardware: HostTranslation
  let port: Port
  let data: KernelProtectedData<Port>
  private let keep: [UnsafeMutableRawPointer]

  static var pageWords: Int { HostTranslation.pageBytes / 8 }

  init(
    cpus: Int, images: Int = 4, processes: Int = 4,
    port make: (HostTranslation, Int, inout [UnsafeMutableRawPointer]) -> Port?
  ) throws {
    let layout = try XCTUnwrap(
      ProtectedDataLayout(
        imageCapacity: images, processCapacity: processes, pageWordCount: Self.pageWords))
    let pages = layout.wordCount / Self.pageWords
    hardware = try HostTranslation(cpuCount: cpus, pageCount: pages)
    var keep: [UnsafeMutableRawPointer] = []
    port = try XCTUnwrap(make(hardware, pages, &keep))
    let state = UnsafeMutablePointer<ProtectedDataState>.allocate(capacity: 1)
    let imageLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: images + 1)
    let processLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: processes + 1)
    let writers = UnsafeMutableBufferPointer<GatedWriter>.allocate(capacity: cpus)
    data = try XCTUnwrap(
      KernelProtectedData(
        port: port, resources: resourceLayout, state: state, imageLinks: imageLinks,
        processLinks: processLinks, writers: writers))
    self.keep = keep
  }
}

func aliasPort(
  _ hardware: HostTranslation, _ pages: Int, _ keep: inout [UnsafeMutableRawPointer]
) -> AliasProtectedMemoryPort<HostTranslation>? {
  let frames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: pages)
  for page in 0..<pages { frames[page] = UInt64(page * HostTranslation.pageBytes) }
  let slots = UnsafeMutableBufferPointer<ProtectedAliasSlot>.allocate(capacity: hardware.cpuCount)
  for cpu in 0..<hardware.cpuCount {
    slots.initializeElement(
      at: cpu,
      to: ProtectedAliasSlot(
        entry: hardware.entries + cpu, address: hardware.aliasAddress(cpu: cpu)))
  }
  keep.append(UnsafeMutableRawPointer(frames.baseAddress!))
  keep.append(UnsafeMutableRawPointer(slots.baseAddress!))
  return AliasProtectedMemoryPort(
    hardware: hardware, words: UnsafePointer(hardware.run.assumingMemoryBound(to: UInt64.self)),
    pageWordCount: HostTranslation.pageBytes / 8, frames: UnsafeBufferPointer(frames),
    slots: slots)
}

func keyedPort(
  _ hardware: HostTranslation, _ pages: Int, _ keep: inout [UnsafeMutableRawPointer]
) -> KeyedProtectedMemoryPort<HostTranslation>? {
  let open = UnsafeMutableBufferPointer<Int>.allocate(capacity: hardware.cpuCount)
  keep.append(UnsafeMutableRawPointer(open.baseAddress!))
  return KeyedProtectedMemoryPort(
    hardware: hardware, words: hardware.run.assumingMemoryBound(to: UInt64.self),
    pageWordCount: HostTranslation.pageBytes / 8, pageCount: pages, open: open)
}

/// One image and one process lifetime, with the reads between.
func lifetimes<Port: ProtectedMemoryPort>(
  _ data: KernelProtectedData<Port>, _ n: UInt64
) -> Bool {
  guard
    case .named(let image) = data.nameImage(
      source: .verifiedImage, identity: identity(n), canonicalByteCount: 0x4000, train: 26),
    data.markExecutable(image) == .written, data.permitsExecution(image, identity: identity(n)),
    case .installed(let slot) = data.installEntitlements(
      owner: n, signed: KernelEntitlements(mask: 0xff), jobCeiling: 0x0f),
    data.entitlements(slot: slot, owner: n).mask == 0x0f,
    data.removeEntitlements(slot: slot, owner: n) == .written,
    data.unload(image) == .written
  else { return false }
  return data.record(of: image) == nil
}

/// Section 25.2.1 over translation hardware: protected data is in pages
/// mapped read-only, and a store reaches it only through the storing CPU's
/// alias (or opened key), which is gone when the store returns.
final class HardwarePortTests: XCTestCase {
  func testStoresReachTheReadOnlyRunOnlyThroughTheAlias() throws {
    let fixture = try HardwareFixture(cpus: 2, port: aliasPort)
    let (hardware, data) = (fixture.hardware, fixture.data)
    let run = UInt(bitPattern: hardware.run)
    XCTAssertFalse(hardware.writable(run))
    hardware.run(cpu: 1) {
      XCTAssertTrue(lifetimes(data, 7))
      guard
        case .named(let image) = data.nameImage(
          source: .verifiedImage, identity: identity(8), canonicalByteCount: 0x4000, train: 26)
      else { return XCTFail("not named") }
      XCTAssertNotNil(data.record(of: image))
      XCTAssertFalse(hardware.interruptsMasked)
    }
    // What was stored is in the frames, read through the read-only mapping.
    // Backing slot zero is the permanently empty sacrificial record, so the
    // first image named occupies backing slot one: its first word — state,
    // source and train — is the first word of that record.
    XCTAssertNotEqual(fixture.port.load(CodeSigningRecord.wordCount), 0)
    XCTAssertFalse(hardware.writable(run))
    // Every alias opened was withdrawn: nothing is mapped at either CPU's
    // alias address and both entries are empty.
    XCTAssertEqual(hardware.published, hardware.withdrawn)
    XCTAssertGreaterThan(hardware.published, 0)
    for cpu in 0..<2 {
      XCTAssertEqual(hardware.entries[cpu], 0)
      XCTAssertFalse(hardware.readable(hardware.aliasAddress(cpu: cpu)))
    }
  }

  func testAnAliasMapsOnlyThePageOfTheWordItWasOpenedFor() throws {
    let fixture = try HardwareFixture(cpus: 1, port: aliasPort)
    let (hardware, port) = (fixture.hardware, fixture.port)
    let pageWords = port.pageWordCount
    XCTAssertGreaterThanOrEqual(port.wordCount, 2 * pageWords)
    hardware.run(cpu: 0) {
      // Outside the gate: no alias, nothing stored.
      XCTAssertFalse(port.store(3, 1))
      let state = port.maskInterrupts()
      XCTAssertTrue(port.openAlias(forWord: pageWords + 3))
      XCTAssertTrue(hardware.readable(hardware.aliasAddress(cpu: 0)))
      XCTAssertFalse(port.openAlias(forWord: 3), "a second alias on one CPU")
      XCTAssertFalse(port.store(3, 1), "a word of another page")
      XCTAssertFalse(port.store(port.wordCount, 1))
      XCTAssertFalse(port.store(-1, 1))
      XCTAssertTrue(port.store(pageWords + 3, 0xfeed))
      XCTAssertTrue(port.closeAlias())
      XCTAssertFalse(port.closeAlias())
      XCTAssertFalse(port.store(pageWords + 3, 2), "after the alias closed")
      port.restoreInterrupts(state)
    }
    XCTAssertEqual(port.load(pageWords + 3), 0xfeed)
    XCTAssertEqual(port.load(3), 0)
    XCTAssertEqual(port.load(port.wordCount), 0)
    XCTAssertFalse(hardware.readable(hardware.aliasAddress(cpu: 0)))
  }

  func testAThreadOnNoCPUHasNoAlias() throws {
    let fixture = try HardwareFixture(cpus: 1, port: aliasPort)
    XCTAssertFalse(fixture.port.openAlias(forWord: 0))
    XCTAssertFalse(fixture.port.store(0, 1))
    XCTAssertFalse(fixture.port.closeAlias())
    guard
      case .refused(.aliasOpenFailed) = fixture.data.nameImage(
        source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000, train: 26)
    else { return XCTFail("a thread on no CPU stored") }
    XCTAssertEqual(fixture.port.load(0), 0)
  }

  func testAnAliasThatCannotBePublishedStoresNothing() throws {
    let fixture = try HardwareFixture(cpus: 1, port: aliasPort)
    let (hardware, data) = (fixture.hardware, fixture.data)
    hardware.publishFails = true
    hardware.run(cpu: 0) {
      guard
        case .refused(.aliasOpenFailed) = data.nameImage(
          source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000, train: 26)
      else { return XCTFail("stored without an alias") }
      XCTAssertFalse(hardware.interruptsMasked)
      XCTAssertEqual(hardware.entries[0], 0)
      // The refusal left nothing behind: the next store goes through.
      hardware.publishFails = false
      XCTAssertTrue(lifetimes(data, 2))
    }
  }

  func testAnAliasPublicationFailureThatCannotBeWithdrawnEndsAllStores() throws {
    let fixture = try HardwareFixture(cpus: 2, port: aliasPort)
    let (hardware, data) = (fixture.hardware, fixture.data)
    hardware.run(cpu: 0) {
      hardware.publishFails = true
      hardware.withdrawFails = true
      guard
        case .refused(.aliasCloseFailed) = data.nameImage(
          source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000, train: 26)
      else { return XCTFail("the unsettled open was reported as retryable") }
      XCTAssertTrue(data.aliasLeftOpen)
      // Interrupts stay masked because settling the failed open could not
      // prove the writable translation gone.
      XCTAssertTrue(hardware.interruptsMasked)
      XCTAssertEqual(hardware.entries[0], 0)
      XCTAssertFalse(fixture.port.store(0, 1), "the uncertain translation is never usable")
    }
    hardware.publishFails = false
    hardware.withdrawFails = false
    hardware.run(cpu: 1) {
      XCTAssertEqual(data.createResource(kind: 1, object: 1, rights: 1), .aliasCloseFailed)
    }
  }

  func testATranslationThatCannotBeRemovedEndsAllStores() throws {
    let fixture = try HardwareFixture(cpus: 2, port: aliasPort)
    let (hardware, data) = (fixture.hardware, fixture.data)
    hardware.run(cpu: 0) {
      hardware.withdrawFails = true
      guard
        case .refused(.aliasCloseFailed) = data.nameImage(
          source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000, train: 26)
      else { return XCTFail("the close was reported as done") }
      XCTAssertTrue(data.aliasLeftOpen)
      // The CPU stays masked, and its entry no longer names the frame.
      XCTAssertTrue(hardware.interruptsMasked)
      XCTAssertEqual(hardware.entries[0], 0)
    }
    hardware.withdrawFails = false
    hardware.run(cpu: 1) {
      XCTAssertEqual(
        data.createResource(kind: 1, object: 1, rights: 1), .aliasCloseFailed)
    }
  }

  func testStoresFromSeveralCPUsUseTheirOwnAliases() throws {
    let cpus = 4
    let fixture = try HardwareFixture(cpus: cpus, images: 64, processes: 64, port: aliasPort)
    let (hardware, data) = (fixture.hardware, fixture.data)
    let failures = NSLock()
    nonisolated(unsafe) var failed = 0
    DispatchQueue.concurrentPerform(iterations: cpus) { cpu in
      hardware.run(cpu: cpu) {
        for round in 0..<200 where !lifetimes(data, UInt64(cpu * 1000 + round + 1)) {
          failures.lock()
          failed += 1
          failures.unlock()
        }
      }
    }
    XCTAssertEqual(failed, 0)
    XCTAssertEqual(data.liveImageCount, 0)
    XCTAssertEqual(data.liveProcessCount, 0)
    for cpu in 0..<cpus {
      XCTAssertEqual(hardware.entries[cpu], 0)
      XCTAssertFalse(hardware.readable(hardware.aliasAddress(cpu: cpu)))
    }
    XCTAssertFalse(hardware.writable(UInt(bitPattern: hardware.run)))
  }

  func testAPortRefusesMemoryItCannotGuard() throws {
    let hardware = try HostTranslation(cpuCount: 2, pageCount: 2)
    let pageWords = HostTranslation.pageBytes / 8
    let words = UnsafePointer(hardware.run.assumingMemoryBound(to: UInt64.self))
    let frames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
    defer { frames.deallocate() }
    frames[0] = 0
    frames[1] = UInt64(HostTranslation.pageBytes)
    let slots = UnsafeMutableBufferPointer<ProtectedAliasSlot>.allocate(capacity: 2)
    defer { slots.deallocate() }
    func fill(_ second: UInt) {
      slots.initializeElement(
        at: 0, to: ProtectedAliasSlot(entry: hardware.entries, address: hardware.aliasAddress(cpu: 0)))
      slots.initializeElement(at: 1, to: ProtectedAliasSlot(entry: hardware.entries + 1, address: second))
    }
    func port(
      words: UnsafePointer<UInt64> = words, slots count: Int = 2
    ) -> AliasProtectedMemoryPort<HostTranslation>? {
      AliasProtectedMemoryPort(
        hardware: hardware, words: words, pageWordCount: pageWords,
        frames: UnsafeBufferPointer(frames),
        slots: UnsafeMutableBufferPointer(rebasing: slots[0..<count]))
    }
    fill(hardware.aliasAddress(cpu: 1))
    XCTAssertNotNil(port())
    fill(hardware.aliasAddress(cpu: 0))
    XCTAssertNil(port(), "two CPUs sharing one alias address")
    fill(hardware.aliasAddress(cpu: 1))
    slots.initializeElement(
      at: 1, to: ProtectedAliasSlot(entry: hardware.entries, address: hardware.aliasAddress(cpu: 1)))
    XCTAssertNil(port(), "two CPUs sharing one alias entry")
    fill(hardware.aliasAddress(cpu: 1))
    frames[1] = frames[0]
    XCTAssertNil(port(), "two protected pages sharing one physical frame")
    frames[1] = UInt64(HostTranslation.pageBytes)
    XCTAssertNil(port(slots: 1), "a CPU without an alias")
    XCTAssertNil(port(words: words + 1), "a run that does not start a page")
    fill(hardware.aliasAddress(cpu: 1) + 8)
    XCTAssertNil(port(), "an alias that does not start a page")
    fill(hardware.aliasAddress(cpu: 1))
    frames[1] += 8
    XCTAssertNil(port(), "a frame that does not start a page")
    frames[1] -= 8
    hardware.entries[1] = 1
    XCTAssertNil(port(), "an alias entry already in use")
    hardware.entries[1] = 0

    let open = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2)
    defer { open.deallocate() }
    let run = hardware.run.assumingMemoryBound(to: UInt64.self)
    XCTAssertNotNil(
      KeyedProtectedMemoryPort(
        hardware: hardware, words: run, pageWordCount: pageWords, pageCount: 2, open: open))
    XCTAssertNil(
      KeyedProtectedMemoryPort(
        hardware: hardware, words: run + 1, pageWordCount: pageWords, pageCount: 2, open: open))
    XCTAssertNil(
      KeyedProtectedMemoryPort(
        hardware: hardware, words: run, pageWordCount: pageWords, pageCount: 0, open: open))
    XCTAssertNil(
      KeyedProtectedMemoryPort(
        hardware: hardware, words: run, pageWordCount: pageWords, pageCount: 2,
        open: UnsafeMutableBufferPointer(rebasing: open[0..<1])))

    let backing = UnsafeMutableRawPointer.allocate(
      byteCount: 2 * HostTranslation.pageBytes, alignment: HostTranslation.pageBytes)
    defer { backing.deallocate() }
    let overlappingWords = backing.assumingMemoryBound(to: UInt64.self)
    let overlappingOpen = UnsafeMutableBufferPointer<Int>(
      start: backing.assumingMemoryBound(to: Int.self), count: 2)
    XCTAssertNil(
      KeyedProtectedMemoryPort(
        hardware: hardware, words: overlappingWords, pageWordCount: pageWords, pageCount: 2,
        open: overlappingOpen),
      "open-page evidence overlapping the protected run")
  }

  func testAKeyOpensTheRunOnlyForTheStore() throws {
    let fixture = try HardwareFixture(cpus: 1, port: keyedPort)
    let (hardware, port, data) = (fixture.hardware, fixture.port, fixture.data)
    let run = UInt(bitPattern: hardware.run)
    XCTAssertFalse(hardware.writable(run))
    hardware.run(cpu: 0) {
      XCTAssertTrue(lifetimes(data, 5))
      XCTAssertFalse(hardware.interruptsMasked)
      XCTAssertFalse(hardware.writable(run))

      let pageWords = port.pageWordCount
      let state = port.maskInterrupts()
      XCTAssertTrue(port.openAlias(forWord: pageWords))
      XCTAssertTrue(hardware.writable(run))
      XCTAssertFalse(port.openAlias(forWord: 0))
      // The key opens every page; the port still stores only in the one
      // the gate asked for.
      XCTAssertFalse(port.store(0, 1))
      XCTAssertTrue(port.store(pageWords, 0xbeef))
      XCTAssertTrue(port.closeAlias())
      XCTAssertFalse(port.store(pageWords, 1))
      XCTAssertFalse(port.closeAlias())
      port.restoreInterrupts(state)
      XCTAssertEqual(port.load(pageWords), 0xbeef)
      XCTAssertEqual(port.load(0), 0)
    }
    XCTAssertFalse(hardware.writable(run))
  }

  func testAKeyThatCannotBeSettledAfterOpenFailureEndsAllStores() throws {
    let fixture = try HardwareFixture(cpus: 2, port: keyedPort)
    let (hardware, data) = (fixture.hardware, fixture.data)
    hardware.run(cpu: 0) {
      hardware.keyFails = true
      guard
        case .refused(.aliasCloseFailed) = data.nameImage(
          source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000, train: 26)
      else { return XCTFail("the unsettled key was reported as retryable") }
      // The failed open's settling close failed too: ordinary execution
      // stays masked on this CPU rather than continuing beside a key of
      // unknown state.
      XCTAssertTrue(data.aliasLeftOpen)
      XCTAssertTrue(hardware.interruptsMasked)
      XCTAssertFalse(fixture.port.store(0, 1), "the uncertain key is never usable")
    }
    hardware.keyFails = false
    hardware.run(cpu: 1) {
      XCTAssertEqual(data.createResource(kind: 1, object: 1, rights: 1), .aliasCloseFailed)
    }
    XCTAssertEqual(fixture.port.load(0), 0)
  }
}

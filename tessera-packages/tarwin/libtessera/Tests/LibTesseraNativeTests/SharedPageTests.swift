import Foundation
import LibTesseraNative
import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinRandomCore
import TarwinTime
import Testing

// Section 10.4 with what a process really has: the machine's own counter
// under the time page, and the generation page under its random generators.

@Test func theMachineCounterNeverGoesBackAndAdvances() {
  let counter = ArchitecturalCounter()
  var last = counter.ticks()
  let first = last
  for _ in 0..<100_000 {
    let now = counter.ticks()
    #expect(now >= last)
    last = now
  }
  Thread.sleep(forTimeInterval: 0.002)
  #expect(counter.ticks() > first)
}

@Test func theTimePageReadsTheMachineCounterWithoutEnteringTheKernel() throws {
  try onEveryISA { tessera, _ in
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { page.deallocate() }
    guard let writer = TimePageWriter(freshPage: page) else {
      Issue.record("the kernel's writer refused a fresh page")
      return
    }
    // The kernel calibrates the page at the counter's present value.
    let origin = ArchitecturalCounter().ticks()
    let clocks = try #require(SystemClocks(frequency: 1_000_000_000, counter: origin))
    let published = writer.publish(clocks)
    #expect(published)
    let time = try #require(TimePage(page: UnsafeRawBufferPointer(page)))

    var last = try tessera.timeRead(.monotonic, page: time)
    let first = last
    for _ in 0..<10_000 {
      let now = try tessera.timeRead(.monotonic, page: time)
      #expect(now >= last)
      last = now
    }
    Thread.sleep(forTimeInterval: 0.002)
    #expect(try tessera.timeRead(.monotonic, page: time) > first)
    #expect(try tessera.timeRead(.boottime, page: time) >= first)
    #expect(tessera.gate.entries == 0)
  }
}

/// The kernel's side of the generation page: it owns the frame and replaces
/// the generation under the sequence word.
final class GenerationPublisher: @unchecked Sendable {
  let page: UnsafeMutableRawBufferPointer
  let words: UnsafeMutablePointer<Atomic<UInt64>>

  init(pageSize: Int = 16_384) {
    page = .allocate(byteCount: pageSize, alignment: pageSize)
    page.initializeMemory(as: UInt8.self, repeating: 0)
    words = page.baseAddress!.bindMemory(
      to: Atomic<UInt64>.self, capacity: GenerationPageLayout.wordCount)
  }
  deinit { page.deallocate() }

  var reader: GenerationPage? { GenerationPage(page: UnsafeRawBufferPointer(page)) }
  var sequence: UInt64 {
    words[GenerationPageLayout.sequence].load(ordering: .sequentiallyConsistent)
  }

  func begin() {
    words[GenerationPageLayout.sequence].store(sequence | 1, ordering: .sequentiallyConsistent)
  }
  func finish() {
    words[GenerationPageLayout.sequence].store(sequence + 1, ordering: .sequentiallyConsistent)
  }
  func publish(
    low: UInt64, high: UInt64, header: UInt64 = GenerationPageLayout.version
  ) {
    begin()
    words[GenerationPageLayout.header].store(header, ordering: .sequentiallyConsistent)
    words[GenerationPageLayout.low].store(low, ordering: .sequentiallyConsistent)
    words[GenerationPageLayout.high].store(high, ordering: .sequentiallyConsistent)
    finish()
  }
}

@Test func theGenerationPageWriterMakesRestoreUnavailableBeforeRepublishing() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
  defer { storage.deallocate() }
  guard let writer = GenerationPageWriter(freshPage: storage) else {
    Issue.record("the writer refused a fresh page")
    return
  }
  let page = try #require(GenerationPage(page: UnsafeRawBufferPointer(storage)))

  // The initial all-zero page is unpublished, and a publication outside the
  // replacement protocol is refused rather than inventing a first generation.
  #expect(page.current() == nil)
  let writerOutcome1 = writer.publish(low: 7, high: 9)
  #expect(!writerOutcome1)

  // The restore window is explicit: the old generation cannot be observed
  // while fresh entropy and the replacement generation are being prepared.
  let writerOutcome2 = writer.invalidate()
  #expect(writerOutcome2)
  #expect(page.current() == nil)
  let writerOutcome3 = writer.invalidate()
  #expect(!writerOutcome3)
  let writerOutcome4 = writer.publish(low: 7, high: 9)
  #expect(writerOutcome4)
  #expect(page.current() == .virtualMachine(low: 7, high: 9))

  // When the replacement is already known, one convenience operation still
  // passes through the unavailable state before readers can observe it.
  let writerOutcome5 = writer.replace(low: 0, high: 0)
  #expect(writerOutcome5)
  #expect(page.current() == .physical)
}

@Test func generationPageWriterRefusesWrongStorageAndExhaustion() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0xAA)
  let whole = UnsafeMutableRawBufferPointer(storage)
  func writerAccepted(_ bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard let writer = GenerationPageWriter(freshPage: bytes) else { return false }
    return writer.invalidate()
  }
  #expect(!writerAccepted(UnsafeMutableRawBufferPointer(rebasing: whole[8...])))
  #expect(!writerAccepted(UnsafeMutableRawBufferPointer(rebasing: whole[..<64])))
  #expect(!writerAccepted(UnsafeMutableRawBufferPointer(start: nil, count: 0)))

  guard let writer = GenerationPageWriter(freshPage: storage) else {
    Issue.record("the writer refused a fresh page")
    return
  }
  // A writer takes a fresh page: no bytes of the former memory survive.
  #expect(storage.allSatisfy { $0 == 0 })

  let words = storage.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self)
  words[GenerationPageLayout.sequence].store(UInt64.max - 3, ordering: .sequentiallyConsistent)
  let writerOutcome6 = writer.invalidate()
  #expect(writerOutcome6)
  let writerOutcome7 = writer.publish(low: 1, high: 2)
  #expect(writerOutcome7)
  let page = try #require(GenerationPage(page: UnsafeRawBufferPointer(storage)))
  #expect(page.current() == .virtualMachine(low: 1, high: 2))

  // The next replacement could not complete without wrapping the publication
  // sequence. Refuse before opening it, preserving the last complete state.
  let writerOutcome8 = writer.invalidate()
  #expect(!writerOutcome8)
  #expect(page.current() == .virtualMachine(low: 1, high: 2))

  words[GenerationPageLayout.sequence].store(UInt64.max, ordering: .sequentiallyConsistent)
  let writerOutcome9 = writer.publish(low: 3, high: 4)
  #expect(!writerOutcome9)
  #expect(page.current() == nil)
}

@Test func theGenerationPageSaysWhichMachineThisIs() throws {
  let kernel = GenerationPublisher()
  let page = try #require(kernel.reader)
  // Nothing was published: there is no generation to trust.
  #expect(page.current() == nil)
  kernel.publish(low: 0, high: 0)
  #expect(page.current() == .physical)
  kernel.publish(low: 7, high: 9)
  #expect(page.current() == .virtualMachine(low: 7, high: 9))
  // A page the kernel never finishes replacing answers nothing.
  kernel.begin()
  #expect(page.current() == nil)
  kernel.finish()
  #expect(page.current() == .virtualMachine(low: 7, high: 9))
  // A page of a layout this library does not know is not guessed at.
  kernel.publish(low: 7, high: 9, header: GenerationPageLayout.version &+ 1)
  #expect(page.current() == nil)
}

@Test func memoryThatIsNotAGenerationPageIsNotRead() {
  let kernel = GenerationPublisher()
  let whole = UnsafeRawBufferPointer(kernel.page)
  #expect(GenerationPage(page: UnsafeRawBufferPointer(rebasing: whole[8...])) == nil)
  #expect(GenerationPage(page: UnsafeRawBufferPointer(rebasing: whole[..<64])) == nil)
  #expect(GenerationPage(page: UnsafeRawBufferPointer(start: nil, count: 0)) == nil)
}

@Test func theGenerationPageFollowsTheTimePage() throws {
  for bits: UInt64 in [47, 56] {
    for size: UInt64 in [4096, 16_384] {
      let time = try #require(TimePage<ArchitecturalCounter>.address(userRangeBits: bits))
      let generation = try #require(GenerationPage.address(userRangeBits: bits, pageSize: size))
      // The next page of the shared region, inside the user range.
      #expect(generation == time + size)
      #expect(generation % size == 0)
      #expect(generation + size <= UInt64(1) << bits)
    }
  }
  #expect(GenerationPage.address(userRangeBits: 48, pageSize: 4096) == nil)
  #expect(GenerationPage.address(userRangeBits: 47, pageSize: 8192) == nil)
}

@Test func aGenerationIsNeverSeenHalfReplaced() async throws {
  let kernel = GenerationPublisher()
  kernel.publish(low: 1, high: ~1)
  let page = try #require(kernel.reader)
  let stop = Atomic<Bool>(false)
  let writer = Thread {
    var value: UInt64 = 1
    while !stop.load(ordering: .relaxed) {
      value &+= 1
      kernel.publish(low: value, high: ~value)
    }
  }
  writer.start()
  var seen = 0
  var torn = 0
  for _ in 0..<200_000 {
    guard let epoch = page.current() else { continue }
    seen += 1
    let words = epoch.wireWords
    if words.high != ~words.low { torn += 1 }
  }
  stop.store(true, ordering: .relaxed)
  while !writer.isFinished { try await Task.sleep(for: .milliseconds(1)) }
  #expect(torn == 0)
  #expect(seen > 0)
}

@Test func threadGeneratorsFollowTheGenerationPage() throws {
  try onEveryISA(raw: [TarwinCall.randomFill: 1]) { tessera, seen in
    let kernel = GenerationPublisher()
    let page = try #require(kernel.reader)
    var seedByte: UInt8 = 0
    // The kernel seeds a generator and says which generation the seed is of:
    // the one on the page.
    seen.rawAnswer = { _, words in
      seedByte &+= 1
      let seed = [UInt8](repeating: seedByte, count: 32)
      _ = seed.withUnsafeBytes { poke(words[0], from: $0) }
      return CallResult(
        first: kernel.words[GenerationPageLayout.low].load(ordering: .sequentiallyConsistent),
        second: kernel.words[GenerationPageLayout.high].load(ordering: .sequentiallyConsistent))
    }
    var generator = ThreadRandom()
    func draw(_ generator: inout ThreadRandom, _ tessera: inout LibTessera<KernelGate>)
      -> [UInt8]?
    {
      var out = [UInt8](repeating: 0xAA, count: 64)
      do {
        try out.withUnsafeMutableBytes {
          try generator.randomFill($0, kernel: &tessera, epoch: page)
        }
        return out
      } catch {
        // A refused draw leaves zeros, never bytes of an old generation.
        #expect(out.allSatisfy { $0 == 0 })
        return nil
      }
    }

    // Before the kernel has published a generation nothing is drawn and the
    // kernel is not asked for a seed.
    #expect(draw(&generator, &tessera) == nil)
    #expect(seen.raw.isEmpty)

    kernel.publish(low: 4, high: 2)
    let a = try #require(draw(&generator, &tessera))
    let b = try #require(draw(&generator, &tessera))
    #expect(a != b)
    #expect(seen.raw.count == 1)

    // A restore: the page changes, and the next draw is from a new seed.
    kernel.publish(low: 5, high: 2)
    let c = try #require(draw(&generator, &tessera))
    #expect(seen.raw.count == 2)
    #expect(c != a && c != b)

    // While the page is being replaced no draw succeeds.
    kernel.begin()
    #expect(draw(&generator, &tessera) == nil)
    kernel.finish()
    #expect(draw(&generator, &tessera) != nil)

    // A physical machine has generation zero and draws like any other.
    kernel.publish(low: 0, high: 0)
    #expect(draw(&generator, &tessera) != nil)
  }
}

/// Writes the system-information page as the kernel does: the machine-wide
/// topics by `PublishedSystemInfo`, then this process's session where the
/// per-process page continues.
private func publishSystemInfoPage(
  _ page: UnsafeMutableRawBufferPointer, app: UInt64, process: UInt64, job: UInt64, main: Bool
) -> Bool {
  let version = SystemVersionFacts(
    osCalVer: 2027_03, libTesseraAbi: 7, buildId: 0xB01D_0000_1234, debugImage: true,
    certified: false)
  let machine = SystemMachineFacts(
    arch: 2, pageSize: 16_384, cpuCount: 12, performanceCpuCount: 8,
    memoryTotal: 48 << 30, cacheLineSize: 128, features: 0xFEA7, model: 0x0D0E)
  let device = SystemDeviceFacts(
    deviceClass: 3, dynamicPlatform: 1, formFactor: 4, certified: true, attested: false)
  let limits = SystemLimitFacts(
    maxHandles: 1001, maxChannelMessageBytes: 1002, maxChannelHandles: 1003,
    maxChannelQueueMessages: 1004, maxChannelQueueBytes: 1005, maxPortUserPackets: 1006,
    defaultStackSize: 40 * 16_384, maxPathBytes: 1008, maxNameBytes: 1009,
    maxFileSize: 1010, maxMappingBytes: 1011, maxThreads: 1012, maxProcessesInJob: 1013,
    maxStreamBuffers: 1014, maxLogMessageBytes: 1015)
  guard PublishedSystemInfo(
    page: page, version: version, machine: machine, kernelVersion: (9, 8, 7), device: device,
    limits: limits) != nil
  else { return false }
  let session = SystemInfoPageLayout.offset(topic: InfoTopic.session.rawValue)
  Wire.put(app, page, session)
  Wire.put(process, page, session + 8)
  Wire.put(job, page, session + 16)
  Wire.put(UInt64(main ? 1 : 0), page, session + 24)
  return true
}

@Test func systemInfoReadsItsSharedPageWithoutEnteringTheKernel() throws {
  try onEveryISA { tessera, _ in
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { storage.deallocate() }
    #expect(publishSystemInfoPage(storage, app: 0xA0, process: 0xB1, job: 0xC2, main: true))
    let page = try #require(SystemInfoPage(page: UnsafeRawBufferPointer(storage)))
    // The process page is the kernel's machine-wide publication plus the
    // process's own session, and a page holds it many times over.
    #expect(SystemInfoPageLayout.byteCount == PublishedSystemInfo.byteCount + SessionInfo.byteCount)
    #expect(SystemInfoPageLayout.byteCount <= storage.count)

    var raw = [UInt8](repeating: 0, count: MachineInfo.byteCount + 17)
    let copied = try raw.withUnsafeMutableBytes {
      try tessera.systemInfo(.machine, out: $0, page: page)
    }
    #expect(copied == MachineInfo.byteCount)

    let version = try tessera.versionInfo(page: page)
    #expect(version.osCalVer == 2027_03 && version.libTesseraAbi == 7)
    #expect(version.buildId == 0xB01D_0000_1234 && version.isDebugImage && !version.isCertified)
    let machine = try tessera.machineInfo(page: page)
    #expect(machine.arch == 2 && machine.pageSize == 16_384 && machine.cpuCount == 12)
    #expect(machine.performanceCpuCount == 8 && machine.memoryTotal == 48 << 30)
    #expect(machine.cacheLineSize == 128 && machine.features == 0xFEA7 && machine.model == 0x0D0E)
    #expect(machine.architecture == .riscv64)
    var futureMachine = machine
    futureMachine.arch = 99
    #expect(futureMachine.architecture == nil && futureMachine.arch == 99)
    let backend = try tessera.backendInfo(page: page)
    #expect(backend.kind == BackendInfo.Kind.native.rawValue)
    #expect(backend.kindValue == .native)
    #expect(backend.major == 9 && backend.minor == 8 && backend.patch == 7 && backend.kernelRights)
    let device = try tessera.deviceInfo(page: page)
    #expect(device.deviceClass == 3 && device.dynamicPlatform == 1 && device.formFactor == 4)
    #expect(device.deviceClassValue == .media)
    #expect(device.dynamicPlatformValue == .adaptiveDesktop)
    #expect(device.formFactorValue == .triFold)
    #expect(device.certified && !device.attested)
    let limits = try tessera.limitsInfo(page: page)
    #expect(limits.maxHandles == 1001 && limits.maxChannelMessageBytes == 1002)
    #expect(limits.maxChannelQueueBytes == 1005 && limits.defaultStackSize == 40 * 16_384)
    #expect(limits.maxFileSize == 1010 && limits.maxThreads == 1012)
    #expect(limits.maxStreamBuffers == 1014 && limits.maxLogMessageBytes == 1015)
    let session = try tessera.sessionInfo(page: page)
    #expect(session.appId == 0xA0 && session.processId == 0xB1 && session.jobId == 0xC2)
    #expect(session.isMain)

    // Every answer came from the page: no valid read entered the kernel.
    #expect(tessera.gate.entries == 0)
  }
}

@Test func theSystemInfoPageHasTheCallsRefusalsWithoutEnteringTheKernel() throws {
  try onEveryISA { tessera, _ in
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { storage.deallocate() }
    #expect(publishSystemInfoPage(storage, app: 1, process: 2, job: 3, main: false))
    let page = try #require(SystemInfoPage(page: UnsafeRawBufferPointer(storage)))

    var small = [UInt8](repeating: 0xEE, count: MachineInfo.byteCount - 1)
    let short = small.withUnsafeMutableBytes { raw -> TesseraError? in
      do {
        _ = try tessera.systemInfo(.machine, out: raw, page: page)
        return nil
      } catch let error as TesseraError { return error } catch { return nil }
    }
    #expect(short?.code == .bufferTooSmall)
    #expect(short?.detail == UInt64(MachineInfo.byteCount))
    #expect(small.allSatisfy { $0 == 0xEE })

    var enough = [UInt8](repeating: 0, count: VersionInfo.byteCount)
    let wrongVersion = enough.withUnsafeMutableBytes { raw -> TesseraError? in
      do {
        _ = try tessera.systemInfo(.version, version: 2, out: raw, page: page)
        return nil
      } catch let error as TesseraError { return error } catch { return nil }
    }
    #expect(wrongVersion?.code == .invalidArgument)
    #expect(enough.allSatisfy { $0 == 0 })
    #expect(tessera.gate.entries == 0)
  }
}

@Test func memoryThatIsNotASystemInfoPageIsNotRead() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
  defer { storage.deallocate() }
  let whole = UnsafeRawBufferPointer(storage)
  #expect(SystemInfoPage(page: UnsafeRawBufferPointer(rebasing: whole[8...])) == nil)
  #expect(SystemInfoPage(page: UnsafeRawBufferPointer(rebasing: whole[..<128])) == nil)
  #expect(SystemInfoPage(page: UnsafeRawBufferPointer(start: nil, count: 0)) == nil)
}

@Test func theSystemInfoPageFollowsTheGenerationPage() throws {
  for bits: UInt64 in [47, 56] {
    for size: UInt64 in [4096, 16_384] {
      let generation = try #require(GenerationPage.address(userRangeBits: bits, pageSize: size))
      let information = try #require(SystemInfoPage.address(userRangeBits: bits, pageSize: size))
      // The next page of the shared region, inside the user range.
      #expect(information == generation + size)
      #expect(information % size == 0)
      #expect(information + size <= UInt64(1) << bits)
    }
  }
  #expect(SystemInfoPage.address(userRangeBits: 48, pageSize: 4096) == nil)
  #expect(SystemInfoPage.address(userRangeBits: 47, pageSize: 8192) == nil)
}

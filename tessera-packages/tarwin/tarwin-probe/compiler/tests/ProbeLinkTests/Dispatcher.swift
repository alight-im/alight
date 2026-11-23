import Foundation
import ProbeLink
import Synchronization
import TarwinProbe
import TarwinProbeEntries
import Testing

#if canImport(Glibc)
  import Glibc
#endif

// The dispatcher (PR-046) with this process as the kernel: it enters the
// compiled fixture probes for a hook's context, and a signal handler plays
// the architecture's trap handler by asking it what a trap is.

#if arch(x86_64) && os(Linux)

  nonisolated(unsafe) private var traps: UInt64 = 0
  nonisolated(unsafe) private var foreignTraps: UInt64 = 0

  private func trap(
    _ signal: Int32, _ info: UnsafeMutablePointer<siginfo_t>?, _ raw: UnsafeMutableRawPointer?
  ) {
    guard let raw, let dispatcher = hostDispatcher else { _exit(71) }
    let context = raw.assumingMemoryBound(to: ucontext_t.self)
    traps += 1
    let programCounter = UInt64(bitPattern: Int64(context.pointee.uc_mcontext.gregs.16))
    if let resume = dispatcher.pointee.trapResume(programCounter: programCounter, cpu: 0) {
      context.pointee.uc_mcontext.gregs.16 = greg_t(bitPattern: resume.programCounter)  // RIP
      context.pointee.uc_mcontext.gregs.8 = greg_t(bitPattern: resume.argument)  // RDI
    } else {
      // The kernel's own trap: counted, and the two-byte instruction skipped.
      foreignTraps += 1
      context.pointee.uc_mcontext.gregs.16 += 2
    }
  }

  /// Run `body` as the one CPU of a kernel whose dispatcher is `dispatcher`.
  private func withDispatcher(_ body: (UnsafeMutablePointer<ProbeDispatcher>) -> Void) {
    hostHit.lock()
    defer { hostHit.unlock() }
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(ProbeDispatcher.storageBytes(cpus: 1)!), alignment: 16)
    let dispatcher = UnsafeMutablePointer<ProbeDispatcher>.allocate(capacity: 1)
    dispatcher.initialize(to: ProbeDispatcher(storage: storage, cpus: 1)!)
    hostDispatcher = dispatcher
    traps = 0
    foreignTraps = 0
    var action = sigaction()
    action.__sigaction_handler.sa_sigaction = trap
    action.sa_flags = SA_SIGINFO | SA_NODEFER
    var before = (sigaction(), sigaction())
    sigaction(SIGILL, &action, &before.0)
    sigaction(SIGSEGV, &action, &before.1)
    defer {
      sigaction(SIGILL, &before.0, nil)
      sigaction(SIGSEGV, &before.1, nil)
      hostDispatcher = nil
      dispatcher.deinitialize(count: 1)
      dispatcher.deallocate()
      storage.deallocate()
    }
    body(dispatcher)
  }

  /// A loaded image in fixed memory, as the attach path leaves one.
  private final class Pinned {
    let probe: LoadedProbe
    let record = UnsafeMutablePointer<ProbeLoadedImage>.allocate(capacity: 1)

    init?(
      _ probe: LoadedProbe?, bytes: Int, hook: ProbeHook,
      maps: UnsafeBufferPointer<ProbeMapBinding> = UnsafeBufferPointer(start: nil, count: 0)
    ) {
      guard let probe,
        let image = ProbeLoadedImage(
          entry: probe.entryAddress, textBase: probe.textBase, textBytes: UInt64(bytes),
          hook: hook, maps: maps)
      else { return nil }
      self.probe = probe
      record.initialize(to: image)
    }

    deinit { record.deallocate() }

    var image: UInt64 { ProbeDispatcher.image(record) }
  }

  private func compiled(_ name: String) throws -> (probe: LoadedProbe, bytes: Int)? {
    let source = try #require(fixtureSource(name))
    guard let object = compileProbeObject(source: source, .x64),
      case .linked(let code, let entry) = linkProbeObject(object, architecture: .x64),
      let probe = LoadedProbe(code: code, entryOffset: entry)
    else { return nil }
    return (probe, code.count)
  }

  private func record(_ words: [UInt64]) -> ProbeContext {
    ProbeContext.tracepoint(wordCount: UInt64(words.count)) { words[Int($0)] }!
  }

  /// `mov eax, 7; ret`
  private let returns: [UInt8] = [0xb8, 7, 0, 0, 0, 0xc3]
  /// Clobber every callee-saved register and move the stack pointer, then an
  /// undefined instruction.
  private let trapping: [UInt8] = [
    0x48, 0x31, 0xdb, 0x48, 0x31, 0xed, 0x4d, 0x31, 0xe4, 0x4d, 0x31, 0xed, 0x4d, 0x31, 0xf6,
    0x4d, 0x31, 0xff, 0x48, 0x83, 0xec, 0x40, 0x0f, 0x0b,
  ]
  /// `push rbx; mov rbx, rdi; call [rdi + 8]; mov rax, [rbx + 16]; pop rbx;
  /// ret`: call the function the record's first word names, then return its
  /// second.
  private let calls: [UInt8] = [
    0x53, 0x48, 0x89, 0xfb, 0xff, 0x57, 0x08, 0x48, 0x8b, 0x43, 0x10, 0x5b, 0xc3,
  ]
  /// The same, ending in an undefined instruction instead of a return.
  private let callsThenTraps: [UInt8] = [0x53, 0x48, 0x89, 0xfb, 0xff, 0x57, 0x08, 0x0f, 0x0b]
  /// `ud2; ret`.
  private let stray: [UInt8] = [0x0f, 0x0b, 0xc3]

  nonisolated(unsafe) private var interrupting: Pinned? = nil
  nonisolated(unsafe) private var interruptingWord: UInt64 = 0
  nonisolated(unsafe) private var strayText: LoadedProbe? = nil

  /// What an interrupt arriving inside a hit does: another hit on the CPU,
  /// or kernel code of its own that traps.
  private func interrupt() {
    if let strayText { _ = strayText.entry([0]) }
    guard let interrupting, let dispatcher = hostDispatcher else { return }
    interruptingWord = dispatcher.pointee.enter(
      image: interrupting.image, cpu: 0, context: record([]))
  }

  private func interruptAddress() -> UInt64 {
    let callback: @convention(c) () -> Void = { interrupt() }
    return UInt64(UInt(bitPattern: unsafeBitCast(callback, to: UnsafeRawPointer.self)))
  }

  /// The compiled tracing probe entered by the dispatcher for a tracepoint
  /// record leaves in its maps what the same lanes leave when the image is
  /// entered by hand.
  @Test func theDispatcherEntersACompiledProbeWithItsHooksContext() throws {
    guard let counter = try compiled("counter.swift") else { return }
    let maps = HostMaps()
    let reference = HostMaps()
    let pinned = try #require(
      Pinned(
        counter.probe, bytes: counter.bytes, hook: .tracepoint,
        maps: UnsafeBufferPointer(maps.bindings)))
    var hits: [[UInt64]] = []
    var state: UInt64 = 7
    for round in 0..<300 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      let words = [UInt64(round % 4), state >> 58, (state >> 20) & 0xfff, 90]
      hits.append(Array(words.prefix(round % 5)))
    }
    withDispatcher { dispatcher in
      for words in hits {
        let word = dispatcher.pointee.enter(image: pinned.image, cpu: 0, context: record(words))
        #expect(word == ProbeNativeVerdict.encode(.none))
      }
      #expect(dispatcher.pointee.currentFrame(cpu: 0) == nil)
    }
    for words in hits {
      let lanes = record(words).withLanes { Array($0) }
      #expect(
        reference.hit(counter.probe, hook: .tracepoint, lanes: lanes)
          == ProbeNativeVerdict.encode(.none))
    }
    var changed = 0
    for slot in 0..<64 {
      #expect(maps.word(maps.elementBytes, slot) == reference.word(reference.elementBytes, slot))
      if maps.word(maps.elementBytes, slot) != 0 { changed += 1 }
    }
    #expect(changed != 0)
    let emitted = maps.head.pointee.load(ordering: .relaxed)
    #expect(emitted == reference.head.pointee.load(ordering: .relaxed))
    for index in 0..<Int(emitted) * 2 {
      #expect(maps.word(maps.ringBytes, index) == reference.word(reference.ringBytes, index))
    }
  }

  /// The compiled filter reads the hit's packet through the dispatcher.
  @Test func theDispatcherHandsAFilterItsPacket() throws {
    guard let filter = try compiled("filter.swift") else { return }
    let pinned = try #require(Pinned(filter.probe, bytes: filter.bytes, hook: .packet))
    func packet(version: UInt8, proto: UInt8, port: UInt16) -> [UInt8] {
      var bytes = [UInt8](repeating: 0, count: 40)
      bytes[0] = version << 4 | 5
      bytes[9] = proto
      bytes[22] = UInt8(port >> 8)
      bytes[23] = UInt8(port & 255)
      return bytes
    }
    let packets: [([UInt8], ProbePacketDirection)] = [
      (packet(version: 6, proto: 17, port: 443), .ingress),
      (packet(version: 4, proto: 17, port: 443), .ingress),
      (packet(version: 4, proto: 6, port: 443), .egress),
      (packet(version: 4, proto: 6, port: 80), .ingress),
      ([], .egress),
    ]
    func context(_ bytes: [UInt8], _ direction: ProbePacketDirection) -> ProbeContext {
      .packet(
        interface: 0, direction: direction, byteCount: UInt64(bytes.count),
        transportProtocol: 0, flow: 0)
    }
    // Entered by hand with the same lanes and bytes.
    let reference = HostMaps()
    let expected = packets.map { bytes, direction in
      reference.hit(
        filter.probe, hook: .packet, lanes: context(bytes, direction).withLanes { Array($0) },
        packet: bytes)
    }
    #expect(Set(expected).count > 2)
    withDispatcher { dispatcher in
      for (index, (bytes, direction)) in packets.enumerated() {
        let word = bytes.withUnsafeBytes { raw in
          dispatcher.pointee.enter(
            image: pinned.image, cpu: 0, context: context(bytes, direction),
            packet: ProbePacket(bytes: raw))
        }
        #expect(word == expected[index])
      }
    }
  }

  /// A context of another hook family never reaches the image, and neither
  /// does a hit on a CPU the dispatcher has no slot for.
  @Test func aHitTheDispatcherCannotRunFailsWithoutEnteringTheImage() throws {
    guard let counter = try compiled("counter.swift") else { return }
    let maps = HostMaps()
    let pinned = try #require(
      Pinned(
        counter.probe, bytes: counter.bytes, hook: .tracepoint,
        maps: UnsafeBufferPointer(maps.bindings)))
    withDispatcher { dispatcher in
      let wrong = ProbeContext.packet(
        interface: 3, direction: .ingress, byteCount: 2, transportProtocol: 500, flow: 9)
      #expect(dispatcher.pointee.enter(image: pinned.image, cpu: 0, context: wrong) == ProbeNativeVerdict.failed)
      #expect(
        dispatcher.pointee.enter(image: pinned.image, cpu: 1, context: record([3, 2, 500]))
          == ProbeNativeVerdict.failed)
      for slot in 0..<64 { #expect(maps.word(maps.elementBytes, slot) == 0) }
      #expect(
        dispatcher.pointee.enter(image: pinned.image, cpu: 0, context: record([3, 2, 500]))
          == ProbeNativeVerdict.encode(.none))
      var changed = false
      for slot in 0..<64 where maps.word(maps.elementBytes, slot) != 0 { changed = true }
      #expect(changed)
    }
    // An image record cannot name an entry outside its text.
    #expect(
      ProbeLoadedImage(
        entry: counter.probe.textBase + UInt64(counter.bytes), textBase: counter.probe.textBase,
        textBytes: UInt64(counter.bytes), hook: .tracepoint,
        maps: UnsafeBufferPointer(start: nil, count: 0)) == nil)
  }

  /// A trap inside the image a hit entered ends that hit as failed and
  /// leaves the dispatcher's caller as it was.
  @Test func aTrapInsideTheRunningImageEndsTheHit() throws {
    let good = try #require(
      Pinned(LoadedProbe(code: returns, entryOffset: 0), bytes: returns.count, hook: .tracepoint))
    let bad = try #require(
      Pinned(LoadedProbe(code: trapping, entryOffset: 0), bytes: trapping.count, hook: .tracepoint))
    withDispatcher { dispatcher in
      var sum: UInt64 = 0
      var expected: UInt64 = 0
      var failed: UInt64 = 0
      for round in 0..<2000 as Range<UInt64> {
        let image = round % 2 == 0 ? good : bad
        let word = dispatcher.pointee.enter(image: image.image, cpu: 0, context: record([]))
        let wanted = round % 2 == 0 ? 7 : ProbeNativeVerdict.failed
        if round % 2 != 0 { failed += 1 }
        #expect(word == wanted)
        sum &+= word &* (round &+ 1)
        expected &+= wanted &* (round &+ 1)
      }
      #expect(sum == expected)
      #expect(traps == failed && foreignTraps == 0)
      #expect(dispatcher.pointee.currentFrame(cpu: 0) == nil)
      // With no hit running, the image's text is not a hit's.
      #expect(dispatcher.pointee.trapResume(programCounter: bad.probe.textBase, cpu: 0) == nil)
    }
  }

  /// A hit that interrupts another has its own image: a trap ends the hit
  /// whose image was running, whichever of the two that is.
  @Test func aTrapIsJudgedAgainstTheImageThatWasRunning() throws {
    let outer = try #require(
      Pinned(LoadedProbe(code: calls, entryOffset: 0), bytes: calls.count, hook: .tracepoint))
    let outerTrapping = try #require(
      Pinned(
        LoadedProbe(code: callsThenTraps, entryOffset: 0), bytes: callsThenTraps.count,
        hook: .tracepoint))
    let bad = try #require(
      Pinned(LoadedProbe(code: trapping, entryOffset: 0), bytes: trapping.count, hook: .tracepoint))
    let good = try #require(
      Pinned(LoadedProbe(code: returns, entryOffset: 0), bytes: returns.count, hook: .tracepoint))
    let context = record([interruptAddress(), 21])
    withDispatcher { dispatcher in
      // The interrupting hit traps; the interrupted one finishes.
      interrupting = bad
      #expect(dispatcher.pointee.enter(image: outer.image, cpu: 0, context: context) == 21)
      #expect(interruptingWord == ProbeNativeVerdict.failed)
      // The interrupting hit finishes; the interrupted one traps afterwards.
      interrupting = good
      #expect(
        dispatcher.pointee.enter(image: outerTrapping.image, cpu: 0, context: context)
          == ProbeNativeVerdict.failed)
      #expect(interruptingWord == 7)
      // Both trap.
      interrupting = bad
      #expect(
        dispatcher.pointee.enter(image: outerTrapping.image, cpu: 0, context: context)
          == ProbeNativeVerdict.failed)
      #expect(interruptingWord == ProbeNativeVerdict.failed)
      interrupting = nil
      #expect(traps == 4 && foreignTraps == 0)
      #expect(dispatcher.pointee.currentFrame(cpu: 0) == nil)
    }
  }

  /// Kernel code that traps while a hit is current (a helper, an interrupt
  /// handler) is the kernel's trap even when it lies in another probe's
  /// text: the hit is neither unwound nor failed.
  @Test func aTrapOutsideTheRunningImageIsNotTheHits() throws {
    let outer = try #require(
      Pinned(LoadedProbe(code: calls, entryOffset: 0), bytes: calls.count, hook: .tracepoint))
    let other = try #require(
      Pinned(LoadedProbe(code: stray, entryOffset: 0), bytes: stray.count, hook: .tracepoint))
    let context = record([interruptAddress(), 33])
    withDispatcher { dispatcher in
      strayText = other.probe
      #expect(dispatcher.pointee.enter(image: outer.image, cpu: 0, context: context) == 33)
      strayText = nil
      #expect(traps == 1 && foreignTraps == 1)
      // The same text entered as a hit is a probe's trap.
      #expect(
        dispatcher.pointee.enter(image: other.image, cpu: 0, context: record([]))
          == ProbeNativeVerdict.failed)
      #expect(traps == 2 && foreignTraps == 1)
    }
  }

  private func threadNanos() -> Double {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return Double(time.tv_sec) * 1e9 + Double(time.tv_nsec)
  }

  /// A hit costs the same however many images are attached: the dispatcher
  /// keeps no table of them.
  @Test func aDispatchedHitCostsTheSameHoweverManyImagesAreAttached() throws {
    let probe = try #require(LoadedProbe(code: returns, entryOffset: 0))
    func images(_ count: Int) -> [Pinned] {
      (0..<count).map { _ in Pinned(probe, bytes: returns.count, hook: .tracepoint)! }
    }
    let few = images(4)
    let many = images(200_000)
    let context = record([1, 2])
    withDispatcher { dispatcher in
      /// Nanoseconds a hit across `images`, the best of several runs.
      func time(_ images: [Pinned]) -> Double {
        let rounds = 400_000
        var best = Double.infinity
        for _ in 0..<7 {
          var sum: UInt64 = 0
          var index = 0
          let start = threadNanos()
          for _ in 0..<rounds {
            sum &+= dispatcher.pointee.enter(image: images[index].image, cpu: 0, context: context)
            index += 7919
            if index >= images.count { index %= images.count }
          }
          best = min(best, (threadNanos() - start) / Double(rounds))
          #expect(sum == 7 * UInt64(rounds))
        }
        return best
      }
      let small = time(few)
      let large = time(many)
      print("probe dispatch: \(small) ns/hit at 4 images, \(large) ns/hit at 200,000")
      #expect(large < small * 4 + 200)
    }
  }
#endif

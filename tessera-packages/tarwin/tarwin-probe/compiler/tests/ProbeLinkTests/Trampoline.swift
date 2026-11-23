import Foundation
import Synchronization
import TarwinProbe
import TarwinProbeEntries
import Testing

#if canImport(Glibc)
  import Glibc
#endif

// The entry trampoline and trap recovery (PR-045) with this process as the
// kernel: a signal handler plays the architecture's trap handler, asking
// `probeTrapResume` what to do with the trapped context. The images are
// hand-written x64 text, since nothing the verifier accepts traps.

#if arch(x86_64) && os(Linux)

  nonisolated(unsafe) var hostExtents: UnsafeMutablePointer<ProbeImageExtents>? = nil
  /// Traps the handler was asked about, and those that were no probe's.
  nonisolated(unsafe) var hostTraps: UInt64 = 0
  nonisolated(unsafe) var hostForeignTraps: UInt64 = 0

  /// The trap handler. A trap that is no probe's is a kernel fault; here it
  /// is counted and the two-byte instruction that raised it skipped.
  private func hostTrap(
    _ signal: Int32, _ info: UnsafeMutablePointer<siginfo_t>?, _ raw: UnsafeMutableRawPointer?
  ) {
    guard let raw, let frames = hostFrames, let extents = hostExtents else { _exit(70) }
    let context = raw.assumingMemoryBound(to: ucontext_t.self)
    hostTraps += 1
    let programCounter = UInt64(bitPattern: Int64(context.pointee.uc_mcontext.gregs.16))
    if let resume = probeTrapResume(
      programCounter: programCounter, cpu: 0, extents: extents.pointee, frames: frames.pointee)
    {
      context.pointee.uc_mcontext.gregs.16 = greg_t(bitPattern: resume.programCounter)  // RIP
      context.pointee.uc_mcontext.gregs.8 = greg_t(bitPattern: resume.argument)  // RDI
    } else {
      hostForeignTraps += 1
      context.pointee.uc_mcontext.gregs.16 += 2
    }
  }

  /// Run `body` with the trap handler installed and an empty extent table.
  private func withTrapHandler(_ body: (UnsafeMutablePointer<ProbeImageExtents>) -> Void) {
    hostHit.lock()
    defer { hostHit.unlock() }
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(ProbeImageExtents.storageBytes(capacity: 8)!), alignment: 16)
    let extents = UnsafeMutablePointer<ProbeImageExtents>.allocate(capacity: 1)
    extents.initialize(to: ProbeImageExtents(storage: storage)!)
    hostExtents = extents
    hostTraps = 0
    hostForeignTraps = 0
    var action = sigaction()
    action.__sigaction_handler.sa_sigaction = hostTrap
    action.sa_flags = SA_SIGINFO | SA_NODEFER
    var before = (sigaction(), sigaction())
    sigaction(SIGILL, &action, &before.0)
    sigaction(SIGSEGV, &action, &before.1)
    body(extents)
    sigaction(SIGILL, &before.0, nil)
    sigaction(SIGSEGV, &before.1, nil)
    hostExtents = nil
    extents.deinitialize(count: 1)
    extents.deallocate()
    storage.deallocate()
  }

  private func insert(
    _ extents: UnsafeMutablePointer<ProbeImageExtents>, _ image: UInt64, _ probe: LoadedProbe,
    _ bytes: Int
  ) -> Bool {
    extents.pointee.insert(image: image, base: probe.textBase, bytes: UInt64(bytes))
  }

  private func enter(_ probe: LoadedProbe, _ context: UnsafeRawPointer?) -> (UInt64, Bool) {
    let frames = hostFrameTable()
    var frame = ProbeHelperFrame(
      hook: .tracepoint, cpu: 0, maps: UnsafeBufferPointer(start: nil, count: 0))!
    let word = frames.pointee.run(&frame, entry: probe.entryAddress, context: context)
    return (word, frame.faulted)
  }

  /// `mov eax, 7; ret`
  private let returns: [UInt8] = [0xb8, 7, 0, 0, 0, 0xc3]
  /// Clobber every callee-saved register and move the stack pointer, then an
  /// undefined instruction.
  private let traps: [UInt8] = [
    0x48, 0x31, 0xdb, 0x48, 0x31, 0xed, 0x4d, 0x31, 0xe4, 0x4d, 0x31, 0xed, 0x4d, 0x31, 0xf6,
    0x4d, 0x31, 0xff, 0x48, 0x83, 0xec, 0x40, 0x0f, 0x0b,
  ]
  /// A store through a null pointer.
  private let stores: [UInt8] = [0x31, 0xc0, 0x48, 0x89, 0x00, 0xc3]
  /// `push rbx; mov rbx, rdi; call [rdi]; mov rax, [rbx + 8]; pop rbx; ret`:
  /// call the function the context's first word names, then return its second.
  private let calls: [UInt8] = [
    0x53, 0x48, 0x89, 0xfb, 0xff, 0x17, 0x48, 0x8b, 0x43, 0x08, 0x5b, 0xc3,
  ]
  /// The same, ending in an undefined instruction instead of a return.
  private let callsThenTraps: [UInt8] = [0x53, 0x48, 0x89, 0xfb, 0xff, 0x17, 0x0f, 0x0b]
  /// `ud2; mov eax, 9; ret`, outside every image.
  private let foreign: [UInt8] = [0x0f, 0x0b, 0xb8, 9, 0, 0, 0, 0xc3]

  nonisolated(unsafe) private var inner: LoadedProbe? = nil
  nonisolated(unsafe) private var innerResult: (UInt64, Bool) = (0, false)

  /// What an interrupt arriving inside a hit does: another hit on the CPU.
  @_cdecl("tarwin_probe_test_nested_hit")
  func nestedHit() {
    guard let inner else { return }
    innerResult = enter(inner, nil)
  }

  @Test func aTrapInsideAnImageEndsTheHitAsFailed() throws {
    let good = try #require(LoadedProbe(code: returns, entryOffset: 0))
    let bad = try #require(LoadedProbe(code: traps, entryOffset: 0))
    let wild = try #require(LoadedProbe(code: stores, entryOffset: 0))
    withTrapHandler { extents in
      #expect(insert(extents, 1, good, returns.count))
      #expect(insert(extents, 2, bad, traps.count))
      #expect(insert(extents, 3, wild, stores.count))
      // The caller's own state survives every unwound hit.
      var sum: UInt64 = 0
      var failed: UInt64 = 0
      for round in 0..<2000 as Range<UInt64> {
        let probe = round % 3 == 0 ? good : round % 3 == 1 ? bad : wild
        let (word, faulted) = enter(probe, nil)
        if round % 3 == 0 {
          #expect(word == 7 && !faulted)
        } else {
          #expect(word == ProbeNativeVerdict.failed && faulted)
          failed += 1
        }
        sum &+= word &* (round &+ 1)
      }
      var expected: UInt64 = 0
      for round in 0..<2000 as Range<UInt64> {
        expected &+= (round % 3 == 0 ? 7 : ProbeNativeVerdict.failed) &* (round &+ 1)
      }
      #expect(sum == expected)
      #expect(hostTraps == failed && hostForeignTraps == 0)
      // No frame is left current.
      #expect(hostFrameTable().pointee.current(cpu: 0) == nil)
    }
  }

  @Test func aTrapUnwindsOnlyTheHitThatTrapped() throws {
    let outer = try #require(LoadedProbe(code: calls, entryOffset: 0))
    let outerTrapping = try #require(LoadedProbe(code: callsThenTraps, entryOffset: 0))
    let bad = try #require(LoadedProbe(code: traps, entryOffset: 0))
    let good = try #require(LoadedProbe(code: returns, entryOffset: 0))
    let callback: @convention(c) () -> Void = nestedHit
    let context: [UInt64] = [
      UInt64(UInt(bitPattern: unsafeBitCast(callback, to: UnsafeRawPointer.self))), 21,
    ]
    withTrapHandler { extents in
      for (index, probe) in [outer, outerTrapping, bad, good].enumerated() {
        #expect(insert(extents, UInt64(index + 1), probe, 64))
      }
      context.withUnsafeBytes { context in
        // The interrupting hit traps; the interrupted one finishes.
        inner = bad
        var result = enter(outer, context.baseAddress)
        #expect(result.0 == 21 && !result.1)
        #expect(innerResult.0 == ProbeNativeVerdict.failed && innerResult.1)
        // The interrupting hit finishes; the interrupted one traps afterwards.
        inner = good
        result = enter(outerTrapping, context.baseAddress)
        #expect(result.0 == ProbeNativeVerdict.failed && result.1)
        #expect(innerResult.0 == 7 && !innerResult.1)
        // Both trap.
        inner = bad
        result = enter(outerTrapping, context.baseAddress)
        #expect(result.0 == ProbeNativeVerdict.failed && result.1)
        #expect(innerResult.0 == ProbeNativeVerdict.failed && innerResult.1)
        inner = nil
      }
      #expect(hostTraps == 4 && hostForeignTraps == 0)
      #expect(hostFrameTable().pointee.current(cpu: 0) == nil)
    }
  }

  @Test func aTrapOutsideEveryImageIsNotAProbes() throws {
    let stray = try #require(LoadedProbe(code: foreign, entryOffset: 0))
    let bad = try #require(LoadedProbe(code: traps, entryOffset: 0))
    withTrapHandler { extents in
      #expect(insert(extents, 2, bad, traps.count))
      // Kernel code trapping with no hit running.
      #expect(stray.entry([0]) == 9)
      #expect(hostTraps == 1 && hostForeignTraps == 1)
      // Kernel code trapping while a hit is current (a helper, say): the
      // hit is not unwound and not marked failed by the lookup.
      let frames = hostFrameTable()
      var frame = ProbeHelperFrame(
        hook: .tracepoint, cpu: 0, maps: UnsafeBufferPointer(start: nil, count: 0))!
      let word = frames.pointee.run(&frame) { stray.entry([0]) }
      let faulted = frame.faulted
      #expect(word == 9 && !faulted)
      #expect(hostForeignTraps == 2)
      // A program counter inside an image with no hit entered through the
      // trampoline: the image's text is not running as a hit.
      let idle = probeTrapResume(
        programCounter: bad.textBase, cpu: 0, extents: extents.pointee, frames: frames.pointee)
      #expect(idle == nil)
    }
  }

  @Test func anImageIsRecognizedOnlyWhileItsExtentIsRecorded() throws {
    // `ud2; mov eax, 9; ret`: as a recorded image its hit fails; once the
    // extent is removed the same trap is the kernel's, which this handler
    // steps over.
    let probe = try #require(LoadedProbe(code: foreign, entryOffset: 0))
    withTrapHandler { extents in
      #expect(insert(extents, 5, probe, foreign.count))
      var (word, failed) = enter(probe, nil)
      #expect(word == ProbeNativeVerdict.failed && failed)
      #expect(hostTraps == 1 && hostForeignTraps == 0)
      let removed = extents.pointee.remove(image: 5, base: probe.textBase)
      #expect(removed)
      (word, failed) = enter(probe, nil)
      #expect(word == 9 && !failed)
      #expect(hostTraps == 2 && hostForeignTraps == 1)
    }
  }

  /// The trampoline's cost on a hit that returns at once.
  @Test func enteringThroughTheTrampolineStaysCheap() throws {
    let good = try #require(LoadedProbe(code: returns, entryOffset: 0))
    hostHit.lock()
    defer { hostHit.unlock() }
    let frames = hostFrameTable()
    /// Nanoseconds a hit, the best of several runs.
    func time(_ body: (inout ProbeHelperFrame) -> UInt64) -> Double {
      var frame = ProbeHelperFrame(
        hook: .tracepoint, cpu: 0, maps: UnsafeBufferPointer(start: nil, count: 0))!
      let rounds = 200_000
      var best = Double.infinity
      for _ in 0..<7 {
        var sum: UInt64 = 0
        let elapsed = ContinuousClock().measure {
          for _ in 0..<rounds { sum &+= body(&frame) }
        }
        #expect(sum == 7 &* UInt64(rounds))
        let nanoseconds =
          Double(elapsed.components.attoseconds) / 1e9 + Double(elapsed.components.seconds) * 1e9
        best = min(best, nanoseconds / Double(rounds))
      }
      return best
    }
    let direct = time { frame in frames.pointee.run(&frame) { good.entry([0]) } }
    let through = time { frame in
      frames.pointee.run(&frame, entry: good.entryAddress, context: nil)
    }
    print("probe entry: direct \(direct) ns, through the trampoline \(through) ns a hit")
    // Saving the return state costs a few stores, not a multiple of a hit.
    #expect(through < direct + 200)
  }

#endif

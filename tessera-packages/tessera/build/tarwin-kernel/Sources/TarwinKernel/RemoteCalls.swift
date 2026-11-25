import KCore
import TarwinBoot
import TarwinMM
import TarwinSched
import TarwinTrace

#if arch(riscv64)
  import TarwinArchRv64
#endif
#if arch(x86_64)
  import TarwinArchX64
#endif

// Remote function calls (Tarwin §18.3): a thread asks every processor to
// run a routine and returns when each has.
//
//   queue     every processor owns one `KernelRemoteCallQueue` (kcore) in
//             its scheduling state, and drains it in its remote-call
//             interrupt: GIC SGI 1 on aarch64, an x2APIC fixed vector on
//             x64, IMSIC identity 2 on rv64.
//   sender    one request is in flight at a time. The sender posts one
//             call to every other processor that takes the interrupt,
//             interrupts those whose queue was empty, runs the routine
//             itself and waits until every call is idle again. While it
//             waits it takes interrupts, so a processor that panics can
//             still stop it (§30.1).
//   routines  a word of this composition, not an address: a processor runs
//             only what this file names.
//
// What uses it: on rv64 a fence acts on the hart that executes it, so the
// heap's large range removes a withdrawn page's translations from every
// hart through here (`KernelRangeCarrier`, MM-219). x64 uses INVLPGB and
// TLBSYNC where the machine has them and these calls otherwise; aarch64
// invalidates with broadcast instructions and needs no call for it.

#if arch(arm64) || arch(x86_64) || arch(riscv64)
  /// What a processor can be asked to run.
  enum RemoteRoutine: UInt64 {
    /// rv64: the `RvShootdown` at the argument, on this hart; x64: the
    /// kernel-half `X64Shootdown` there, on this CPU.
    case invalidateTranslations = 1
    /// Shootdown-probe build: have this processor's first thread read the
    /// byte at the argument.
    case probeRead = 2
    /// aarch64: program this processor's memory-tagging controls and seed
    /// its allocation-tag generator before the tagged heap exists.
    case enableMemoryTagging = 3
  }

  /// How long every processor has to run a routine it was sent.
  private let remoteCallNanoseconds: UInt64 = 10_000_000_000

  /// Run one routine on this processor. Interrupts are masked. A word that
  /// names no routine of this build was not posted by this kernel.
  @_semantics("tarwin.context.any")
  private func serveRemoteCall(_ routine: UInt64, _ argument: UInt64) {
    switch RemoteRoutine(rawValue: routine) {
    #if arch(riscv64)
      case .invalidateTranslations:
        // Invariant: the argument is the address of the sender's request,
        // which stays where it is until this call is idle again.
        guard unsafe rv64ServeShootdown(argument: argument) != nil else { schedulerFault(30) }
    #elseif arch(x86_64)
      case .invalidateTranslations:
        guard archServeTranslationShootdown(argument) else { schedulerFault(30) }
    #endif
    #if TARWIN_KERNEL_SHOOTDOWN_PROBE
      case .probeRead:
        shootdownProbeRequest(argument)
    #endif
    #if arch(arm64)
      case .enableMemoryTagging:
        archServeMemoryTagging()
    #endif
    default:
      schedulerFault(31)
    }
  }

  /// Run what other processors asked of this one. Interrupts are masked.
  @_semantics("tarwin.context.any")
  private func drainRemoteCalls(_ scheduler: UnsafeMutablePointer<ProcessorScheduler>) {
    _ = scheduler.pointee.remoteCalls.drain { routine, argument in
      serveRemoteCall(routine, argument)
    }
  }

  /// The remote-call interrupt (on the exception stack, interrupts masked).
  /// Like the other interrupts' handlers it states no context of its own:
  /// the trace rings it writes to (tarwin-trace) state none.
  func remoteCallInterrupt(number: UInt64) {
    traceInterrupt(number: number, .entry)
    guard let scheduler = processorScheduler() else { schedulerFault(32) }
    drainRemoteCalls(scheduler)
    traceInterrupt(number: number, .exit)
  }

  /// Run `routine` with `argument` on every processor that runs kernel
  /// threads, this one included, and return when each has run it. Called
  /// by a thread with interrupts open; the thread may be preempted while
  /// it waits, and whatever `argument` names must stay as it is until the
  /// call returns. A processor that does not answer is a kernel fault: it
  /// keeps whatever the routine was to take from it.
  func runOnEveryProcessor(_ routine: RemoteRoutine, argument: UInt64) {
    guard let machine = kernelScheduler() else { schedulerFault(33) }
    // One sender at a time. The wait is open to interrupts: the holder may
    // be a preempted thread of this processor, and the holder's own call
    // to this processor is answered from here.
    while !machine.pointee.remoteSender.compareExchangeAcqRel(expected: 0, desired: 1).exchanged {
      relaxProcessor()
    }
    var token = archMaskInterrupts()
    let own = currentProcessorIndex()
    for index in 0..<machine.pointee.count where index != own {
      let target = machine.pointee.processors + index
      guard target.pointee.answersRemoteCalls.loadAcquire() != 0 else { continue }
      // Invariant: `outgoing` lives in the processor's scheduling state for
      // the kernel's whole life, and only the one sender posts it.
      let posted = withUnsafeMutablePointer(to: &target.pointee.outgoing) { call in
        unsafe target.pointee.remoteCalls.post(
          call, routine: routine.rawValue, argument: argument)
      }
      switch posted {
      case .busy: schedulerFault(34)
      case .queued(let interruptTarget):
        if interruptTarget, !archRequestRemoteCall(index) { schedulerFault(35) }
      }
    }
    serveRemoteCall(routine.rawValue, argument)
    let started = schedulerMonotonicNow()
    while true {
      // Nothing is posted to this processor meanwhile: it is the sender.
      var idle = true
      for index in 0..<machine.pointee.count
      where index != own && !(machine.pointee.processors + index).pointee.outgoing.isIdle() {
        idle = false
      }
      if idle { break }
      guard schedulerMonotonicNow() &- started < remoteCallNanoseconds else { schedulerFault(36) }
      archRestoreInterrupts(token)
      relaxProcessor()
      token = archMaskInterrupts()
    }
    machine.pointee.remoteSender.storeRelease(0)
    archRestoreInterrupts(token)
  }
#endif

#if TARWIN_KERNEL_SHOOTDOWN_PROBE
  private let probeTypeShared: UInt64 = 0x5441_5257_4845_4106
  private let probeByte: UInt8 = 0x5a
  private let probeSeenMark: UInt64 = 0x100

  /// The probe's routine on one processor (interrupts masked, on the
  /// exception stack): leave the address for the processor's first thread
  /// and make it ready. The boot processor's own threads run the probe.
  @_semantics("tarwin.context.any")
  func shootdownProbeRequest(_ address: UInt64) {
    guard currentProcessorIndex() != 0, let scheduler = processorScheduler() else { return }
    scheduler.pointee.probeAddress.storeRelease(address)
    _ = scheduler.pointee.pendingWake.bitwiseOrAcqRel(UInt64(1) << UInt64(processorThreadID))
    archRequestThreadWork()
  }

  /// The first thread of a started processor, for the rest of its life:
  /// read the byte at each address the probe sends and say what was there.
  func shootdownProbeReader(_ scheduler: UnsafeMutablePointer<ProcessorScheduler>) -> Never {
    while true {
      let token = archMaskInterrupts()
      let address = scheduler.pointee.probeAddress.exchangeSeqCst(0)
      guard let byte = UnsafePointer<UInt8>(bitPattern: UInt(address)) else {
        sleepRunningThread()
        archRestoreInterrupts(token)
        continue
      }
      archRestoreInterrupts(token)
      // Reachable memory answers; anything else is a kernel fault here.
      let seen = byte.pointee
      let again = archMaskInterrupts()
      scheduler.pointee.probeSeen.storeRelease(probeSeenMark | UInt64(seen))
      wakeKernelThread(processor: 0, startupThreadID)
      archRestoreInterrupts(again)
    }
  }

  /// Whether every other processor that runs threads has read `expected`.
  private func everyProcessorRead(_ expected: UInt64) -> Bool {
    guard let machine = kernelScheduler() else { return false }
    for index in 1..<machine.pointee.count
    where processorIsOnline(index)
      && (machine.pointee.processors + index).pointee.probeSeen.loadAcquire() != expected
    { return false }
    return true
  }

  /// Conformance build only (boot-check.sh shootdown), on the startup
  /// thread. An allocation above 64 KiB is written here and read on every
  /// other processor, each reached by a remote call; that publishes the
  /// `crossProcessor` stage. The allocation is then freed and the
  /// quarantine left to settle the withdrawal on every processor. Unless
  /// the previous kernel left a panic record, the other processors are
  /// sent to read it again: the page is gone from the kernel's tables and
  /// from each processor's cached translations, so the read is a kernel
  /// fault, and the boot after the reset finds its record. A kernel on
  /// which a processor still reads the freed memory survives, and the
  /// check refuses a boot without a record. False when the first half did
  /// not hold.
  @inline(never)
  func shootdownProbe(_ record: UnsafeMutablePointer<BootRecord>) -> Bool {
    guard let machine = kernelScheduler(), machine.pointee.count > 1, let heap = kernelHeap(),
      let memory = heap.allocate(
        size: 128 << 10, alignment: 16, type: probeTypeShared, flags: .anyContext)
    else { return false }
    memory.storeBytes(of: probeByte, as: UInt8.self)
    let address = UInt64(UInt(bitPattern: memory))
    runOnEveryProcessor(.probeRead, argument: address)
    guard
      startupThreadWaits(
        nanoseconds: 10_000_000_000,
        until: { everyProcessorRead(probeSeenMark | UInt64(probeByte)) })
    else { return false }
    publishBootStage(record, .crossProcessor)
    for index in 1..<machine.pointee.count {
      (machine.pointee.processors + index).pointee.probeSeen.storeRelease(0)
    }
    let before = kernelHeapQuarantineAdvances()
    kernelFree(memory)
    // Two advances after the free: the first settles the withdrawal.
    guard
      startupThreadPolls(
        nanoseconds: 10_000_000_000, until: { kernelHeapQuarantineAdvances() &- before >= 2 })
    else { return false }
    if !previousPanicRecorded() {
      runOnEveryProcessor(.probeRead, argument: address)
      // Long enough for every processor to have faulted. One that answers
      // instead read memory the heap had withdrawn.
      _ = startupThreadPolls(nanoseconds: 5_000_000_000, until: { false })
      kernelLog(.sched, .error, "a processor read freed memory of the large range")
    }
    return true
  }

  /// Sleep the startup thread in short steps until `done` holds or
  /// `nanoseconds` have gone by, for a condition nobody wakes it for.
  private func startupThreadPolls(nanoseconds: UInt64, until done: () -> Bool) -> Bool {
    let started = schedulerMonotonicNow()
    while !done() {
      guard schedulerMonotonicNow() &- started < nanoseconds else { return false }
      let token = archMaskInterrupts()
      sleepRunningThread(nanoseconds: 10_000_000)
      archRestoreInterrupts(token)
    }
    return true
  }
#endif

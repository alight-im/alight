// Concurrent actors for the suites: every processor the machine was started
// with, running the same body at once. A limit is only shown to hold when
// simultaneous users cannot push a mechanism past it, so the guest brings up
// the machine's other processors and hands each an actor index.

import KCore
import _Volatile

private let stackBytes = 256 * 1024

private let online = KernelAtomicUInt32(1)
private let round = KernelAtomicUInt32(0)
private let finished = KernelAtomicUInt32(0)
nonisolated(unsafe) private var wanted = 0
nonisolated(unsafe) private var body: ((Int) -> Void)? = nil
nonisolated(unsafe) private var started = false
/// How the machine addresses each started processor, by actor index less one:
/// the aarch64 affinity, the rv64 hart or the x64 local APIC identifier.
nonisolated(unsafe) var startedProcessors: [UInt64] = []
/// The identifier the firmware entered the boot processor on.
nonisolated(unsafe) var bootProcessorIdentifier: UInt = 0

#if arch(arm64)
  @_silgen_name("guest_psci")
  private func psci(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64
  @_silgen_name("guest_secondary_entry") nonisolated(unsafe) private var secondaryEntry: UInt8
#elseif arch(riscv64)
  @_silgen_name("guest_sbi")
  private func sbi(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ function: UInt64, _ ext: UInt64) -> Int64
  @_silgen_name("guest_secondary_entry") nonisolated(unsafe) private var secondaryEntry: UInt8
#elseif arch(x86_64)
  @_silgen_name("guest_pause") private func pause()
  @_silgen_name("guest_ap_trampoline") nonisolated(unsafe) private var trampolineStart: UInt8
  @_silgen_name("guest_ap_trampoline_end") nonisolated(unsafe) private var trampolineEnd: UInt8
  @_silgen_name("guest_ap_stack") nonisolated(unsafe) private var applicationStack: UInt64
#endif

/// One spin of a wait loop.
@inline(__always) public func guestRelax() {
  #if arch(x86_64)
    pause()
  #endif
}

private func waitFor(online target: UInt32, spins: Int) -> Bool {
  var remaining = spins
  while online.loadAcquire() < target {
    if remaining == 0 { return false }
    remaining &-= 1
    guestRelax()
  }
  return true
}

/// A stack for one more processor, with its actor index stored where the
/// entry stub reads it. Returns the stack top.
private func makeStack(index: Int) -> UInt? {
  let stack = UnsafeMutableRawPointer.allocate(byteCount: stackBytes, alignment: 4096)
  let top = UInt(bitPattern: stack) &+ UInt(stackBytes)
  guard let slot = UnsafeMutablePointer<UInt>(bitPattern: top &- 16) else { return nil }
  slot.pointee = UInt(index)
  return top
}

/// Starts every processor beyond the boot processor once, and returns how
/// many are running the actor loop, the boot processor included.
/// `bootProcessor` is the identifier the firmware entered on (rv64's hart).
public func guestStartProcessors(bootProcessor: UInt) -> Int {
  if started { return Int(online.loadAcquire()) }
  started = true
  bootProcessorIdentifier = bootProcessor
  let total = guestProcessorCount()
  guard total > 1 else { return 1 }
  var index = 1
  #if arch(arm64)
    let entry = withUnsafeMutablePointer(to: &secondaryEntry) { UInt64(UInt(bitPattern: $0)) }
    var processor = 1
    while processor < total {
      guard let top = makeStack(index: index) else { break }
      // QEMU numbers processors sixteen to an affinity-0 group.
      let affinity = UInt64(processor / 16) << 8 | UInt64(processor % 16)
      if psci(0xc400_0003, affinity, entry, UInt64(top)) == 0,  // CPU_ON
        waitFor(online: UInt32(index &+ 1), spins: 200_000_000)
      {
        startedProcessors.append(affinity)
        index &+= 1
      }
      processor &+= 1
    }
  #elseif arch(riscv64)
    let entry = withUnsafeMutablePointer(to: &secondaryEntry) { UInt64(UInt(bitPattern: $0)) }
    var hart: UInt = 0
    while hart < UInt(total) {
      if hart != bootProcessor {
        guard let top = makeStack(index: index) else { break }
        // Hart-state management: hart_start(hart, entry, context).
        if sbi(UInt64(hart), entry, UInt64(top), 0, 0x48_534d) == 0,
          waitFor(online: UInt32(index &+ 1), spins: 200_000_000)
        {
          startedProcessors.append(UInt64(hart))
          index &+= 1
        }
      }
      hart &+= 1
    }
  #elseif arch(x86_64)
    // The local APIC in its memory-mapped mode, which is how the machine
    // resets. Processors are started one at a time through the trampoline.
    let apic: UInt = 0xfee0_0000
    func apicWrite(_ offset: UInt, _ value: UInt32) {
      VolatileMappedRegister<UInt32>(unsafeBitPattern: apic &+ offset).store(value)
    }
    func apicRead(_ offset: UInt) -> UInt32 {
      VolatileMappedRegister<UInt32>(unsafeBitPattern: apic &+ offset).load()
    }
    func send(_ command: UInt32, to target: UInt32) {
      apicWrite(0x310, target << 24)
      apicWrite(0x300, command)
      while apicRead(0x300) & (1 << 12) != 0 { guestRelax() }
    }
    func settle(_ spins: Int) {
      var remaining = spins
      while remaining > 0 {
        remaining &-= 1
        guestRelax()
      }
    }
    let first = withUnsafeMutablePointer(to: &trampolineStart) { $0 }
    let last = withUnsafeMutablePointer(to: &trampolineEnd) { $0 }
    let length = UInt(bitPattern: last) &- UInt(bitPattern: first)
    guard let page = UnsafeMutablePointer<UInt8>(bitPattern: 0x8000) else { return 1 }
    var offset = 0
    while offset < Int(length) {
      (page + offset).pointee = (first + offset).pointee
      offset &+= 1
    }
    apicWrite(0xf0, apicRead(0xf0) | 0x100)  // software-enable
    let own = apicRead(0x20) >> 24
    var processor: UInt32 = 0
    // QEMU numbers a flat topology's processors 0..<total; the xAPIC
    // addresses at most 255 of them.
    while processor < UInt32(total), processor < 255 {
      if processor != own {
        guard let top = makeStack(index: index) else { break }
        VolatileMappedRegister<UInt64>(
          unsafeBitPattern: withUnsafeMutablePointer(to: &applicationStack) { UInt(bitPattern: $0) }
        ).store(UInt64(top))
        send(0x4500, to: processor)  // INIT
        settle(200_000)
        var attempt = 0
        var up = false
        while attempt < 2, !up {
          send(0x4608, to: processor)  // STARTUP at page 8
          up = waitFor(online: UInt32(index &+ 1), spins: 50_000_000)
          attempt &+= 1
        }
        if up {
          startedProcessors.append(UInt64(processor))
          index &+= 1
        }
      }
      processor &+= 1
    }
  #endif
  return Int(online.loadAcquire())
}

// A separate frame, so this processor's reference to the body is gone before
// it reports that it has finished: the caller reclaims the body then.
@inline(never) private func runBody(_ index: Int) {
  if let body { body(index) }
}

/// The actor loop of a started processor, entered from the entry stub.
public func guestSecondary(_ index: UInt) -> Never {
  var seen = round.loadAcquire()
  var idleReady = false
  _ = online.wrappingAddRelease(1)
  while true {
    let current = round.loadAcquire()
    if current == seen {
      secondaryParkPoint(&idleReady)
      guestRelax()
      continue
    }
    seen = current
    if Int(index) < wanted {
      runBody(Int(index))
      _ = finished.wrappingAddRelease(1)
    }
  }
}

/// Runs `work(index)` once on each of `actors` processors, all released
/// together, and returns when every one has finished. Actor 0 is the caller.
/// `actors` must not exceed what `guestStartProcessors` returned.
public func guestConcurrently(actors: Int, _ work: (Int) -> Void) {
  withoutActuallyEscaping(work) { escaping in
    body = escaping
    wanted = actors
    finished.storeRelease(0)
    _ = round.wrappingAddRelease(1)
    escaping(0)
    while Int(finished.loadAcquire()) < actors &- 1 { guestRelax() }
    wanted = 0
    body = nil
  }
}

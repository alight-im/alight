// The machine side of the debugger stub case (trace.stop-all): an interrupt
// that stops one other processor wherever it is counting, and that
// processor's interrupted registers as a frame in the debugger's order.
//
// The stop interrupt is the aarch64 software-generated interrupt 1 taken as
// an IRQ, the rv64 supervisor software interrupt, and the x64 non-maskable
// interrupt. A processor takes it only inside `guestDebugSpin`; everywhere
// else the guest runs with interrupts masked as before. The entry stubs are
// in boot/debug-stop.S.
//
// A session that gives a `trapped` handler also takes the debugger's traps
// on those processors: the break instruction (aarch64 `brk`, rv64 `ebreak`,
// x64 vector 3) and the trap after a stepped instruction (the aarch64
// software step exception, x64 vector 1).

import KCore
import _Volatile

@_silgen_name("guest_debug_spin")
private func spin(
  _ counter: UnsafeMutablePointer<UInt64>, _ quit: UnsafeMutablePointer<UInt32>, _ step: UInt64,
  _ identity: UInt64)
@_silgen_name("guest_debug_capture")
private func capture(_ frame: UnsafeMutablePointer<UInt8>)
@_silgen_name("guest_debug_cell") nonisolated(unsafe) private var cell: UInt64
@_silgen_name("_start") nonisolated(unsafe) private var imageStart: UInt8
@_silgen_name("guest_debug_spin_site") nonisolated(unsafe) private var spinSite: UInt8
@_silgen_name("guest_debug_spin_next") nonisolated(unsafe) private var spinNext: UInt8
@_silgen_name("guest_debug_code_changed") private func codeChanged(_ address: UInt64)

#if arch(arm64)
  @_silgen_name("guest_interrupt_take") private func interruptTake() -> UInt64
  @_silgen_name("guest_interrupt_end") private func interruptEnd(_ interrupt: UInt64)
  @_silgen_name("guest_interrupt_send") private func interruptSend(_ target: UInt64)
  private let stopInterrupt: UInt64 = 1
  /// x0 to x30, sp and pc of eight bytes, cpsr of four.
  public let guestDebugRegisterBytes: UInt32 = 268
#elseif arch(riscv64)
  @_silgen_name("guest_sbi")
  private func sbi(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ function: UInt64, _ ext: UInt64) -> Int64
  @_silgen_name("guest_interrupt_pending_clear") private func interruptPendingClear(_ bits: UInt64)
  /// x0 to x31 and pc.
  public let guestDebugRegisterBytes: UInt32 = 264
#elseif arch(x86_64)
  @_silgen_name("guest_debug_nmi") nonisolated(unsafe) private var stopEntry: UInt8
  @_silgen_name("guest_debug_step_trap") nonisolated(unsafe) private var stepEntry: UInt8
  @_silgen_name("guest_debug_break_instruction") nonisolated(unsafe) private var breakEntry: UInt8
  @_silgen_name("guest_idt") nonisolated(unsafe) private var interruptTable: UInt8
  private let apic: UInt = 0xfee0_0000
  /// Sixteen general registers and rip of eight bytes, eflags and six
  /// segment selectors of four.
  public let guestDebugRegisterBytes: UInt32 = 164
#endif

/// What a stopped processor runs: its actor index and its register frame.
nonisolated(unsafe) private var stopHandler: ((Int, UnsafeMutablePointer<UInt8>) -> Void)? = nil
private let strayStops = KernelAtomicUInt32(0)

/// Which of the debugger's traps a processor took.
public enum GuestDebugTrap: Sendable {
  /// A break instruction; the frame's program counter is what the
  /// architecture reported (on x64 the address after the instruction).
  case breakInstruction
  /// The architecture's trap after one stepped instruction.
  case step
}

/// What a processor runs on such a trap: its actor index, its register
/// frame and the trap. False when the trap is not the debugger's.
nonisolated(unsafe) private var trapHandler:
  ((Int, UnsafeMutablePointer<UInt8>, GuestDebugTrap) -> Bool)? = nil

private func currentActor(_ identity: UInt64) -> Int {
  #if arch(x86_64)
    let own = UInt64(mmioRead32(apic &+ 0x20) >> 24)
    var actor = 0
    var index = 0
    while index < startedProcessors.count {
      if startedProcessors[index] == own { actor = index &+ 1 }
      index &+= 1
    }
    return actor
  #else
    return Int(identity)
  #endif
}

/// What the trap stubs enter (`guest_debug_break_trap`, exported by the
/// image's main module): `cause` is the aarch64 syndrome, the rv64 cause or
/// the x64 vector. Zero when the trap is not the debugger's.
public func guestDebugBreakTrap(
  _ frame: UnsafeMutablePointer<UInt8>, _ identity: UInt64, _ cause: UInt64
) -> UInt64 {
  let trap: GuestDebugTrap
  #if arch(arm64)
    switch cause >> 26 & 0x3f {
    case 0x3c: trap = .breakInstruction
    case 0x33: trap = .step
    default: return 0
    }
  #elseif arch(riscv64)
    guard cause == 3 else { return 0 }
    trap = .breakInstruction
  #elseif arch(x86_64)
    switch cause {
    case 3: trap = .breakInstruction
    case 1: trap = .step
    default: return 0
    }
  #endif
  let actor = currentActor(identity)
  guard let trapHandler, actor != 0 else { return 0 }
  return trapHandler(actor, frame, trap) ? 1 : 0
}

/// What the stop interrupt's stub enters on the interrupted processor
/// (`guest_debug_stop_interrupt`, exported by the image's main module).
public func guestDebugStopInterrupt(_ frame: UnsafeMutablePointer<UInt8>, _ identity: UInt64) {
  #if arch(arm64)
    let taken = interruptTake() & 0xff_ffff
    guard taken < 1020 else { return }
    interruptEnd(taken)
    // Another interrupt left pending by an earlier case is ended and ignored.
    guard taken == stopInterrupt else { return }
  #elseif arch(riscv64)
    interruptPendingClear(1 << 1)
  #endif
  let actor = currentActor(identity)
  if let stopHandler, actor != 0 {
    stopHandler(actor, frame)
  } else {
    _ = strayStops.wrappingAddRelease(1)
  }
}

/// Stop interrupts that reached a processor no case was waiting on.
public func guestDebugStrayStops() -> Int { Int(strayStops.loadAcquire()) }

/// Runs `body` with `stopped` as what a processor does when its stop
/// interrupt arrives: it receives the processor's actor index and the frame
/// of its interrupted registers, `guestDebugRegisterBytes` long, which the
/// processor takes back when `stopped` returns. False, without running
/// `body`, on a machine whose stop interrupt cannot be set up.
///
/// `trapped` is what a processor does on a debugger trap inside
/// `guestDebugSpin`: it receives the actor index, the same frame and the
/// trap, and answers whether the trap was the debugger's. Without it such a
/// trap is a fault of the case.
public func guestDebugStopSession(
  stopped: (Int, UnsafeMutablePointer<UInt8>) -> Void,
  trapped: ((Int, UnsafeMutablePointer<UInt8>, GuestDebugTrap) -> Bool)? = nil,
  _ body: () -> Void
) -> Bool {
  guard stopHandler == nil else { return false }
  #if arch(x86_64)
    // Vector 2 is the non-maskable interrupt, 1 the debug exception and 3
    // the break instruction; their reporting gates come back when the
    // session ends.
    let table = withUnsafeMutablePointer(to: &interruptTable) { UInt(bitPattern: $0) }
    func gate(_ vector: UInt, _ handler: UInt64) -> (UInt32, UInt32, UInt32) {
      let gate = table &+ vector &* 16
      let saved = (mmioRead32(gate), mmioRead32(gate &+ 4), mmioRead32(gate &+ 8))
      mmioWrite32(gate, UInt32(handler & 0xffff) | 8 << 16)
      mmioWrite32(gate &+ 4, 0x8e00 | UInt32(handler >> 16 & 0xffff) << 16)
      mmioWrite32(gate &+ 8, UInt32(truncatingIfNeeded: handler >> 32))
      return saved
    }
    func restore(_ vector: UInt, _ saved: (UInt32, UInt32, UInt32)) {
      let gate = table &+ vector &* 16
      mmioWrite32(gate, saved.0)
      mmioWrite32(gate &+ 4, saved.1)
      mmioWrite32(gate &+ 8, saved.2)
    }
    let stop = withUnsafeMutablePointer(to: &stopEntry) { UInt64(UInt(bitPattern: $0)) }
    let step = withUnsafeMutablePointer(to: &stepEntry) { UInt64(UInt(bitPattern: $0)) }
    let instruction = withUnsafeMutablePointer(to: &breakEntry) { UInt64(UInt(bitPattern: $0)) }
  #endif
  func run(_ escapingTrapped: ((Int, UnsafeMutablePointer<UInt8>, GuestDebugTrap) -> Bool)?) {
    withoutActuallyEscaping(stopped) { escaping in
      stopHandler = escaping
      trapHandler = escapingTrapped
      #if arch(x86_64)
        let savedStop = gate(2, stop)
        let savedTraps = escapingTrapped == nil ? nil : (gate(1, step), gate(3, instruction))
      #endif
      body()
      #if arch(x86_64)
        restore(2, savedStop)
        if let savedTraps {
          restore(1, savedTraps.0)
          restore(3, savedTraps.1)
        }
      #endif
      trapHandler = nil
      stopHandler = nil
    }
  }
  if let trapped {
    withoutActuallyEscaping(trapped) { run($0) }
  } else {
    run(nil)
  }
  return true
}

/// Takes a stop interrupt that is pending on the calling processor without
/// entering its handler: what a processor does that was held from a trap,
/// where the interrupt is masked, once the stop it belonged to has ended.
/// On x64 the interrupt is not maskable and is never left pending.
public func guestDebugStopInterruptDiscard() {
  #if arch(arm64)
    let taken = interruptTake() & 0xff_ffff
    if taken < 1020 { interruptEnd(taken) }
  #elseif arch(riscv64)
    interruptPendingClear(1 << 1)
  #endif
}

/// Where `guestDebugSpin`'s loop stores the count, and the instruction after.
public var guestDebugSpinSite: UInt64 {
  withUnsafeMutablePointer(to: &spinSite) { UInt64(UInt(bitPattern: $0)) }
}
public var guestDebugSpinNext: UInt64 {
  withUnsafeMutablePointer(to: &spinNext) { UInt64(UInt(bitPattern: $0)) }
}

/// Counts on the calling processor, actor `actor`, with its stop interrupt
/// open: adds `step` to `counter` until `quit` is not zero. False when the
/// processor's interrupt could not be opened; it has not counted then.
public func guestDebugSpin(
  actor: Int, counter: UnsafeMutablePointer<UInt64>, quit: UnsafeMutablePointer<UInt32>,
  step: UInt64, ready: () -> Void
) -> Bool {
  #if arch(arm64)
    guard interruptControllerEnable(stopInterrupt) else { return false }
  #endif
  ready()
  spin(counter, quit, step, UInt64(actor))
  return true
}

/// Sends the stop interrupt to actor `actor` (1 and up).
public func guestDebugStopSignal(actor: Int) {
  guard actor >= 1, actor <= startedProcessors.count else { return }
  let processor = startedProcessors[actor &- 1]
  #if arch(arm64)
    // Affinity levels 1 to 3 in place, level 0 as a bit of the target list.
    let upper = (processor >> 8 & 0xff) << 16 | (processor >> 16 & 0xff) << 32
    interruptSend(
      upper | (processor >> 32 & 0xff) << 48 | stopInterrupt << 24 | 1 << (processor & 0xf))
  #elseif arch(riscv64)
    _ = sbi(1, processor, 0, 0, 0x73_5049)  // send_ipi(mask 1, base hart)
  #elseif arch(x86_64)
    mmioWrite32(apic &+ 0x310, UInt32(truncatingIfNeeded: processor) << 24)
    mmioWrite32(apic &+ 0x300, 0x4400)  // NMI, asserted
    while mmioRead32(apic &+ 0x300) & (1 << 12) != 0 { guestRelax() }
  #endif
}

/// The calling processor's own registers, in the frame's layout.
public func guestDebugCapture(_ frame: UnsafeMutablePointer<UInt8>) { capture(frame) }

/// A value another processor is changing, read once.
public func guestDebugLoad(_ counter: UnsafeMutablePointer<UInt64>) -> UInt64 {
  VolatileMappedRegister<UInt64>(unsafeBitPattern: UInt(bitPattern: counter)).load()
}

/// The image's eight bytes for a debugger, `guest_debug_cell` in its symbols.
public func guestDebugCell() -> UInt64 {
  withUnsafeMutablePointer(to: &cell) {
    VolatileMappedRegister<UInt64>(unsafeBitPattern: UInt(bitPattern: $0)).load()
  }
}

public func guestDebugCellStore(_ value: UInt64) {
  withUnsafeMutablePointer(to: &cell) {
    VolatileMappedRegister<UInt64>(unsafeBitPattern: UInt(bitPattern: $0)).store(value)
  }
}

/// One byte of the image or of the RAM after it, for a debugger: nil for an
/// address outside them, which nothing may be assumed to answer.
public func guestDebugMemoryRead(_ address: UInt64) -> UInt8? {
  let base = withUnsafeMutablePointer(to: &imageStart) { UInt64(UInt(bitPattern: $0)) }
  guard address >= base, address < UInt64(guestMemoryLimit) else { return nil }
  return mmioRead8(UInt(address))
}

public func guestDebugMemoryWrite(_ address: UInt64, _ value: UInt8) -> Bool {
  let base = withUnsafeMutablePointer(to: &imageStart) { UInt64(UInt(bitPattern: $0)) }
  guard address >= base, address < UInt64(guestMemoryLimit) else { return false }
  mmioWrite8(UInt(address), value)
  return true
}

/// A write of one byte of the image's code, for a break instruction or the
/// instruction it replaced: every processor executes the new byte from its
/// next fetch. The other processors are held when this is called.
public func guestDebugCodeWrite(_ address: UInt64, _ value: UInt8) -> Bool {
  guard guestDebugMemoryWrite(address, value) else { return false }
  codeChanged(address)
  #if arch(riscv64)
    // Every other hart's instruction cache, through the supervisor binary
    // interface: remote_fence_i over all harts.
    _ = sbi(0, UInt64.max, 0, 0, 0x5246_4e43)
  #endif
  return true
}

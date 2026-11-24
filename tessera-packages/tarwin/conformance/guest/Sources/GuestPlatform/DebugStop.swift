// The machine side of the debugger stub case (trace.stop-all): an interrupt
// that stops one other processor wherever it is counting, and that
// processor's interrupted registers as a frame in the debugger's order.
//
// The stop interrupt is the aarch64 software-generated interrupt 1 taken as
// an IRQ, the rv64 supervisor software interrupt, and the x64 non-maskable
// interrupt. A processor takes it only inside `guestDebugSpin`; everywhere
// else the guest runs with interrupts masked as before. The entry stubs are
// in boot/debug-stop.S.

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
  @_silgen_name("guest_idt") nonisolated(unsafe) private var interruptTable: UInt8
  private let apic: UInt = 0xfee0_0000
  /// Sixteen general registers and rip of eight bytes, eflags and six
  /// segment selectors of four.
  public let guestDebugRegisterBytes: UInt32 = 164
#endif

/// What a stopped processor runs: its actor index and its register frame.
nonisolated(unsafe) private var stopHandler: ((Int, UnsafeMutablePointer<UInt8>) -> Void)? = nil
private let strayStops = KernelAtomicUInt32(0)

/// What the stop interrupt's stub enters on the interrupted processor
/// (`guest_debug_stop_interrupt`, exported by the image's main module).
public func guestDebugStopInterrupt(_ frame: UnsafeMutablePointer<UInt8>, _ identity: UInt64) {
  #if arch(arm64)
    let taken = interruptTake() & 0xff_ffff
    guard taken < 1020 else { return }
    interruptEnd(taken)
    // Another interrupt left pending by an earlier case is ended and ignored.
    guard taken == stopInterrupt else { return }
    let actor = Int(identity)
  #elseif arch(riscv64)
    interruptPendingClear(1 << 1)
    let actor = Int(identity)
  #elseif arch(x86_64)
    let own = UInt64(mmioRead32(apic &+ 0x20) >> 24)
    var actor = 0
    var index = 0
    while index < startedProcessors.count {
      if startedProcessors[index] == own { actor = index &+ 1 }
      index &+= 1
    }
  #endif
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
public func guestDebugStopSession(
  stopped: (Int, UnsafeMutablePointer<UInt8>) -> Void, _ body: () -> Void
) -> Bool {
  guard stopHandler == nil else { return false }
  #if arch(x86_64)
    // Vector 2 is the non-maskable interrupt; its reporting gate comes back
    // when the session ends.
    let handler = withUnsafeMutablePointer(to: &stopEntry) { UInt64(UInt(bitPattern: $0)) }
    let gate = withUnsafeMutablePointer(to: &interruptTable) { UInt(bitPattern: $0) } &+ 2 &* 16
    let saved = (mmioRead32(gate), mmioRead32(gate &+ 4), mmioRead32(gate &+ 8))
  #endif
  withoutActuallyEscaping(stopped) { escaping in
    stopHandler = escaping
    #if arch(x86_64)
      mmioWrite32(gate, UInt32(handler & 0xffff) | 8 << 16)
      mmioWrite32(gate &+ 4, 0x8e00 | UInt32(handler >> 16 & 0xffff) << 16)
      mmioWrite32(gate &+ 8, UInt32(truncatingIfNeeded: handler >> 32))
    #endif
    body()
    #if arch(x86_64)
      mmioWrite32(gate, saved.0)
      mmioWrite32(gate &+ 4, saved.1)
      mmioWrite32(gate &+ 8, saved.2)
    #endif
    stopHandler = nil
  }
  return true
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

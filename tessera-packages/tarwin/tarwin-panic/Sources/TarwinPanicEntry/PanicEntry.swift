import KCore
import TarwinPanic

// Tarwin §30.1: the linked kernel's panic entries. `TarwinPanic` holds the
// sequence and takes the machine through `PanicPlatform`; this module is the
// one instance of it a kernel image has. It defines the symbols the rest of
// the kernel reaches a panic through, keeps the machine's single
// `PanicState` and capture area in memory the boot path hands over, and
// reaches the machine through the `tarwin_panic_platform_*` symbols, which
// the kernel composition defines. Nothing here returns to a failed kernel:
// every entry ends by halting the CPU.

// MARK: What the composition links in

// Every symbol below is called with interrupts masked, on any CPU and
// stack, and must neither block nor allocate: each is declared callable in
// any context, which is the composition's obligation to keep.

/// Index of the calling CPU.
@_extern(c, "tarwin_panic_platform_cpu")
@_semantics("tarwin.context.any")
func platformCPU() -> UInt32
/// Mask every maskable interrupt on the calling CPU.
@_extern(c, "tarwin_panic_platform_mask_interrupts")
@_semantics("tarwin.context.any")
func platformMaskInterrupts()
/// Monotonic time read directly from the counter, without the time page.
@_extern(c, "tarwin_panic_platform_monotonic_now")
@_semantics("tarwin.context.any")
func platformMonotonicNow() -> UInt64
/// One CPU relax between polls.
@_extern(c, "tarwin_panic_platform_relax")
@_semantics("tarwin.context.any")
func platformRelax()
/// Whether the CPU was online when the panic began.
@_extern(c, "tarwin_panic_platform_is_online")
@_semantics("tarwin.context.any")
func platformIsOnline(_ cpu: UInt32) -> Bool
/// Write the calling CPU's registers and backtrace into its capture slot
/// with `tarwin_panic_capture_register_byte` and
/// `tarwin_panic_capture_frame`. `context` is what the entry was given: the
/// interrupted context a stop or fault handler saved, or null for a panic
/// raised by running kernel code, whose own registers are then captured.
@_extern(c, "tarwin_panic_platform_capture")
@_semantics("tarwin.context.any")
func platformCapture(_ cpu: UInt32, _ context: UnsafeRawPointer?)
/// Service the hardware watchdog one last time.
@_extern(c, "tarwin_panic_platform_extend_watchdog")
@_semantics("tarwin.context.any")
func platformExtendWatchdog()
/// Log the encoded cause (`PanicCauseEncoding`) under category `panic`.
@_extern(c, "tarwin_panic_platform_publish")
@_semantics("tarwin.context.any")
func platformPublish(_ cause: UnsafePointer<UInt8>, _ count: Int)
/// Send the maskable stop interrupt to every online CPU but `cpu`.
@_extern(c, "tarwin_panic_platform_request_stop")
@_semantics("tarwin.context.any")
func platformRequestStop(_ cpu: UInt32)
/// Send an NMI or pseudo-NMI stop to one CPU.
@_extern(c, "tarwin_panic_platform_force_stop")
@_semantics("tarwin.context.any")
func platformForceStop(_ cpu: UInt32)
/// Write the panic record of section 28.4 for the encoded cause from the
/// stopped machine (read through `withPanicState`). Returns 0 when no record
/// could be written, 1 when it is in the reserved RAM region only, 2 when
/// it is in the firmware's persistent error store as well.
@_extern(c, "tarwin_panic_platform_write_record")
@_semantics("tarwin.context.any")
func platformWriteRecord(_ cause: UnsafePointer<UInt8>, _ count: Int) -> UInt8
/// Debug images: write the full kernel memory dump (§28.4).
@_extern(c, "tarwin_panic_platform_write_kernel_dump")
@_semantics("tarwin.context.any")
func platformWriteKernelDump() -> Bool
/// Reset the machine through firmware, preserving the panic record region.
@_extern(c, "tarwin_panic_platform_reset")
@_semantics("tarwin.context.any")
func platformReset()
/// Stop the calling CPU until the machine is reset. The entries call it in
/// a loop, so a wake-up does not let the CPU run on.
@_extern(c, "tarwin_panic_platform_halt")
@_semantics("tarwin.context.any")
func platformHalt()

/// `PanicPlatform` over the linked symbols.
@safe struct LinkedPanicPlatform: PanicPlatform {
  let context: UnsafeRawPointer?
  /// The time the cause was published with, reused for the record so both
  /// carry the same encoding. Zero until then.
  var publishedTime: UInt64 = 0

  // Invariant: the context is only stored, to be handed back to the
  // composition's capture.
  @_semantics("tarwin.context.any")
  init(context: UnsafeRawPointer?) { unsafe self.context = context }

  @_semantics("tarwin.context.any")
  mutating func maskInterrupts() { platformMaskInterrupts() }
  @_semantics("tarwin.context.any")
  mutating func monotonicNow() -> UInt64 { platformMonotonicNow() }
  @_semantics("tarwin.context.any")
  mutating func relax() { platformRelax() }
  @_semantics("tarwin.context.any")
  func isOnline(_ cpu: UInt32) -> Bool { platformIsOnline(cpu) }
  // Invariant: the context is passed back to the composition exactly as its
  // own handler supplied it; it is never read here.
  @_semantics("tarwin.context.any")
  mutating func capture(cpu: UInt32, into area: borrowing PanicCaptureArea) {
    unsafe platformCapture(cpu, context)
  }
  @_semantics("tarwin.context.any")
  mutating func extendWatchdog() { platformExtendWatchdog() }
  // Invariant: the encoded bytes are valid for the length of the closure,
  // and the composition's symbol must not keep the pointer.
  @_semantics("tarwin.context.any")
  mutating func publish(_ cause: PanicCause, time: UInt64) {
    publishedTime = time
    unsafe withEncoded(cause, time: time) { unsafe platformPublish($0, $1) }
  }
  @_semantics("tarwin.context.any")
  mutating func requestStop(excluding cpu: UInt32) { platformRequestStop(cpu) }
  @_semantics("tarwin.context.any")
  mutating func forceStop(_ cpu: UInt32) { platformForceStop(cpu) }
  // Invariant: the encoded bytes are valid for the length of the closure,
  // and the composition's symbol must not keep the pointer.
  @_semantics("tarwin.context.any")
  mutating func writeRecord(
    _ cause: PanicCause, from area: borrowing PanicCaptureArea
  ) -> PanicRecordOutcome {
    // A nested pass that skipped the publication has no time yet.
    let time = publishedTime != 0 ? publishedTime : platformMonotonicNow()
    var answer: UInt8 = 0
    unsafe withEncoded(cause, time: time) { answer = unsafe platformWriteRecord($0, $1) }
    switch answer {
    case 1: return .ramOnly
    case 2: return .ramAndFirmware
    default: return .unavailable
    }
  }
  @_semantics("tarwin.context.any")
  mutating func writeKernelDump() -> Bool { platformWriteKernelDump() }
  @_semantics("tarwin.context.any")
  mutating func reset() { platformReset() }
}

/// The canonical bytes of `cause`, on the stack, for the length of `body`.
// Invariant: seven 64-bit words are exactly `PanicCauseEncoding.byteCount`
// bytes, the encoder writes only indices below that, and the pointer does
// not outlive the closure.
@_semantics("tarwin.context.any")
func withEncoded(
  _ cause: PanicCause, time: UInt64, _ body: (UnsafePointer<UInt8>, Int) -> Void
) {
  var words: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0, 0)
  withUnsafeMutableBytes(of: &words) { raw in
    guard let base = raw.baseAddress, raw.count >= PanicCauseEncoding.byteCount else {
      return
    }
    let bytes = unsafe base.assumingMemoryBound(to: UInt8.self)
    PanicCauseEncoding.encode(cause, time: time) { index, value in
      unsafe (bytes + index).pointee = value
    }
    unsafe body(UnsafePointer(bytes), PanicCauseEncoding.byteCount)
  }
}

// MARK: The machine's panic state

/// What `installPanicEntry` builds at the head of the storage it is given.
struct PanicInstallation: ~Copyable {
  let state = PanicState()
  let area: PanicCaptureArea
  let image: KernelImageKind
  let budget: PanicStopBudget

  @_semantics("tarwin.context.any")
  init(area: consuming PanicCaptureArea, image: KernelImageKind, budget: PanicStopBudget) {
    self.area = area
    self.image = image
    self.budget = budget
  }
}

/// Written once by `installPanicEntry`, on the boot CPU, before another CPU
/// is started; starting a CPU orders that write before everything the CPU
/// does. Read-only from then on.
nonisolated(unsafe) var panicInstallation: UnsafeMutablePointer<PanicInstallation>? = nil

/// Offset of the capture slots inside the installed storage.
@_semantics("tarwin.context.any")
var captureOffset: Int { (MemoryLayout<PanicInstallation>.size + 63) & ~63 }

/// Bytes of pinned storage `installPanicEntry` needs for this geometry.
@_semantics("tarwin.context.any")
public func panicEntryBytesRequired(
  cpuCount: UInt32, registerCapacity: UInt32, frameCapacity: UInt32
) -> Int? {
  guard
    let capture = PanicCaptureArea.bytesRequired(
      cpuCount: cpuCount, registerCapacity: registerCapacity, frameCapacity: frameCapacity)
  else { return nil }
  return captureOffset + capture
}

/// Give the panic entries their state: one `PanicState` and a capture slot
/// per CPU, built in `storage`. Call once from the boot CPU before any other
/// CPU starts. `storage` must be 64-byte aligned, at least
/// `panicEntryBytesRequired` long, used by nothing else, and stay mapped and
/// pinned for the life of the kernel. False, with nothing changed, when the
/// storage does not fit or the entries are already installed.
///
/// A panic raised before this has no capture area and no other CPU to stop:
/// it publishes its cause and resets.
// Invariant: the caller hands over exclusive storage whose size and
// alignment are checked here; the installation is built before its address
// is published, and no other CPU runs yet.
@_semantics("tarwin.context.any")
@unsafe public func installPanicEntry(
  storage: UnsafeMutableRawBufferPointer, cpuCount: UInt32, registerCapacity: UInt32,
  frameCapacity: UInt32, image: KernelImageKind, budget: PanicStopBudget = .standard
) -> Bool {
  guard unsafe panicInstallation == nil,
    let needed = panicEntryBytesRequired(
      cpuCount: cpuCount, registerCapacity: registerCapacity, frameCapacity: frameCapacity),
    let base = storage.baseAddress, storage.count >= needed,
    UInt(bitPattern: base) & 63 == 0,
    let area = unsafe PanicCaptureArea(
      storage: UnsafeMutableRawBufferPointer(
        start: base + captureOffset, count: needed - captureOffset),
      cpuCount: cpuCount, registerCapacity: registerCapacity, frameCapacity: frameCapacity)
  else { return false }
  let installation = unsafe base.bindMemory(to: PanicInstallation.self, capacity: 1)
  unsafe installation.initialize(to: PanicInstallation(area: area, image: image, budget: budget))
  unsafe panicInstallation = installation
  return true
}

/// True once any CPU has panicked. The watchdog thread and anything else
/// that must not start work on a failed kernel asks this.
// Invariant: the installation, once published, is never moved or freed.
@_cdecl("tarwin_panic_in_progress")
@_semantics("tarwin.context.any")
public func tarwinPanicInProgress() -> Bool {
  guard let installation = unsafe panicInstallation else {
    return earlyPanic.loadAcquire() != 0
  }
  return unsafe installation.pointee.state.isPanicking
}

/// Set by a panic raised before the entries were installed.
let earlyPanic = KernelAtomicUInt32(0)

/// Run `body` on the machine's panic state and capture area: the record
/// writer reads the stopped CPUs' registers and backtraces through this.
/// Nil before `installPanicEntry`.
// Invariant: the installation, once published, is never moved or freed.
@_semantics("tarwin.context.any")
public func withPanicState<Result>(
  _ body: (borrowing PanicState, borrowing PanicCaptureArea) -> Result
) -> Result? {
  guard let installation = unsafe panicInstallation else { return nil }
  return unsafe body(installation.pointee.state, installation.pointee.area)
}

// MARK: Capturing

/// Store one byte of the calling CPU's saved registers. For the
/// composition's `tarwin_panic_platform_capture`. False when the offset is
/// outside the slot or the slot is not being captured.
// Invariant: the installation, once published, is never moved or freed.
@_cdecl("tarwin_panic_capture_register_byte")
@_semantics("tarwin.context.any")
public func tarwinPanicCaptureRegisterByte(_ cpu: UInt32, _ offset: UInt32, _ value: UInt8) -> Bool {
  guard let installation = unsafe panicInstallation else { return false }
  return unsafe installation.pointee.area.putRegisterByte(cpu: cpu, offset: offset, value)
}

/// Append one return address to the calling CPU's backtrace, innermost
/// first. False when the slot is full or is not being captured.
// Invariant: the installation, once published, is never moved or freed.
@_cdecl("tarwin_panic_capture_frame")
@_semantics("tarwin.context.any")
public func tarwinPanicCaptureFrame(_ cpu: UInt32, _ pc: UInt64) -> Bool {
  guard let installation = unsafe panicInstallation else { return false }
  return unsafe installation.pointee.area.appendFrame(cpu: cpu, pc)
}

// MARK: Entries

/// The panic sequence on the calling CPU, up to the point where the CPU must
/// halt. Nil for a panic raised before `installPanicEntry`.
// Invariant: the installation, once published, is never moved or freed.
@_semantics("tarwin.context.any")
func panicSequence(_ cause: PanicCause, cpu: UInt32, context: UnsafeRawPointer?) -> PanicOutcome? {
  var platform = unsafe LinkedPanicPlatform(context: context)
  guard let installation = unsafe panicInstallation else {
    // Early boot: one CPU, no capture area. Say why and reset; a second
    // failure on the way only halts.
    platform.maskInterrupts()
    guard earlyPanic.compareExchangeAcqRel(expected: 0, desired: 1).exchanged else { return nil }
    platform.publish(cause, time: platform.monotonicNow())
    platform.reset()
    return nil
  }
  return unsafe installation.pointee.state.run(
    cause, cpu: cpu, image: installation.pointee.image, area: installation.pointee.area,
    budget: installation.pointee.budget, platform: &platform)
}

@_semantics("tarwin.context.any")
func haltForever() -> Never {
  while true { platformHalt() }
}

/// Panic: stop the other CPUs, write the panic record and reset (§30.1).
/// `cause` is built for the CPU the failure belongs to; the sequence runs on
/// the calling CPU. `context` is the interrupted context when the caller is
/// a fault or interrupt handler. Never returns.
// Invariant: the context is only handed back to the composition's capture.
@_semantics("tarwin.context.any")
public func tarwinPanic(_ cause: PanicCause, context: UnsafeRawPointer? = nil) -> Never {
  platformMaskInterrupts()
  _ = unsafe panicSequence(cause, cpu: platformCPU(), context: context)
  haltForever()
}

/// The image kind the installed kernel panics as. Before installation a
/// lock-order report cannot be trusted as a debug validator's report, so it
/// takes the release-image reading.
// Invariant: the installation, once published, is never moved or freed.
@_semantics("tarwin.context.any")
private func panicEntryImageKind() -> KernelImageKind {
  guard let installation = unsafe panicInstallation else { return .release }
  return unsafe installation.pointee.image
}

/// A failed internal assertion (§30.1). `site` is the build's assertion
/// identifier and `pc` the checking code's program counter. Never returns.
///
/// Assertion mechanisms across the kernel differ in how they prove the site,
/// but once an invariant has failed they all reach the panic path through
/// this one entry rather than inventing their own cause encoding.
@_cdecl("tarwin_assertion_failed")
@_semantics("tarwin.context.any")
public func tarwinAssertionFailed(_ site: UInt64, _ pc: UInt64) {
  platformMaskInterrupts()
  let cpu = platformCPU()
  _ = panicSequence(.assertion(cpu: cpu, pc: pc, site: site), cpu: cpu, context: nil)
  haltForever()
}

/// The kernel's assertion check. A nonzero `condition` returns in the
/// healthy path; zero is the failed internal assertion of §30.1 and never
/// returns. The check is a fixed linked-kernel entry so assertion machinery
/// does not duplicate the panic sequence or its cause encoding.
@_cdecl("tarwin_assert")
@_semantics("tarwin.context.any")
public func tarwinAssert(_ condition: UInt8, _ site: UInt64, _ pc: UInt64) {
  guard condition == 0 else { return }
  tarwinAssertionFailed(site, pc)
}

/// Allocator-detected kernel memory corruption (§30.1). `address` is the
/// damaged object or free-list word the allocator was examining, `type` the
/// allocation type identifier and `check` the allocator check that failed.
/// Never returns.
@_cdecl("tarwin_allocator_corruption")
@_semantics("tarwin.context.any")
public func tarwinAllocatorCorruption(
  _ address: UInt64, _ type: UInt64, _ check: UInt64, _ pc: UInt64
) {
  platformMaskInterrupts()
  let cpu = platformCPU()
  _ = panicSequence(
    .allocatorCorruption(cpu: cpu, pc: pc, address: address, type: type, check: check),
    cpu: cpu, context: nil)
  haltForever()
}

/// A lock-order cycle found by a debug image's validator (§30.1). `held` is
/// the lock class already held and `acquiring` the class whose proposed
/// acquisition closes the cycle. On a release image the impossible report is
/// itself unexpected kernel evidence, exactly as
/// `PanicCause.lockOrderCycle` defines. Never returns.
@_cdecl("tarwin_lock_order_cycle")
@_semantics("tarwin.context.any")
public func tarwinLockOrderCycle(_ held: UInt64, _ acquiring: UInt64, _ pc: UInt64) {
  platformMaskInterrupts()
  let cpu = platformCPU()
  let cause = PanicCause.lockOrderCycle(
    image: panicEntryImageKind(), cpu: cpu, pc: pc, held: held, acquiring: acquiring)
  _ = panicSequence(cause, cpu: cpu, context: nil)
  haltForever()
}

/// The stack protector's failure entry (§25.2): a kernel frame found its
/// guard changed. A memory-corruption panic, `TARWIN-P0003`. Never returns.
@_cdecl("tarwin_stack_check_failed")
@_semantics("tarwin.context.any")
public func tarwinStackCheckFailed() {
  platformMaskInterrupts()
  let cpu = platformCPU()
  _ = panicSequence(.stackGuard(cpu: cpu), cpu: cpu, context: nil)
  haltForever()
}

/// A CPU's stop handler: `source` is 1 for the maskable stop interrupt and 2
/// for the NMI or pseudo-NMI, `context` the interrupted context. When a
/// panic is in progress on another CPU this records the calling CPU and
/// never returns. It returns for a stop request with no panic behind it and
/// on the CPU that owns the panic, which must go on with the sequence.
// Invariant: the installation, once published, is never moved or freed, and
// the context is only handed back to the composition's capture.
@_cdecl("tarwin_panic_stop")
@_semantics("tarwin.context.any")
public func tarwinPanicStop(_ source: UInt8, _ context: UnsafeRawPointer?) {
  // A stop request on a healthy kernel costs this one load.
  guard let installation = unsafe panicInstallation,
    unsafe installation.pointee.state.isPanicking
  else { return }
  var platform = unsafe LinkedPanicPlatform(context: context)
  let parked = unsafe installation.pointee.state.handleStop(
    cpu: platformCPU(), source: source == 2 ? .nonMaskable : .interrupt,
    area: installation.pointee.area, platform: &platform)
  if parked { haltForever() }
}

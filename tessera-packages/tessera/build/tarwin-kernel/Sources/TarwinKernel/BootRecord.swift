import TarwinBoot
import TarwinImage

/// What the physical stage hands to the virtual stage, kept in the record
/// page kernel.ld reserves. Everything in it was validated before it was
/// written; the virtual stage trusts nothing else.
struct BootRecord {
  var info: BootInfo
  var image: KernelImageMap
  /// Root of the kernel's upper-half tables.
  var root: UInt64
  /// Root holding the transition window (the same root where the
  /// architecture has one table for both halves).
  var lowRoot: UInt64
  var usedTablePages: Int
  /// Set by the virtual stage once the startup ranges are drawn.
  var layout: KernelStartupLayout?
  var stage: BootStage
  /// Physical address of the TBIB block the boot chain handed off.
  var handoff: UInt64
  /// Address of the kernel's memory authorities (`KernelMemory`), zero
  /// until the memory stage establishes them.
  var memory: UInt64
  /// Machine-context storage initialized for the memory-stage transition and
  /// adopted as the running first thread's context by the scheduler. The
  /// first switch away replaces every resumable field; adopting the transition
  /// context avoids writing a fictitious initial frame into a live shadow stack.
  var firstThreadContext: UInt64 = 0
  /// What the panic path needs of this boot (Panic.swift).
  var panic: PanicComposition
  /// Firmware's identifier of the processor the boot chain entered the
  /// kernel on, where the architecture is handed one (the hart on rv64).
  var bootProcessor: UInt64 = 0
  /// Address of the boot processor's scheduling state (`KernelScheduler`),
  /// zero until the scheduler stage establishes it.
  var scheduler: UInt64 = 0
  /// Address of the kernel's log and trace rings (`KernelObservation`), zero
  /// until the scheduler stage establishes them.
  var observation: UInt64 = 0
  /// Address of the early framebuffer console (`KernelEarlyConsole`) in this
  /// record page, zero on a release image or a machine with no usable display.
  var earlyConsole: UInt64 = 0
}

enum BootStage: UInt8 {
  /// Running at the physical placement; tables built, not yet active.
  case physical = 1
  /// Running at the virtual base on the first thread's stack.
  case virtual = 2
  /// Transition window dropped, direct map live, traps installed.
  case established = 3
  /// Page allocator and kernel regions established; the boot processor runs
  /// on its stack and control block in the randomized startup ranges.
  case memory = 4
  /// The boot processor has its clock, timer and run queue; the startup
  /// thread runs under the scheduler and the first thread is the idle one.
  case scheduled = 5
  /// The kernel heap serves the section 14 entry points and its quarantine
  /// has an owner thread; the heap answered the startup check.
  case heap = 6
  /// Every processor firmware describes has been started, runs on its own
  /// stacks and control block with its security features on, and reported
  /// itself online (one processor where the architecture's start is not
  /// composed).
  case processors = 7
  /// Preemption-probe build only: two threads that never yield have each
  /// been preempted by the timer repeatedly.
  case preempted = 8
  /// Shootdown-probe build only: memory of the heap's large range was read
  /// on every processor, each sent to it by a remote call.
  case crossProcessor = 9
}

/// Offset in the record page of the word that publishes the stage reached
/// to an observer of physical memory (`boot-check.sh` reads it through the
/// emulator's monitor): `bootStageMark` with the stage in its low byte.
let bootStageWordOffset: UInt64 = 4088
let bootStageMark: UInt64 = 0x5441_5257_494e_0000  // "TARWIN"

func publishBootStage(_ record: UnsafeMutablePointer<BootRecord>, _ stage: BootStage) {
  record.pointee.stage = stage
  (UnsafeMutableRawPointer(record) + Int(bootStageWordOffset))
    .assumingMemoryBound(to: UInt64.self).pointee = bootStageMark | UInt64(stage.rawValue)
}

/// The record of this boot, for kernel code that runs after the bootstrap.
/// Valid only at the virtual base.
public func withKernelBootLayout<R>(
  _ body: (KernelImageMap, KernelStartupLayout) -> R
) -> R? {
  let storage = bootStorage()
  guard let record = UnsafePointer<BootRecord>(bitPattern: UInt(storage.record)),
    record.pointee.stage.rawValue >= BootStage.established.rawValue, let layout = record.pointee.layout
  else { return nil }
  return body(record.pointee.image, layout)
}

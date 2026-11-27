import TarwinBoot
import TarwinImage
import TarwinKernelFirmware
import TarwinMM
import TarwinPanic
import TarwinPanicEntry
import TarwinTime
import TarwinTrace
import TarwinWatchdogEntry

// The kernel's panic path (Tarwin §30.1, §28.4).
//
// `tarwin-panic` owns the sequence: one owner, stop the other processors,
// write the record, reset. It reaches the machine through the
// `tarwin_panic_platform_*` symbols, which this file defines for the
// composed kernel:
//
//   - registers and backtrace of the panicking processor, from the trap
//     frame of the fault or from the processor as it runs;
//   - the panic record, written by `tarwin-trace`'s capture into the memory
//     map's panic-record extent (Appendix A.1) through the direct map;
//   - the reset, through the architecture's firmware interface.
//
// Every symbol runs with interrupts masked on whatever stack the panic was
// raised on, allocates nothing and takes no lock.

/// What the panic path needs of this boot, kept in the boot record page.
struct PanicComposition {
  /// Direct-map address and capacity of the panic-record extent; zero when
  /// the memory map has none.
  var recordAddress: UInt64 = 0
  var recordBytes: UInt64 = 0
  /// Ticks per second of the architecture's counter; zero when the machine
  /// does not state it.
  var counterFrequency: UInt64 = 0
  /// The stacks kernel code runs on, as `low, high` pairs: the image's
  /// first-thread and exception stacks, then the placed ones.
  var stacks: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
    (0, 0, 0, 0, 0, 0, 0, 0)
  /// The validated x64 ACPI reset register: 0 for none, 1 for a
  /// memory-mapped byte at `resetAddress` (already a device-mapping virtual
  /// address) and 2 for a system-I/O port at `resetAddress`.
  var resetSpace: UInt8 = 0
  var resetValue: UInt8 = 0
  var resetAddress: UInt64 = 0
  /// The cause the panic sequence published, as it encoded it.
  var cause: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
    (0, 0, 0, 0, 0, 0, 0, 0)
  var causeBytes: Int = 0
}

/// Registers captured per processor: the architecture's trap frame words.
let panicRegisterWords = archPanicRegisterWords
/// Return addresses kept per processor.
let panicFrameLimit: UInt32 = 64

/// Offset in the record page of the previous kernel's panic cause: the
/// twelve bytes of its `TARWIN-P` code, zero when the panic-record extent
/// held no committed record at this boot.
let previousPanicCodeOffset = 4072

private func panicComposition() -> UnsafeMutablePointer<PanicComposition>? {
  guard
    let record = UnsafeMutablePointer<BootRecord>(bitPattern: UInt(bootStorage().record)),
    let offset = MemoryLayout<BootRecord>.offset(of: \BootRecord.panic)
  else { return nil }
  return (UnsafeMutableRawPointer(record) + offset).assumingMemoryBound(to: PanicComposition.self)
}

/// Storage the panic entries need for `processors`, for the metadata carve.
func panicEntryStorageBytes(processors: Int) -> Int? {
  guard
    let bytes = panicEntryBytesRequired(
      cpuCount: UInt32(processors), registerCapacity: UInt32(panicRegisterWords * 8),
      frameCapacity: panicFrameLimit)
  else { return nil }
  return bytes + 64
}

/// Find the panic-record extent, report what the previous kernel left in it
/// and give the panic entries their state. False refuses the boot.
func establishPanicPath(
  _ record: UnsafeMutablePointer<BootRecord>, layout: KernelStartupLayout,
  storage: BootStorage, placed: BootProcessorStorage, entryStorage: UInt64, entryBytes: Int,
  processors: Int
) -> Bool {
  // The published words of the observation tails start at the wake count,
  // the lowest of them (Observation.swift).
  guard MemoryLayout<BootRecord>.size <= previousPanicWakesOffset else { return false }
  let info = record.pointee.info
  var state = PanicComposition()
  state.counterFrequency = archCounterFrequency(info: info, layout: layout)
  state.stacks = (
    storage.threadStack, storage.threadStackTop, storage.exceptionStack,
    storage.exceptionStackTop, placed.threadStackBase, placed.threadStackTop,
    placed.exceptionStackBase, placed.exceptionStackTop
  )
  #if arch(x86_64)
    // Firmware's explicit reset mechanism. A system-memory register is a
    // device register, not direct-map memory: map it once here, while the
    // allocator and table storage exist, so the panic path itself only
    // writes one byte. If the register is absent, malformed or cannot be
    // mapped, the architecture's legacy reset sequence remains.
    if info.rsdp != 0, let direct = layout.directMapAddress(physical: 0),
      let directBase = UnsafePointer<UInt8>(bitPattern: UInt(direct)),
      let reset = acpiResetRegister(
        rsdp: info.rsdp, in: DirectMappedBytes(base: directBase, count: layout.directMapBytes))
    {
      switch reset.space {
      case .systemIO:
        state.resetSpace = 2
        state.resetAddress = reset.address
        state.resetValue = reset.value
      case .systemMemory:
        // The register must be MMIO, never memory the map hands to the
        // allocator or retains for firmware or the boot. Firmware normally
        // describes its aperture as reserved or leaves it in a hole; any
        // other ownership refuses the register rather than letting a panic
        // write corrupt memory.
        var covered = false
        var coveredKind = PhysicalMemoryMapKind.reserved.rawValue
        if let mapVirtual = layout.directMapAddress(physical: info.mapAddress),
          let map = UnsafeRawPointer(bitPattern: UInt(mapVirtual))
        {
          var index = 0
          while index < Int(info.mapCount) {
            let base = UInt64(
              littleEndian: map.loadUnaligned(fromByteOffset: index * 32, as: UInt64.self))
            let length = UInt64(
              littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + 8, as: UInt64.self))
            if reset.address >= base && reset.address - base < length {
              covered = true
              coveredKind = UInt32(
                littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + 16, as: UInt32.self))
              break
            }
            index += 1
          }
        }
        if !covered || coveredKind == PhysicalMemoryMapKind.reserved.rawValue,
          let mapped = mapDeviceRegisters(record, physical: reset.address, bytes: 1)
        {
          state.resetSpace = 1
          state.resetAddress = mapped
          state.resetValue = reset.value
        }
      }
    }
  #endif
  if let mapVirtual = layout.directMapAddress(physical: info.mapAddress),
    let map = UnsafeRawPointer(bitPattern: UInt(mapVirtual))
  {
    var index = 0
    while index < Int(info.mapCount) {
      let base = UInt64(littleEndian: map.loadUnaligned(fromByteOffset: index * 32, as: UInt64.self))
      let length = UInt64(
        littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + 8, as: UInt64.self))
      let kind = UInt32(
        littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + 16, as: UInt32.self))
      if kind == PhysicalMemoryMapKind.panicRecord.rawValue, length >= PanicLayout.header,
        let virtual = layout.directMapAddress(physical: base)
      {
        state.recordAddress = virtual
        state.recordBytes = min(length, PanicLayout.maxBytes)
        break
      }
      index += 1
    }
  }
  record.pointee.panic = state

  // What the previous kernel left (§28.4): its cause, for whoever collects
  // the record. The record itself stays where it is until a panic of this
  // kernel replaces it.
  let published = UnsafeMutableRawPointer(record) + previousPanicCodeOffset
  if let region = UnsafePointer<UInt8>(bitPattern: UInt(state.recordAddress)),
    let previous = panicRecordCause(state.recordBytes, { region[Int($0)] })
  {
    var index: UInt64 = 0
    while index < 12 {
      published.storeBytes(of: previous.codeByte(index), toByteOffset: Int(index), as: UInt8.self)
      index += 1
    }
    publishPreviousPanicTails(record, region: region, bytes: state.recordBytes)
  }

  let aligned = (entryStorage + 63) & ~63
  guard let base = UnsafeMutableRawPointer(bitPattern: UInt(aligned)),
    entryBytes >= Int(aligned - entryStorage)
  else { return false }
  return installPanicEntry(
    storage: UnsafeMutableRawBufferPointer(
      start: base, count: entryBytes - Int(aligned - entryStorage)),
    cpuCount: UInt32(processors), registerCapacity: UInt32(panicRegisterWords * 8),
    frameCapacity: panicFrameLimit, image: .release)
}

/// True when the previous kernel left a committed panic record.
func previousPanicRecorded() -> Bool {
  guard let state = panicComposition(),
    let region = UnsafePointer<UInt8>(bitPattern: UInt(state.pointee.recordAddress))
  else { return false }
  return panicRecordCause(state.pointee.recordBytes, { region[Int($0)] }) != nil
}

// MARK: Platform symbols

@_extern(c, "tarwin_kernel_register_snapshot")
func registerSnapshot(_ words: UnsafeMutablePointer<UInt64>)
@_extern(c, "tarwin_kernel_mask_interrupts")
func maskInterrupts()
@_extern(c, "tarwin_kernel_relax")
func relaxProcessor()
@_extern(c, "tarwin_kernel_stop")
func stopProcessor()

/// The index of the processor the panic path runs on (Processors.swift).
@_cdecl("tarwin_panic_platform_cpu")
public func panicPlatformCPU() -> UInt32 { UInt32(currentProcessorIndex()) }

@_cdecl("tarwin_panic_platform_mask_interrupts")
public func panicPlatformMaskInterrupts() { maskInterrupts() }

/// Nanoseconds of the architecture's counter; zero while its frequency is
/// not known.
@_cdecl("tarwin_panic_platform_monotonic_now")
public func panicPlatformMonotonicNow() -> UInt64 {
  guard let state = panicComposition(), state.pointee.counterFrequency != 0 else { return 0 }
  let duration = counterDuration(archCounter(), frequency: state.pointee.counterFrequency)
  return duration.valid ? duration.ns : 0
}

@_cdecl("tarwin_panic_platform_relax")
public func panicPlatformRelax() { relaxProcessor() }

@_cdecl("tarwin_panic_platform_is_online")
public func panicPlatformIsOnline(_ cpu: UInt32) -> Bool { processorIsOnline(Int(cpu)) }

/// The stack `address` lies in, among the stacks kernel code runs on.
private func stackHolding(_ address: UInt64) -> TarwinPanic.StackBounds? {
  guard let state = panicComposition() else { return nil }
  let stacks = state.pointee.stacks
  if address >= stacks.0 && address <= stacks.1 {
    return TarwinPanic.StackBounds(low: stacks.0, high: stacks.1)
  }
  if address >= stacks.2 && address <= stacks.3 {
    return TarwinPanic.StackBounds(low: stacks.2, high: stacks.3)
  }
  if address >= stacks.4 && address <= stacks.5 {
    return TarwinPanic.StackBounds(low: stacks.4, high: stacks.5)
  }
  if address >= stacks.6 && address <= stacks.7 {
    return TarwinPanic.StackBounds(low: stacks.6, high: stacks.7)
  }
  return nil
}

/// Registers and backtrace of this processor: from the trap frame its
/// exception entry saved, or, for a panic raised by running code, from the
/// processor as it is here.
@_cdecl("tarwin_panic_platform_capture")
public func panicPlatformCapture(_ cpu: UInt32, _ context: UnsafeRawPointer?) {
  var words = InlineArray<48, UInt64>(repeating: 0)
  withUnsafeMutableBytes(of: &words) { bytes in
    let registers = bytes.bindMemory(to: UInt64.self)
    guard let base = registers.baseAddress, registers.count >= panicRegisterWords else { return }
    if let context {
      archPanicRegisters(from: context, into: base)
    } else {
      registerSnapshot(base)
    }
    var offset = 0
    while offset < panicRegisterWords * 8 {
      _ = tarwinPanicCaptureRegisterByte(
        cpu, UInt32(offset),
        UInt8(truncatingIfNeeded: base[offset / 8] >> UInt64(offset % 8 * 8)))
      offset += 1
    }
    let pc = base[archPanicProgramCounterWord]
    let framePointer = base[archPanicFramePointerWord]
    // The chain starts on the stack the frame pointer names; a frame
    // pointer outside every kernel stack leaves the program counter alone.
    guard let stack = stackHolding(framePointer) else {
      _ = tarwinPanicCaptureFrame(cpu, pc)
      return
    }
    _ = walkFrames(
      pc: pc, framePointer: framePointer, stack: stack, layout: archPanicFrameLayout,
      limit: Int(panicFrameLimit),
      read: { address in
        UnsafePointer<UInt64>(bitPattern: UInt(address)).map { $0.pointee } ?? 0
      },
      emit: { tarwinPanicCaptureFrame(cpu, $0) })
  }
}

/// The panic path's one last service of the hardware watchdog, through the
/// watchdog entries: a no-op where none is armed, which this composition
/// with no watchdog hardware always is (Watchdog.swift).
@_cdecl("tarwin_panic_platform_extend_watchdog")
public func panicPlatformExtendWatchdog() {
  _ = tarwinWatchdogExtend()
}

/// The cause goes into the boot record page, where it is the tail of the
/// kernel's log for the record and where an observer of memory finds it.
@_cdecl("tarwin_panic_platform_publish")
public func panicPlatformPublish(_ cause: UnsafePointer<UInt8>, _ count: Int) {
  guard let state = panicComposition() else { return }
  let capacity = MemoryLayout.size(ofValue: state.pointee.cause)
  let kept = min(max(count, 0), capacity)
  withUnsafeMutableBytes(of: &state.pointee.cause) { bytes in
    var index = 0
    while index < kept {
      bytes[index] = cause[index]
      index += 1
    }
  }
  state.pointee.causeBytes = kept
}

/// Ask processor `cpu` to stop: the architecture's stop interrupt, where the
/// composition starts other processors (Processors.swift). Elsewhere there
/// is none to ask.
@_cdecl("tarwin_panic_platform_request_stop")
public func panicPlatformRequestStop(_ cpu: UInt32) {
  #if arch(arm64)
    // One broadcast reaches every other processor.
    if processorIsOnline(Int(cpu)), Int(cpu) != currentProcessorIndex() { archRequestStop() }
  #elseif arch(riscv64)
    if processorIsOnline(Int(cpu)), Int(cpu) != currentProcessorIndex() {
      archRequestStop(Int(cpu))
    }
  #elseif arch(x86_64)
    // The NMI broadcast reaches every other processor however it masked
    // interrupts; it carries no vector, so no target is named.
    if processorIsOnline(Int(cpu)), Int(cpu) != currentProcessorIndex() { archRequestStop() }
  #endif
}

@_cdecl("tarwin_panic_platform_force_stop")
public func panicPlatformForceStop(_ cpu: UInt32) {}

private struct CapturedProcessors: PanicSnapshots {
  let state: UnsafeMutablePointer<PanicComposition>
  /// The kernel log and trace rings as they stand (Observation.swift).
  let tails: ObservationTails

  var cpuCount: UInt32 { withPanicState { _, area in area.cpuCount } ?? 0 }
  func registerByteCount(cpu: UInt32) -> UInt32 {
    withPanicState { _, area in area.recordRegisterByteCount(cpu: cpu) } ?? 0
  }
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    withPanicState { _, area in area.recordRegisterByte(cpu: cpu, offset: offset) } ?? 0
  }
  func frameCount(cpu: UInt32) -> UInt16 {
    withPanicState { _, area in UInt16(truncatingIfNeeded: area.frameCount(cpu: cpu)) } ?? 0
  }
  func frame(cpu: UInt32, index: UInt16) -> UInt64 {
    withPanicState { _, area in area.frame(cpu: cpu, index: UInt32(index)) } ?? 0
  }
  // A panic before the rings exist has the published cause as its log tail.
  var logBytes: UInt64 { tails.live ? tails.logBytes : UInt64(state.pointee.causeBytes) }
  var traceBytes: UInt64 { tails.traceBytes }
  func logByte(_ offset: UInt64) -> UInt8 {
    guard !tails.live else { return tails.logByte(offset) }
    return withUnsafeBytes(of: &state.pointee.cause) { $0[Int(offset)] }
  }
  func traceByte(_ offset: UInt64) -> UInt8 { tails.traceByte(offset) }
}

/// Write the panic record (§28.4): 0 when no region took it, 1 when the
/// reserved RAM region holds it. No firmware error store is composed, so
/// the record is never mirrored (2).
@_cdecl("tarwin_panic_platform_write_record")
public func panicPlatformWriteRecord(_ cause: UnsafePointer<UInt8>, _ count: Int) -> UInt8 {
  guard let state = panicComposition(), state.pointee.recordBytes != 0,
    let region = UnsafeMutablePointer<UInt8>(bitPattern: UInt(state.pointee.recordAddress)),
    let decoded = PanicCauseEncoding.decode(byteCount: count, { cause[$0] })
  else { return 0 }
  var code = InlineArray<12, UInt8>(repeating: 0)
  decoded.cause.code.spell { index, value in
    if index >= 0 && index < 12 { code[index] = value }
  }
  guard let diagnostic = parseTarwinDiagnosticCode(length: 12, byte: { code[Int($0)] }) else {
    return 0
  }
  // The panic is the kernel log's last entry (§35): the diagnostic, with
  // the program counter and the address the cause names.
  if let report = TarwinDiagnosticReport(
    diagnostic, subject: decoded.cause.pc, detail: decoded.cause.address)
  {
    kernelLog(report)
  }
  let capacity = state.pointee.recordBytes
  let result = capturePanic(
    diagnostic, CapturedProcessors(state: state, tails: ObservationTails()), capacity: capacity,
    put: { offset, value in if offset < capacity { region[Int(offset)] = value } },
    persist: {}, mirrorCommitted: { _ in false })
  switch result {
  case .unavailable: return 0
  case .ramOnly: return 1
  case .ramAndFirmware: return 2
  }
}

/// Kernel dumps belong to debug images with a dump target; this image has none.
@_cdecl("tarwin_panic_platform_write_kernel_dump")
public func panicPlatformWriteKernelDump() -> Bool { false }

/// Warm reset through firmware; returns if firmware refuses. x64 uses the
/// validated ACPI reset register first when the memory stage established
/// one; the architecture's legacy reset sequence remains the fallback.
@_cdecl("tarwin_panic_platform_reset")
public func panicPlatformReset() {
  #if arch(x86_64)
    if let state = panicComposition() {
      switch state.pointee.resetSpace {
      case 1:
        store8(state.pointee.resetAddress, UInt32(state.pointee.resetValue))
      case 2:
        portWrite8(UInt32(state.pointee.resetAddress), UInt32(state.pointee.resetValue))
      default:
        break
      }
    }
  #endif
  archReset()
}

@_cdecl("tarwin_panic_platform_halt")
public func panicPlatformHalt() { stopProcessor() }

/// A kernel fault the exception dispatch could not resume (§30.1).
func panicOnKernelFault(
  frame: UnsafeRawPointer, pc: UInt64, address: UInt64, syndrome: UInt64
) -> Never {
  tarwinPanic(.kernelFault(cpu: UInt32(currentProcessorIndex()), pc: pc, address: address, syndrome: syndrome), context: frame)
}

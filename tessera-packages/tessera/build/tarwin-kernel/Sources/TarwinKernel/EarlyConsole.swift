import KCore
import TarwinBoot
import TarwinImage

// The early console of a debug image (Tarwin §4.2, §6.6): the firmware
// framebuffer tarboot described in the boot information block. Release images
// have none. The console is established once the direct map exists, while the
// memory map is still reachable through the transition window, and lives in
// the unused half of the boot record page. Writes after that need neither the
// memory map nor firmware, so kernel logging and the panic path can use the
// console after every boot service is gone.

/// Offset inside the record page. The record itself is at the page's start;
/// the observer words are at its end. This is storage of the image, not an
/// allocation, and is never given to the page allocator.
private let earlyConsoleOffset: UInt64 = 512

private struct KernelEarlyConsole: ~Copyable {
  let lock: RawSpinLock
  var console: DebugConsole

  init(console: consuming DebugConsole) {
    lock = RawSpinLock()
    self.console = console
  }

  /// Write one line. A writer can be the panic path, a trap handler or an
  /// interrupt that caught another writer on this processor, so the line is
  /// dropped rather than waited for when the console is busy. The lock still
  /// makes simultaneous writers on different processors produce whole glyph
  /// runs rather than overlapping partial characters.
  mutating func writeLine(_ text: StaticString) {
    guard lock.tryLock() else { return }
    defer { lock.unlock() }
    _ = console.write(text)
    _ = console.write("\n")
  }
}

/// True when every byte of `[base, base + bytes)` is inside the direct-map
/// intervals `bootstrapAtVirtualBase` installed from this memory map. The
/// intervals are the same page-rounded, coalesced extents: a framebuffer is
/// never written through a hole merely because the linear direct-map address
/// arithmetic reaches it.
private func framebufferIsDirectlyMapped(
  _ info: BootInfo, map: UnsafeRawPointer, base: UInt64, bytes: UInt64, page: UInt64
) -> Bool {
  guard bytes != 0, base <= UInt64.max - (bytes - 1) else { return false }
  let end = base + bytes
  let mask = page - 1
  var mappedEnd: UInt64 = 0
  var coveredTo = base
  var covering = false
  for index in 0..<Int(info.mapCount) {
    let start = map.loadUnaligned(fromByteOffset: index * 32, as: UInt64.self)
    let length = map.loadUnaligned(fromByteOffset: index * 32 + 8, as: UInt64.self)
    let kind = map.loadUnaligned(fromByteOffset: index * 32 + 16, as: UInt32.self)
    guard length != 0, start <= UInt64.max - length, start + length <= UInt64.max - page
    else { return false }
    // This is the interval calculation of the direct-map loop in
    // Bootstrap.swift, including its page rounding and coalescing rule.
    let from = max(start & ~mask, mappedEnd)
    let to = (start + length + page - 1) & ~mask
    if from >= to { continue }
    if to <= base {
      mappedEnd = to
      continue
    }
    if from >= end { break }
    // A display overlapping memory the page allocator can hand out is not a
    // console: drawing would corrupt an owner, and the owner would corrupt
    // the display. tarboot reserves a chain framebuffer; a handoff that did
    // not is not one this console may use.
    guard kind != 0 else { return false }
    if !covering {
      guard from <= base else { return false }
      covering = true
    } else if from > coveredTo {
      return false
    }
    coveredTo = max(coveredTo, to)
    if coveredTo >= end { return true }
    mappedEnd = to
  }
  return false
}

/// Establish the console when this is a debug image and tarboot described a
/// framebuffer whose aperture the memory map covers. Absence of a display is
/// not a boot failure; false is reserved for kernel storage invariants.
func establishEarlyConsole(
  info: BootInfo, map: UnsafeRawPointer, layout: KernelStartupLayout,
  record: UnsafeMutablePointer<BootRecord>, page: UInt64
) -> Bool {
  record.pointee.earlyConsole = 0
  guard info.security & 2 != 0, let framebuffer = describedFramebuffer(info) else { return true }
  let bytes = UInt64(framebuffer.mode.byteCount)
  guard framebufferIsDirectlyMapped(info, map: map, base: framebuffer.base, bytes: bytes, page: page),
    framebuffer.base <= UInt64.max - (bytes - 1),
    framebuffer.base + bytes <= layout.directMapBytes,
    let virtual = layout.directMapAddress(physical: framebuffer.base),
    let base = UnsafeMutableRawPointer(bitPattern: UInt(virtual))
  else { return true }

  guard MemoryLayout<BootRecord>.stride < Int(earlyConsoleOffset),
    Int(earlyConsoleOffset) + MemoryLayout<KernelEarlyConsole>.stride < Int(bootStageWordOffset),
    let storage = UnsafeMutableRawPointer(bitPattern: UInt(UInt64(UInt(bitPattern: record)) + earlyConsoleOffset))
  else { return false }
  let mapped = UnsafeMutableRawBufferPointer(start: base, count: framebuffer.mode.byteCount)
  guard let console = DebugConsole(mapped: mapped, mode: framebuffer.mode, debugImage: true)
  else { return true }
  let state = storage.bindMemory(to: KernelEarlyConsole.self, capacity: 1)
  state.initialize(to: KernelEarlyConsole(console: console))
  record.pointee.earlyConsole = UInt64(UInt(bitPattern: state))
  return true
}

/// Write a line to the early console when this boot has one. Safe before the
/// console exists (the line is dropped) and in interrupt or panic context:
/// the writer takes no memory-management lock and allocates nothing.
func earlyConsoleWriteLine(_ text: StaticString) {
  guard let record = UnsafeMutablePointer<BootRecord>(bitPattern: UInt(bootStorage().record)),
    record.pointee.earlyConsole != 0,
    let state = UnsafeMutablePointer<KernelEarlyConsole>(bitPattern: UInt(record.pointee.earlyConsole))
  else { return }
  state.pointee.writeLine(text)
}

import TarwinTime
import TarwinTimeDeep

// Instantiate the tickless composition and every architecture timer binding
// with heap allocation disabled. The architectural externs are not linked or
// run here; this file is where the Embedded compiler proves the generic
// composition and the target-specific branches.

@_extern(c, "deep_check_counter") func deepCheckCounter() -> UInt64
@_extern(c, "deep_check_program") func deepCheckProgram(_ counter: UInt64) -> Bool
@_extern(c, "deep_check_cancel") func deepCheckCancel()

struct DeepCheckHardware: DeepDeadlineTimerHardware {
  mutating func readCounter() -> UInt64 { deepCheckCounter() }
  mutating func programDeadline(_ counter: UInt64) -> Bool { deepCheckProgram(counter) }
  mutating func cancelDeadline() { deepCheckCancel() }
}

// Invariant: `memory` is pinned backing for `slotCount` deadline slots,
// exclusively held for the center this compile-time instance represents.
public func checkDeepTimekeepingInstance(
  _ memory: UnsafeMutableRawPointer, _ slotCount: Int, _ clocks: UnsafePointer<SystemClocks>
) -> UInt64 {
  let start = unsafe memory.bindMemory(to: DeepDeadlineSlot.self, capacity: slotCount)
  let slots = unsafe UnsafeMutableBufferPointer(start: start, count: slotCount)
  for index in slots.indices { unsafe slots.initializeElement(at: index, to: DeepDeadlineSlot()) }
  guard let center = unsafe DeepDeadlineCenter(storage: slots, identity: 1) else { return 0 }
  let clock = unsafe clocks.pointee
  var hardware = DeepCheckHardware()
  var cpu = DeepTicklessCPU()
  var seen: UInt64 = 1
  switch cpu.replan(clock: clock, center: center, hardware: &hardware) {
  case .idle(let cancelled, let uncertain):
    seen += cancelled ? 2 : 0
    seen += uncertain ? 4 : 0
  case .fireNow:
    seen += 8
  case .armed(let counter, let changed, let uncertain):
    seen += counter & 1
    seen += changed ? 16 : 0
    seen += uncertain ? 32 : 0
  case .unavailable(let boot):
    seen += boot & 1
  case .clockUnreadable:
    seen += 64
  case .programmingRefused(let counter):
    seen += counter & 1
  }
  cpu.noteComparatorFired()
  cpu.noteHardwareLost()
  if cpu.disarm(hardware: &hardware) { seen += 128 }

  #if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
    var physical = DeepArmPhysicalDeadlineHardware()
    seen &+= physical.readCounter() & 1
    if physical.programDeadline(seen) { seen += 256 }
    physical.cancelDeadline()
    var virtual = DeepArmVirtualDeadlineHardware()
    seen &+= virtual.readCounter() & 1
    if virtual.programDeadline(seen) { seen += 512 }
    virtual.cancelDeadline()
  #elseif arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
    var tsc = DeepX64TscDeadlineHardware()
    seen &+= tsc.readCounter() & 1
    if tsc.programDeadline(max(seen, 1)) { seen += 256 }
    tsc.cancelDeadline()
  #elseif arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
    if var sstc = DeepRvSstcDeadlineHardware(hartHz: 10_000_000, clockFrequency: 10_000_000) {
      seen &+= sstc.readCounter() & 1
      if sstc.programDeadline(seen) { seen += 256 }
      sstc.cancelDeadline()
    }
  #endif
  if center.count == 0 { seen += 1_024 }
  return seen
}

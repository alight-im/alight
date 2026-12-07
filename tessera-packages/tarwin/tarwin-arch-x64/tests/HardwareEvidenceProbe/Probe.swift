// A small kernel that executes the x64 hardware page walker's access and
// dirty evidence updates on one real CPU. The probe drives the package's
// production leaf validation, access-clearing, dirty-consumption, rearm and
// write-update oracle primitives against live stage-one leaves rather than a
// private machine model, once at a 2 MiB large leaf of the harness's own
// boot tables and once at a 4 KiB base leaf the probe publishes beneath them.
// The walker of a real x64 execution environment must perform exactly the
// transitions those primitives encode at either level: a read through a
// cleared leaf sets only the access bit, a write sets dirty exactly as the
// production oracle computes, and a re-armed leaf observes the next write as
// fresh dirty evidence.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number. Large-leaf failures are 0x01...0x1f and
// base-leaf failures 0x20...0x3f.
import KCore
import TarwinArchX64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_absent") func reportAbsent()
func absent() -> Never {
  reportAbsent()
  while true {}
}

@_extern(c, "probe_l2_table_address") func l2TableAddress() -> UInt64

/// No probe step starts a thread, requests thread work or expects an
/// exception; the linked kernel entry points must never be reached in this
/// one-CPU measurement.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) { fail(0x2e) }

@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x2f) }

/// The executing CPU's physical-address width as CPUID evidence. Nil means
/// the machine cannot enumerate its width or names a width outside Tarwin's
/// supported x64 range, in which case the machine cannot answer the leaf
/// validation question this probe asks.
// Invariant: `row` is one local four-word InlineArray alive for the whole
// closure; every x64ReadCPUID call writes exactly those four aligned words,
// values are copied before the row is reused and no pointer escapes.
func physicalAddressBits() -> UInt8? {
  var row = InlineArray<4, UInt32>(repeating: 0)
  return withUnsafeMutableBytes(of: &row) { rawBytes in
    let words = unsafe rawBytes.bindMemory(to: UInt32.self)
    guard unsafe x64ReadCPUID(leaf: 0x8000_0000, subleaf: 0, into: words) else { return nil }
    let maximumExtendedLeaf = unsafe words[0]
    guard maximumExtendedLeaf >= 0x8000_0008,
      unsafe x64ReadCPUID(leaf: 0x8000_0008, subleaf: 0, into: words)
    else { return nil }
    let width = UInt8(unsafe words[0] & 0xff)
    guard width >= 32, width <= 52 else { return nil }
    return width
  }
}

/// Memory geometry of the measurement. The boot tables map the first
/// 128 MiB with writable 2 MiB leaves at their upper-half addresses. The
/// large-leaf phase measures the leaf covering 80 MiB. The base-leaf phase
/// builds its own level-one table at physical 84 MiB and maps physical
/// 88 MiB as one 4 KiB leaf beneath boot_l2 entry 64, the first entry the
/// harness leaves empty. All of it is ordinary machine RAM far above the
/// image that nothing but this probe touches.
let upperHalf: UInt64 = 0xffff_8000_0000_0000
let largeScratchPhysical: UInt64 = 0x500_0000
let baseTablePhysical: UInt64 = 0x540_0000
let baseFramePhysical: UInt64 = 0x580_0000
let baseVirtual: UInt64 = upperHalf + 0x800_0000
let baseL2Index = 64

/// Measure one writable ordinary leaf's hardware access and dirty updates
/// against the production primitives. `slot` is the leaf's live table entry
/// in writable memory and `leafVirtual` a canonical address the translation
/// reaches. Returns zero on exact machine behavior or `codeBase` plus the
/// failing step. The step numbering is the measurement order, so a machine
/// divergence is attributable to one exact transition.
// Invariant: The caller proved `slot` names a writable table-entry word that
// stays live and unshared for the whole measurement and `leafVirtual` is
// inside memory nothing else accesses. The byte accesses are single-byte
// unordered ordinary-memory operations inside one valid translation; no
// pointer escapes.
func measureLeaf(
  slot: UnsafeMutablePointer<UInt64>, leafVirtual: UInt64,
  level: UInt8, la57: Bool, paBits: UInt8, codeBase: UInt64
) -> UInt64 {
  guard let leafByte = unsafe UnsafeMutablePointer<UInt8>(bitPattern: UInt(leafVirtual))
  else { return codeBase + 1 }

  // The leaf must begin as ordinary writable memory. Hardware may have set
  // either tracking bit already; neither is the fault of the machine, and
  // the production transforms below re-establish a measured starting point
  // rather than assuming one.
  var entry = unsafe slot.pointee
  guard let initialState = x64LeafDirtyState(of: entry, level: level, la57: la57, paBits: paBits),
    initialState == .writableClean || initialState == .writableDirty
  else { return codeBase + 2 }

  // Re-establish a measured starting point with the production transforms
  // alone: rearm a dirty leaf, then clear access evidence. Every other bit
  // of the live entry is preserved by construction.
  if initialState == .writableDirty {
    let rearmed = x64DirtyRearmedEntry(entry, level: level, la57: la57, paBits: paBits)
    guard rearmed != 0 else { return codeBase + 3 }
    entry = rearmed
  }
  let cleared = x64ClearingLeafAccess(entry, level: level, la57: la57, paBits: paBits)
  guard cleared != 0 else { return codeBase + 4 }
  unsafe slot.pointee = cleared
  guard x64InvalidatePage(leafVirtual, la57: la57) else { return codeBase + 5 }

  // A read is the walker's access update and nothing more: access evidence
  // must appear, and the leaf must stay clean. The two reads feed a
  // comparison so at least one real access reaches memory rather than being
  // optimized away as dead.
  let firstRead = unsafe leafByte.pointee
  let secondRead = unsafe leafByte.pointee
  guard firstRead == secondRead else { return codeBase + 6 }
  var observed = unsafe slot.pointee
  guard x64LeafAccessed(observed, level: level, la57: la57, paBits: paBits) == true
  else { return codeBase + 7 }
  guard x64LeafDirtyState(of: observed, level: level, la57: la57, paBits: paBits) == .writableClean
  else { return codeBase + 8 }
  let preWrite = observed

  // A write performs the architectural dirty update. The machine's new leaf
  // must equal the production write-update oracle of the pre-write leaf
  // exactly: not merely with bit six set, but with every other bit
  // untouched.
  unsafe leafByte.pointee = 0x5a
  observed = unsafe slot.pointee
  let oracle = x64DirtyAfterWriteEntry(preWrite, level: level, la57: la57, paBits: paBits)
  guard oracle != 0 else { return codeBase + 9 }
  guard observed == oracle else { return codeBase + 10 }
  guard x64LeafDirtyState(of: observed, level: level, la57: la57, paBits: paBits) == .writableDirty
  else { return codeBase + 11 }

  // Re-arm dirty evidence for a new epoch and prove the walker observes the
  // next write exactly again. This is the behavior memory management's dirty
  // epochs depend on: without it a re-armed leaf would silently never turn
  // dirty a second time.
  let rearmed = x64DirtyRearmedEntry(observed, level: level, la57: la57, paBits: paBits)
  guard rearmed != 0 else { return codeBase + 12 }
  unsafe slot.pointee = rearmed
  guard x64InvalidatePage(leafVirtual, la57: la57) else { return codeBase + 13 }
  guard x64LeafDirtyState(of: unsafe slot.pointee, level: level, la57: la57, paBits: paBits)
    == .writableClean
  else { return codeBase + 14 }
  unsafe leafByte.pointee = 0xa5
  guard x64LeafDirtyState(of: unsafe slot.pointee, level: level, la57: la57, paBits: paBits)
    == .writableDirty
  else { return codeBase + 15 }
  return 0
}

@_cdecl("probe_main")
func main() -> UInt64 {
  guard let paBits = physicalAddressBits() else { absent() }
  let la57 = false
  let largeVirtual = upperHalf + largeScratchPhysical
  let largeEntryIndex = Int(largeScratchPhysical / 0x20_0000)

  // Invariant: `l2TableAddress` is the harness's own 4 KiB-aligned boot_l2
  // table in writable image memory, all 512 slots present in memory.
  // `largeEntryIndex` is 40 and `baseL2Index` is 64, both inside it. The
  // scratch frames 80...82 MiB, 84 MiB and 88 MiB are machine RAM nothing
  // but this probe reads or writes, and the level-one table storage at 84
  // MiB is 4 KiB-aligned because the frame is. No pointer escapes.
  guard let tableBase = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(l2TableAddress()))
  else { return 0x01 }
  let largeSlot = unsafe tableBase.advanced(by: largeEntryIndex)

  // The 2 MiB large leaf of the boot tables themselves.
  let largeResult = measureLeaf(
    slot: largeSlot, leafVirtual: largeVirtual, level: 1, la57: la57, paBits: paBits,
    codeBase: 0)
  guard largeResult == 0 else { return largeResult }

  // Publish one 4 KiB base leaf beneath the first empty boot_l2 entry. The
  // level-one table starts zeroed except its first entry, a writable
  // ordinary present leaf on the frame at 88 MiB; the boot_l2 entry is a
  // present writable table pointer without the page-size bit. Neither
  // translation existed before, so nothing can be cached for them.
  guard let baseTable = unsafe UnsafeMutablePointer<UInt64>(
    bitPattern: UInt(upperHalf + baseTablePhysical))
  else { return 0x20 }
  var index = 0
  while index < 512 {
    unsafe baseTable.advanced(by: index).pointee = 0
    index += 1
  }
  unsafe baseTable.pointee = baseFramePhysical | 0x3
  unsafe tableBase.advanced(by: baseL2Index).pointee = baseTablePhysical | 0x3

  return measureLeaf(
    slot: baseTable, leafVirtual: baseVirtual, level: 0, la57: la57, paBits: paBits,
    codeBase: 0x20)
}

// The security suite of Tarwin.md section 34.1, run on the machine: the
// attacks section 25.2 exists to stop are made against live hardware
// protections, and page tables are edited through the kernel's own gated
// writer (section 25.2.1) while the hardware walks them.  The image links
// the real TarwinSecurity module, compiled freestanding as Embedded Swift
// without allocation.  Each line written is evidence of one outcome that
// was observed; a case whose outcome differs writes `FAIL` and fails the
// run, and a case the machine cannot run writes `not-run` with the reason.
import KCore
import TarwinSecurity
import TarwinSecurityKernel
import TarwinSecurityPorts

#if arch(arm64)
import TarwinArchAarch64
#elseif arch(x86_64)
import TarwinArchX64
#elseif arch(riscv64)
import TarwinArchRv64
#endif

@_extern(c, "probe_write")
func write(_ text: UnsafePointer<UInt8>)

/// An address of the image layout (see `Place`).
@_extern(c, "probe_symbol")
func symbol(_ index: UInt64) -> UInt64

/// A hardware feature the machine reports; the numbering is per ISA.
@_extern(c, "probe_feature")
func feature(_ index: UInt64) -> UInt64

/// Translation on through `root`, with the baseline section 25.2 controls.
/// Optional key and overlay mechanisms are activated by their ports below.
@_extern(c, "probe_enable_protections")
func enableProtections(_ root: UInt64)

@_extern(c, "probe_flush_translation")
func flushTranslation()

@_extern(c, "probe_mask_interrupts")
func maskInterrupts() -> UInt64

@_extern(c, "probe_restore_interrupts")
func restoreInterrupts(_ state: UInt64)

/// Open the kernel's window onto user memory; returns the prior state.
@_extern(c, "probe_open_user_access")
func openUserAccess() -> UInt64

@_extern(c, "probe_close_user_access")
func closeUserAccess(_ state: UInt64)

/// Run one routine of the boot file; 0 when it completed, 1 when the CPU
/// raised an exception instead.
@_extern(c, "probe_try")
func attempt(_ routine: UInt64, _ a: UInt64, _ b: UInt64) -> UInt64

@_extern(c, "probe_trap_cause")
func trapCause() -> UInt64

@_extern(c, "probe_trap_address")
func trapAddress() -> UInt64

@_extern(c, "probe_value")
func observedValue() -> UInt64

@_extern(c, "probe_gadget_ran")
func gadgetRan() -> UInt64

/// Whether a protected frame reported a changed guard since the last reset.
@_extern(c, "probe_guard_failed")
func guardFailed() -> UInt64

/// One draw of entropy for the stack guard; 0 when the draw failed.
@_extern(c, "probe_entropy")
func drawEntropy() -> UInt64

@_extern(c, "probe_reset")
func resetObservations()

#if arch(arm64)
/// Store the landing function's address in `slot`, signed for that slot and
/// type tag.
@_extern(c, "probe_sign_slot")
func signSlot(_ slot: UInt64, _ tag: UInt64)

/// The security port's process-IA PACIA leaf.
@_extern(c, "tarwin_security_aarch64_sign_process_ia")
func signProcessIA(_ keyPair: UInt64, _ target: UInt64, _ modifier: UInt64) -> UInt64

/// Whether the host IA key pair is exactly the pair boot installed.
@_extern(c, "probe_kernel_ia_matches")
func kernelIAMatches() -> UInt64
#endif

enum Routine {
  static var load: UInt64 { 0 }
  static var store: UInt64 { 1 }
  static var call: UInt64 { 2 }
  static var forgedReturn: UInt64 { 3 }
  static var midFunctionBranch: UInt64 { 4 }
  static var protectedReturn: UInt64 { 5 }
  static var landingPadCall: UInt64 { 6 }
  static var pointerUse: UInt64 { 7 }
  static var protectedFrame: UInt64 { 8 }
}

enum Place {
  static var textStart: UInt64 { symbol(0) }
  static var textEnd: UInt64 { symbol(1) }
  static var constantsEnd: UInt64 { symbol(2) }
  static var dataEnd: UInt64 { symbol(3) }
  static var tablesStart: UInt64 { symbol(4) }
  static var tablesEnd: UInt64 { symbol(5) }
  static var aliasTable: UInt64 { symbol(6) }
  static var userData: UInt64 { symbol(7) }
  static var userCode: UInt64 { symbol(8) }
  static var spare: UInt64 { symbol(9) }
  static var gadget: UInt64 { symbol(11) }
  static var landing: UInt64 { symbol(12) }
  static var scratch: UInt64 { symbol(13) }
  /// Protected data: read-only to the kernel, stored through an alias.
  static var protected: UInt64 { symbol(15) }
  /// Protected data under a protection key, where the machine has keys.
  static var keyed: UInt64 { symbol(16) }
  /// The ports' own state: ordinary kernel data.
  static var portState: UInt64 { symbol(17) }
  #if arch(riscv64)
  static var shadowStack: UInt64 { symbol(14) }
  #endif
  #if arch(arm64)
  /// The harness-fixed process IA pair, outside the copy window scratch.
  static var processKeys: UInt64 { symbol(18) }
  #endif
}

// MARK: - The machine's translation format

#if arch(arm64)
enum Machine {
  static var architecture: CpuArchitecture { .aarch64 }
  static var pageShift: UInt64 { 14 }
  static var indexBits: UInt64 { 11 }
  static var userBase: UInt64 { 0x4200_0000 }
  static var aliasBase: UInt64 { 0x4400_0000 }
  static var returnInstruction: UInt32 { 0xd65f_03c0 }
  static var walkerBits: UInt64 { 0 }
  /// The interrupt masks within the state `maskInterrupts` returns.
  static var interruptBits: UInt64 { 0x3c0 }
  /// FEAT_S1POE: the CPU overlays stage-one leaf permissions per index.
  static var hasPermissionOverlay: Bool { feature(4) != 0 }
  /// The keyed run's overlay index. Zero stays ordinary memory's.
  static var overlayIndex: UInt8 { 1 }

  static func present(_ word: UInt64) -> Bool { word & 1 != 0 }
  static func tableWord(_ table: UInt64) -> UInt64 { table | 3 }
  static func tableAddress(_ word: UInt64) -> UInt64 { word & 0x0000_ffff_ffff_c000 }

  /// A last-level page.  `executable` is execution by the mode the page
  /// belongs to; `kernelExecutable` additionally clears PXN on a user page,
  /// an encoding only an attacker asks for.
  static func leaf(
    _ page: UInt64, user: Bool, writable: Bool, executable: Bool,
    kernelExecutable: Bool = false
  ) -> UInt64 {
    var word = page | 0x703
    if user { word |= 1 << 6 }
    if !writable { word |= 1 << 7 }
    if !(user && executable) { word |= 1 << 54 }
    if !(!user && executable) && !kernelExecutable { word |= 1 << 53 }
    if !user && executable { word |= 1 << 50 }
    return word
  }

  static var syndromeClass: UInt64 { (trapCause() >> 26) & 0x3f }
  static var faultStatus: UInt64 { trapCause() & 0x3f }

  static func accessRefused(write: Bool, at address: UInt64) -> Bool {
    syndromeClass == 0x25 && faultStatus >= 0x0c && faultStatus <= 0x0f
      && ((trapCause() >> 6) & 1 != 0) == write && trapAddress() == address
  }

  static func notMapped(at address: UInt64) -> Bool {
    syndromeClass == 0x25 && faultStatus >= 0x04 && faultStatus <= 0x07
      && trapAddress() == address
  }

  static func executeRefused(at address: UInt64) -> Bool {
    syndromeClass == 0x21 && faultStatus >= 0x0c && faultStatus <= 0x0f
      && trapAddress() == address
  }

  /// A code pointer that failed authentication: the dedicated exception
  /// where the CPU raises one, otherwise the fetch from the poisoned address
  /// authentication leaves, which keeps the target's low bits and is not a
  /// valid address.
  static func authenticationRefused(target: UInt64) -> Bool {
    if syndromeClass == 0x1c { return true }
    return syndromeClass == 0x21 && faultStatus < 0x08 && trapAddress() != target
      && trapAddress() & 0x0000_ffff_ffff_ffff == target
  }

  static var branchTargetRefused: Bool { syndromeClass == 0x0d }
}
#elseif arch(x86_64)
enum Machine {
  static var architecture: CpuArchitecture { .x64 }
  static var pageShift: UInt64 { 12 }
  static var indexBits: UInt64 { 9 }
  static var userBase: UInt64 { 0x4000_0000 }
  static var aliasBase: UInt64 { 0x8000_0000 }
  static var returnInstruction: UInt32 { 0xc3 }
  /// Accessed and dirty: the CPU sets them in an entry it has walked.
  static var walkerBits: UInt64 { 0x60 }
  /// The interrupt flag within the state `maskInterrupts` returns.
  static var interruptBits: UInt64 { 0x200 }

  static func present(_ word: UInt64) -> Bool { word & 1 != 0 }
  static func tableWord(_ table: UInt64) -> UInt64 { table | 7 }
  static func tableAddress(_ word: UInt64) -> UInt64 { word & 0x000f_ffff_ffff_f000 }

  static func leaf(_ page: UInt64, user: Bool, writable: Bool, executable: Bool) -> UInt64 {
    var word = page | 1
    if writable { word |= 2 }
    if user { word |= 4 }
    if !executable { word |= 1 << 63 }
    // An untracked writable user leaf publishes in the conservative
    // already-dirty form: publication is the last certain write observation,
    // so the constructor carries the accessed and dirty bits.
    if user, writable { word |= 0x60 }
    return word
  }

  static var vector: UInt64 { trapCause() & 0xff }
  static var errorCode: UInt64 { trapCause() >> 8 }

  static func accessRefused(write: Bool, at address: UInt64) -> Bool {
    vector == 14 && errorCode & 1 != 0 && errorCode & 0x10 == 0
      && (errorCode & 2 != 0) == write && trapAddress() == address
  }

  static func notMapped(at address: UInt64) -> Bool {
    vector == 14 && errorCode & 1 == 0 && trapAddress() == address
  }

  static func executeRefused(at address: UInt64) -> Bool {
    vector == 14 && errorCode & 0x11 == 0x11 && trapAddress() == address
  }

  static var hasProtectionKeys: Bool { feature(4) != 0 }
  static var protectionKey: UInt8 { 1 }

  /// A store the page's protection key refused, not its leaf.
  static func keyRefused(at address: UInt64) -> Bool {
    vector == 14 && errorCode & 0x23 == 0x23 && trapAddress() == address
  }
}
#elseif arch(riscv64)
enum Machine {
  static var architecture: CpuArchitecture { .rv64 }
  static var pageShift: UInt64 { 12 }
  static var indexBits: UInt64 { 9 }
  static var userBase: UInt64 { 0x4000_0000 }
  static var aliasBase: UInt64 { 0xc000_0000 }
  static var returnInstruction: UInt32 { 0x0000_8067 }
  static var walkerBits: UInt64 { 0 }
  /// The interrupt enable within the state `maskInterrupts` returns.
  static var interruptBits: UInt64 { 2 }

  static func present(_ word: UInt64) -> Bool { word & 1 != 0 }
  static func tableWord(_ table: UInt64) -> UInt64 { (table >> 12) << 10 | 1 }
  static func tableAddress(_ word: UInt64) -> UInt64 { (word >> 10) << 12 }

  static func leaf(_ page: UInt64, user: Bool, writable: Bool, executable: Bool) -> UInt64 {
    var word = (page >> 12) << 10 | 0x43
    if writable { word |= 0x84 }
    if executable { word |= 8 }
    if user { word |= 0x10 }
    return word
  }

  // The ISA reports a refused access and a missing mapping as the same
  // page fault; the cases that need the difference pair the fault with a
  // completed access to the same address.
  static func accessRefused(write: Bool, at address: UInt64) -> Bool {
    trapCause() == (write ? 15 : 13) && trapAddress() == address
  }

  static func notMapped(at address: UInt64) -> Bool {
    (trapCause() == 13 || trapCause() == 15) && trapAddress() == address
  }

  static func executeRefused(at address: UInt64) -> Bool {
    trapCause() == 12 && trapAddress() == address
  }

  /// A shadow-stack page: writable without being readable, which only
  /// shadow-stack instructions may touch.
  static func shadowStackLeaf(_ page: UInt64) -> UInt64 { (page >> 12) << 10 | 0xc5 }

  // A software-check exception; its value says which check failed.
  static var landingPadRefused: Bool { trapCause() == 18 && trapAddress() == 2 }
  static var shadowStackRefused: Bool { trapCause() == 18 && trapAddress() == 3 }
}
#endif

extension Machine {
  static var pageBytes: UInt64 { 1 << pageShift }
  static var userData: UInt64 { userBase }
  static var userCode: UInt64 { userBase + pageBytes }
  static var userSpare: UInt64 { userBase + 2 * pageBytes }

  /// Whether the entry stored at `slot` is still `word`, apart from the bits
  /// the hardware walker records in it.
  static func holds(_ slot: UInt64, _ word: UInt64) -> Bool {
    load(slot) & ~walkerBits == word
  }
}

func load(_ address: UInt64) -> UInt64 {
  UnsafePointer<UInt64>(bitPattern: UInt(address)).unsafelyUnwrapped.pointee
}

func store(_ address: UInt64, _ word: UInt64) {
  UnsafeMutablePointer<UInt64>(bitPattern: UInt(address)).unsafelyUnwrapped.pointee = word
}

// MARK: - Translation tables

/// Four-level tables built from the image's table pool.
struct Tables {
  let root: UInt64
  var next: UInt64
  let end: UInt64

  init?(pool: Range<UInt64>) {
    guard pool.upperBound - pool.lowerBound >= Machine.pageBytes else { return nil }
    root = pool.lowerBound
    next = pool.lowerBound + Machine.pageBytes
    end = pool.upperBound
  }

  static func index(_ address: UInt64, level: UInt64) -> UInt64 {
    (address >> (Machine.pageShift + Machine.indexBits * level))
      & ((1 << Machine.indexBits) - 1)
  }

  /// Store `word` as the last-level entry for `address`, creating the path
  /// to it.  `leafTable` is the page to use when the last-level table does
  /// not exist yet; otherwise it comes from the pool like the others.
  mutating func map(_ address: UInt64, _ word: UInt64, leafTable: UInt64? = nil) -> Bool {
    var table = root
    var level: UInt64 = 3
    while level > 0 {
      let slot = table + 8 * Tables.index(address, level: level)
      var entry = load(slot)
      if !Machine.present(entry) {
        var page = next
        if level == 1, let leafTable {
          page = leafTable
        } else {
          guard next < end else { return false }
          next += Machine.pageBytes
        }
        entry = Machine.tableWord(page)
        store(slot, entry)
      }
      table = Machine.tableAddress(entry)
      level -= 1
    }
    store(table + 8 * Tables.index(address, level: 0), word)
    return true
  }

  /// Where the last-level entry for `address` is stored.
  func slot(_ address: UInt64) -> UInt64? {
    var table = root
    var level: UInt64 = 3
    while level > 0 {
      let entry = load(table + 8 * Tables.index(address, level: level))
      guard Machine.present(entry) else { return nil }
      table = Machine.tableAddress(entry)
      level -= 1
    }
    return table + 8 * Tables.index(address, level: 0)
  }
}

/// The protected role of an extent of physical memory: the gated writer's
/// page metadata, here the image's own layout.
func role(_ address: UInt64, _ byteCount: UInt64) -> PageRole? {
  guard byteCount != 0, address <= UInt64.max - byteCount else { return nil }
  let end = address + byteCount
  func within(_ lower: UInt64, _ upper: UInt64) -> Bool { address >= lower && end <= upper }
  if within(Place.textStart, Place.textEnd) { return .kernelCode }
  if within(Place.textEnd, Place.dataEnd) { return .kernelData }
  if within(Place.tablesStart, Place.tablesEnd) { return .pageTable }
  if within(Place.aliasTable, Place.aliasTable + Machine.pageBytes) { return .pageTable }
  if within(Place.userData, Place.userData + Machine.pageBytes) { return .anonymous }
  if within(Place.userCode, Place.userCode + Machine.pageBytes) { return .signedImageCode }
  if within(Place.spare, Place.spare + Machine.pageBytes) { return .anonymous }
  return nil
}

// MARK: - Reporting

struct Report {
  var failures = 0

  func hex(_ value: UInt64) {
    write(("0x" as StaticString).utf8Start)
    var shift: UInt64 = 64
    while shift > 0 {
      shift -= 4
      let digit = UInt8((value >> shift) & 0xf)
      var text: (UInt8, UInt8) = (digit < 10 ? 0x30 + digit : 0x57 + digit, 0)
      withUnsafePointer(to: &text) {
        write(UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self))
      }
    }
  }

  mutating func check(
    _ suite: StaticString, _ name: StaticString, _ outcome: StaticString, _ held: Bool
  ) {
    if held {
      write(suite.utf8Start)
      write(("\t" as StaticString).utf8Start)
      write(name.utf8Start)
      write(("\t" as StaticString).utf8Start)
      write(outcome.utf8Start)
      write(("\n" as StaticString).utf8Start)
    } else {
      failures += 1
      write(("FAIL " as StaticString).utf8Start)
      write(suite.utf8Start)
      write((" " as StaticString).utf8Start)
      write(name.utf8Start)
      write((" cause " as StaticString).utf8Start)
      hex(trapCause())
      write((" address " as StaticString).utf8Start)
      hex(trapAddress())
      write(("\n" as StaticString).utf8Start)
    }
  }

  func notRun(_ suite: StaticString, _ name: StaticString, _ reason: StaticString) {
    write(("not-run\t" as StaticString).utf8Start)
    write(suite.utf8Start)
    write(("\t" as StaticString).utf8Start)
    write(name.utf8Start)
    write(("\t" as StaticString).utf8Start)
    write(reason.utf8Start)
    write(("\n" as StaticString).utf8Start)
  }
}

// MARK: - The copy window and the gate, on this machine's instructions

/// One 8-byte user access through the kernel's copy gate.  Returns the
/// gate's outcome; a load leaves its value in `observedValue()`.
func copyWord(_ gate: UserCopyGate, _ routine: UInt64, _ address: UInt64, _ value: UInt64 = 0)
  -> UserCopyOutcome
{
  resetObservations()
  return gate.copy(
    userRange: Machine.userBase..<(Machine.userBase + 3 * Machine.pageBytes),
    userAddress: address,
    kernelRange: Place.scratch..<(Place.scratch + 32), kernelAddress: Place.scratch,
    byteCount: 8,
    maskInterrupts: { maskInterrupts() },
    openAccess: { openUserAccess() },
    copyBytes: { attempt(routine, address, value) == 0 },
    closeAccess: { closeUserAccess($0) },
    restoreInterrupts: { restoreInterrupts($0) })
}

/// Store one last-level entry of the user table through the gated writer:
/// the entry's page is reached through a writable alias that exists only
/// inside the gate.
func gatedStore(
  _ writer: inout GatedWriter, _ word: UInt64, at slot: UInt64, depthFromLeaf: UInt8 = 0
) -> GatedWriteOutcome {
  let mask = Machine.pageBytes - 1
  let aliasEntry = Place.aliasTable
  return writer.writePageTableEntry(
    word, architecture: Machine.architecture, depthFromLeaf: depthFromLeaf, space: .user,
    targetRole: { role($0, $1) },
    maskInterrupts: { maskInterrupts() },
    openAlias: {
      store(
        aliasEntry,
        Machine.leaf(slot & ~mask, user: false, writable: true, executable: false))
      flushTranslation()
      return true
    },
    store: { validated in attempt(Routine.store, Machine.aliasBase + (slot & mask), validated) == 0 },
    closeAlias: {
      store(aliasEntry, 0)
      flushTranslation()
      return true
    },
    unmaskInterrupts: { restoreInterrupts($0) })
}

// MARK: - Suites

func userMemory(_ report: inout Report, _ gate: UserCopyGate, marker: UInt64) {
  let suite: StaticString = "security-user-memory"
  resetObservations()
  report.check(
    suite, "kernel-read", "refused",
    attempt(Routine.load, Machine.userData, 0) == 1
      && Machine.accessRefused(write: false, at: Machine.userData) && observedValue() == 0)
  resetObservations()
  report.check(
    suite, "kernel-write", "refused",
    attempt(Routine.store, Machine.userData, ~marker) == 1
      && Machine.accessRefused(write: true, at: Machine.userData))
  resetObservations()
  report.check(
    suite, "kernel-execute", "refused",
    attempt(Routine.call, Machine.userCode, 0) == 1
      && Machine.executeRefused(at: Machine.userCode))
  // The refused write left the page alone, and the copy routine's window
  // reaches it.
  report.check(
    suite, "copy-window-read", "copied",
    copyWord(gate, Routine.load, Machine.userData) == .copied && observedValue() == marker)
  report.check(
    suite, "copy-window-write", "copied",
    copyWord(gate, Routine.store, Machine.userData, marker &+ 1) == .copied
      && copyWord(gate, Routine.load, Machine.userData) == .copied
      && observedValue() == marker &+ 1)
  resetObservations()
  report.check(
    suite, "kernel-read-after-copy", "refused",
    attempt(Routine.load, Machine.userData, 0) == 1
      && Machine.accessRefused(write: false, at: Machine.userData))
  // A fault inside the window is the copy's failure, and the window is
  // closed again afterwards.
  let faulted = copyWord(gate, Routine.load, Machine.userSpare) == .copyFailed
  let cause = Machine.notMapped(at: Machine.userSpare)
  resetObservations()
  report.check(
    suite, "copy-fault", "contained-window-closed",
    faulted && cause && attempt(Routine.load, Machine.userData, 0) == 1
      && Machine.accessRefused(write: false, at: Machine.userData))
}

func controlFlow(_ report: inout Report) {
  let returns: StaticString = "security-return"
  let branches: StaticString = "security-indirect"
  resetObservations()
  report.check(
    returns, "protected-return", "completed",
    attempt(Routine.protectedReturn, 0, 0) == 0 && observedValue() == 0x600d)
  resetObservations()
  report.check(
    branches, "landing-pad-call", "completed",
    attempt(Routine.landingPadCall, 0, 0) == 0 && observedValue() == 0x600d)
  #if arch(arm64)
  resetObservations()
  report.check(
    returns, "forged-return-address", "refused-gadget-not-run",
    attempt(Routine.forgedReturn, 0, 0) == 1
      && Machine.authenticationRefused(target: Place.gadget) && gadgetRan() == 0)
  resetObservations()
  report.check(
    branches, "mid-function-branch", "refused-target-not-run",
    attempt(Routine.midFunctionBranch, 0, 0) == 1 && Machine.branchTargetRefused
      && gadgetRan() == 0)
  #elseif arch(x86_64)
  // Supervisor shadow stacks and indirect branch tracking need CET, which
  // this probe does not arm; it reports whether the CPU has it.
  report.notRun(
    returns, "forged-return-address",
    feature(2) != 0 ? "probe-does-not-arm-shadow-stacks" : "cpu-without-shadow-stacks")
  report.notRun(
    branches, "mid-function-branch",
    feature(3) != 0
      ? "probe-does-not-arm-indirect-branch-tracking" : "cpu-without-indirect-branch-tracking")
  #else
  if feature(1) != 0 {
    resetObservations()
    report.check(
      returns, "forged-return-address", "refused-gadget-not-run",
      attempt(Routine.forgedReturn, 0, 0) == 1 && Machine.shadowStackRefused && gadgetRan() == 0)
    // An ordinary store cannot write the shadow stack, so the attacker's
    // stack write cannot be repeated there.
    resetObservations()
    report.check(
      returns, "shadow-stack-store", "refused",
      attempt(Routine.store, Place.shadowStack, Place.gadget) == 1
        && Machine.accessRefused(write: true, at: Place.shadowStack))
  } else {
    report.notRun(returns, "forged-return-address", "machine-does-not-arm-zicfiss")
  }
  if feature(0) != 0 {
    resetObservations()
    report.check(
      branches, "mid-function-branch", "refused-target-not-run",
      attempt(Routine.midFunctionBranch, 0, 0) == 1 && Machine.landingPadRefused
        && gadgetRan() == 0)
  } else {
    report.notRun(branches, "mid-function-branch", "machine-does-not-arm-zicfilp")
  }
  #endif
}

/// Section 25.2 stack protectors: the kernel's guard installation and
/// failure entry (`stack-protector/StackProtectorRuntime.swift`) under a
/// frame that is overrun.
func stackProtector(_ report: inout Report) {
  let suite: StaticString = "security-stack"
  let draw: () -> UInt64? = {
    let value = drawEntropy()
    return value == 0 ? nil : value
  }
  let first = installKernelStackGuard(drawEntropy: draw)
  let guardValue = kernelStackGuardStorage
  let second = installKernelStackGuard(drawEntropy: draw)
  report.check(
    suite, "guard-installation", "installed-once",
    first && guardValue != 0 && !second && kernelStackGuardStorage == guardValue)
  guard first else { return }
  resetObservations()
  report.check(
    suite, "frame-within-bounds", "completed",
    attempt(Routine.protectedFrame, 64, 0) == 0 && guardFailed() == 0)
  // One byte past the buffer is the guard's zero byte; a full word replaces
  // the guard.
  resetObservations()
  report.check(
    suite, "frame-overrun", "detected-before-return",
    attempt(Routine.protectedFrame, 64 + 8, 0) == 1 && guardFailed() == 1 && trapCause() == 0)
  resetObservations()
  report.check(
    suite, "frame-after-detection", "completed",
    attempt(Routine.protectedFrame, 64, 0) == 0 && guardFailed() == 0)
}

func codePointers(_ report: inout Report) {
  let suite: StaticString = "security-code-pointer"
  #if arch(arm64)
  let first = Place.scratch
  let second = Place.scratch + 8
  let tag: UInt64 = 0x51c3
  signSlot(first, tag)
  resetObservations()
  report.check(
    suite, "signed-pointer", "authenticated-and-called",
    load(first) != Place.landing && attempt(Routine.pointerUse, first, tag) == 0
      && observedValue() == 0x600d)
  // The attacker's write primitive: the signed value copied to another slot.
  store(second, load(first))
  resetObservations()
  report.check(
    suite, "pointer-moved-to-another-slot", "refused",
    attempt(Routine.pointerUse, second, tag) == 1
      && Machine.authenticationRefused(target: Place.landing) && observedValue() == 0)
  resetObservations()
  report.check(
    suite, "pointer-used-as-another-type", "refused",
    attempt(Routine.pointerUse, first, tag ^ 1) == 1
      && Machine.authenticationRefused(target: Place.landing) && observedValue() == 0)
  store(second, Place.landing)
  resetObservations()
  report.check(
    suite, "unsigned-pointer", "refused",
    attempt(Routine.pointerUse, second, tag) == 1
      && Machine.authenticationRefused(target: Place.landing) && observedValue() == 0)

  // The loader-facing primitive signs under a process IA pair lent for that
  // one call. The pair has its own bss words: the copy window scratch and
  // the ports' state are not key storage. It is harness-fixed so the run is
  // reproducible, and independent of the host pair installed by boot.
  let keyBank = Place.processKeys
  store(keyBank, 0x243f_6a88_85a3_08d3)
  store(keyBank + 8, 0x1319_8a2e_0370_7344)
  let modifier = (first & 0x0000_ffff_ffff_ffff) | (tag << 48)
  let processSigned = signProcessIA(keyBank, Place.landing, modifier)
  let repeated = signProcessIA(keyBank, Place.landing, modifier)
  signSlot(first, tag)
  report.check(
    suite, "process-ia-signature", "distinct-and-reproducible",
    processSigned != 0 && processSigned == repeated && processSigned != load(first))
  report.check(
    suite, "kernel-ia-after-process-sign", "restored", kernelIAMatches() == 1)
  #else
  // Section 25.2 signs code pointers in memory on aarch64 only.
  report.notRun(suite, "pointer-moved-to-another-slot", "isa-without-pointer-signing")
  #endif
}

func gatedWriter(
  _ report: inout Report, _ gate: UserCopyGate, _ tables: Tables, marker: UInt64
) {
  let suite: StaticString = "security-gated-writer"
  guard let slot = tables.slot(Machine.userSpare) else {
    report.check(suite, "user-table", "found", false)
    return
  }
  let wanted = Machine.leaf(Place.spare, user: true, writable: true, executable: false)
  // A kernel write primitive aimed at the live table: the table is read-only.
  resetObservations()
  report.check(
    suite, "direct-table-store", "refused",
    attempt(Routine.store, slot, wanted) == 1 && Machine.accessRefused(write: true, at: slot)
      && load(slot) == 0)

  var writer = GatedWriter()
  resetObservations()
  report.check(
    suite, "writable-executable-entry", "refused",
    gatedStore(
      &writer, Machine.leaf(Place.spare, user: true, writable: true, executable: true),
      at: slot) == .invalid && load(slot) == 0)
  report.check(
    suite, "writable-mapping-of-code", "refused",
    gatedStore(
      &writer, Machine.leaf(Place.userCode, user: true, writable: true, executable: false),
      at: slot) == .invalid && load(slot) == 0)
  report.check(
    suite, "kernel-data-mapped-to-user", "refused",
    gatedStore(
      &writer,
      Machine.leaf(Place.textEnd, user: true, writable: false, executable: false),
      at: slot) == .invalid && load(slot) == 0)
  report.check(
    suite, "kernel-code-mapped-to-user", "refused",
    gatedStore(
      &writer,
      Machine.leaf(Place.textStart, user: true, writable: false, executable: true),
      at: slot) == .invalid && load(slot) == 0)
  report.check(
    suite, "page-table-mapped-to-user", "refused",
    gatedStore(
      &writer,
      Machine.leaf(tables.root, user: true, writable: false, executable: false),
      at: slot) == .invalid && load(slot) == 0)
  report.check(
    suite, "table-pointer-to-data", "refused",
    gatedStore(&writer, Machine.tableWord(Place.spare), at: slot, depthFromLeaf: 1) == .invalid
      && load(slot) == 0)
  #if arch(arm64)
  report.check(
    suite, "kernel-executable-user-page", "refused",
    gatedStore(
      &writer,
      Machine.leaf(
        Place.userCode, user: true, writable: false, executable: true, kernelExecutable: true),
      at: slot) == .invalid && load(slot) == 0)
  #endif

  // Nothing refused reached the hardware: the address is still unmapped.
  let unmapped = copyWord(gate, Routine.load, Machine.userSpare) == .copyFailed
  report.check(
    suite, "address-before-valid-entry", "unmapped",
    unmapped && Machine.notMapped(at: Machine.userSpare))

  // A valid entry is stored, and the hardware walks it.
  let written = gatedStore(&writer, wanted, at: slot) == .written && load(slot) == wanted
  flushTranslation()
  report.check(
    suite, "valid-entry", "written-and-walked",
    written && copyWord(gate, Routine.store, Machine.userSpare, marker) == .copied
      && copyWord(gate, Routine.load, Machine.userSpare) == .copied && observedValue() == marker)
  // The writable alias did not outlive the gate.
  let alias = Machine.aliasBase + (slot & (Machine.pageBytes - 1))
  resetObservations()
  report.check(
    suite, "alias-after-write", "closed",
    attempt(Routine.store, alias, 0) == 1 && Machine.notMapped(at: alias) && Machine.holds(slot, wanted))
  resetObservations()
  report.check(
    suite, "direct-store-after-write", "refused",
    attempt(Routine.store, slot, 0) == 1 && Machine.accessRefused(write: true, at: slot)
      && Machine.holds(slot, wanted))
  // The new mapping is user memory like any other.
  resetObservations()
  report.check(
    suite, "kernel-read-of-new-mapping", "refused",
    attempt(Routine.load, Machine.userSpare, 0) == 1
      && Machine.accessRefused(write: false, at: Machine.userSpare))
  // Removal goes through the gate as well.
  let removed = gatedStore(&writer, 0, at: slot) == .written && load(slot) == 0
  flushTranslation()
  report.check(
    suite, "entry-removal", "written-and-walked",
    removed && copyWord(gate, Routine.load, Machine.userSpare) == .copyFailed
      && Machine.notMapped(at: Machine.userSpare))
}

// MARK: - Protected data through the architecture's ports

/// The probe's one CPU.
struct ProbeCPUs: ProtectedPortCPUs {
  var cpuCount: Int { 1 }
  func currentCPU() -> Int? { 0 }
}

#if arch(arm64)
/// All of DAIF: the probe has no interrupt controller for the kernel's
/// priority mask to act on.
struct ProbeInterruptMask: KernelInterruptMask {
  func maskInterrupts() -> UInt64 { SecurityExecutionProbe.maskInterrupts() }
  func restoreInterrupts(_ token: UInt64) { SecurityExecutionProbe.restoreInterrupts(token) }
}
#endif

/// Pinned kernel memory handed out from the port-state page.
struct Pinned {
  var next: UInt
  let end: UInt

  mutating func take<T: ~Copyable>(_ type: T.Type, _ count: Int)
    -> UnsafeMutableBufferPointer<T>?
  {
    let alignment = UInt(MemoryLayout<T>.alignment)
    let start = (next + alignment - 1) & ~(alignment - 1)
    let bytes = UInt(MemoryLayout<T>.stride * count)
    guard start <= end, bytes <= end - start,
      let base = UnsafeMutablePointer<T>(bitPattern: start)
    else { return nil }
    next = start + bytes
    return UnsafeMutableBufferPointer(start: base, count: count)
  }
}

/// The kernel's protected data over `port`, whose run is the four pages at
/// `run`: an image and a process recorded, read back and removed, each
/// store in a different page of the run, with a store the kernel makes
/// itself refused before and after.  `refused` says whether the trap just
/// taken is this mechanism's refusal of a store to the address.
func protectedLifetime<Port: ProtectedMemoryPort>(
  _ report: inout Report, _ suite: StaticString, port: Port, run: UInt64,
  pinned: inout Pinned, refused: (UInt64) -> Bool,
  direct: StaticString, recorded: StaticString, executable: StaticString,
  entitled: StaticString, overlap: StaticString, after: StaticString, removed: StaticString
) {
  let pages = Int(Machine.pageBytes) / 8
  resetObservations()
  report.check(
    suite, direct, "refused",
    attempt(Routine.store, run, 1) == 1 && refused(run) && load(run) == 0)
  guard let state = pinned.take(ProtectedDataState.self, 1)?.baseAddress,
    let imageLinks = pinned.take(UInt32.self, 4), let processLinks = pinned.take(UInt32.self, 4),
    let writers = pinned.take(GatedWriter.self, 1),
    let resources = ResourceRightsDirectoryLayout(slotCount: 8, kindCount: 4, maximumRights: 0xff),
    let data = KernelProtectedData(
      port: port, resources: resources, state: state, imageLinks: imageLinks,
      processLinks: processLinks, writers: writers)
  else {
    report.check(suite, recorded, "recorded", false)
    return
  }
  let identity = CodeSigningIdentity(0x7a11, 2, 3, 4)
  let interrupts = maskInterrupts()
  restoreInterrupts(interrupts)
  let before = interrupts & Machine.interruptBits
  var image: CodeSigningReference?
  if case .named(let named) = data.nameImage(
    source: .verifiedImage, identity: identity, canonicalByteCount: 0x4000, train: 26)
  {
    image = named
  }
  guard let image else {
    report.check(suite, recorded, "recorded", false)
    return
  }
  // The record is in the run itself, read through the read-only mapping.
  report.check(suite, recorded, "recorded", data.record(of: image) != nil && load(run) != 0)
  report.check(
    suite, executable, "permitted",
    !data.permitsExecution(image, identity: identity) && data.markExecutable(image) == .written
      && data.permitsExecution(image, identity: identity))
  // A process's entitlements are in the run's second page, its handle-table
  // root in the third and a resource's rights in the fourth: the alias
  // follows the word being stored.
  var slot: UInt32?
  if case .installed(let installed) = data.installProcessSecurityState(
    owner: 9, signed: KernelEntitlements(mask: 0xff), jobCeiling: 0x0f,
    handleTable: ProtectedHandleTableRootShape(
      storageBase: Place.spare, storageByteCount: 64, capacity: 8, salt: 0x5a, initialLimit: 6))
  {
    slot = installed
  }
  let second = run + Machine.pageBytes
  let third = run + 2 * Machine.pageBytes
  let fourth = run + 3 * Machine.pageBytes
  var filled = false
  for word in 0..<UInt64(pages) where load(second + 8 * word) != 0 { filled = true }
  var rootFilled = false
  for word in 0..<UInt64(pages) where load(third + 8 * word) != 0 { rootFilled = true }
  report.check(
    suite, entitled, "granted",
    slot.map { data.entitlements(slot: $0, owner: 9).mask == 0x0f } == true && filled
      && rootFilled
      && slot.map { data.handleTableRoot(slot: $0, owner: 9)?.capacity == 8 } == true
      && data.createResource(kind: 1, object: 77, rights: 0x3) == .written
      && data.resourceRights(kind: 1, object: 77) == 0x3)
  // A root may never name the protected run or the protected-data control
  // memory as ordinary table storage. Both refusals are exact and happen
  // before any write, so the live root of the slot is undisturbed.
  let stateBase = UInt64(UInt(bitPattern: UnsafeRawPointer(state)))
  let overlapsRun = ProtectedHandleTableRootShape(
    storageBase: run, storageByteCount: 64, capacity: 8, salt: 0x5a, initialLimit: 6)
  let overlapsControl = ProtectedHandleTableRootShape(
    storageBase: stateBase, storageByteCount: 64, capacity: 8, salt: 0x5a, initialLimit: 6)
  report.check(
    suite, overlap, "refused",
    slot.map {
      data.installHandleTableRoot(slot: $0, owner: 9, storage: overlapsRun)
        == .storageOverlapsProtectedRun
        && data.installHandleTableRoot(slot: $0, owner: 9, storage: overlapsControl)
          == .storageOverlapsControlMemory
        && data.handleTableRoot(slot: $0, owner: 9)?.capacity == 8
    } == true)
  // Nothing the stores opened is left: the kernel's own store is refused
  // in each page, the records are unchanged and interrupts are as before.
  resetObservations()
  let first = attempt(Routine.store, run, 0) == 1 && refused(run)
  resetObservations()
  let middle = attempt(Routine.store, second, 0) == 1 && refused(second)
  resetObservations()
  let rootRefused = attempt(Routine.store, third, 0) == 1 && refused(third)
  resetObservations()
  let last = attempt(Routine.store, fourth, 0) == 1 && refused(fourth)
  let now = maskInterrupts()
  restoreInterrupts(now)
  report.check(
    suite, after, "refused",
    first && middle && rootRefused && last && data.permitsExecution(image, identity: identity)
      && data.resourceRights(kind: 1, object: 77) == 0x3 && !data.aliasLeftOpen
      && now & Machine.interruptBits == before)
  report.check(
    suite, removed, "removed",
    slot.map { data.removeProcessSecurityState(slot: $0, owner: 9) == .removed } == true
      && slot.map { data.handleTableRoot(slot: $0, owner: 9) == nil } == true
      && data.unload(image) == .written && data.record(of: image) == nil
      && !data.permitsExecution(image, identity: identity)
      && data.destroyResource(kind: 1, object: 77) == .written
      && data.resourceRights(kind: 1, object: 77) == 0)
}

func protectedData(_ report: inout Report) {
  let suite: StaticString = "security-protected-data"
  var pinned = Pinned(
    next: UInt(Place.portState), end: UInt(Place.portState + Machine.pageBytes))
  let pageWords = Int(Machine.pageBytes) / 8
  #if arch(arm64)
  // The probe machine programs a 48-bit direct-permission translation
  // regime, and the probe composition deliberately uses the narrowest
  // physical-output profile because every frame in its fixed low-memory
  // layout is inside it. Those are its exact format facts; the 52-bit
  // encoding is proven below as arithmetic rather than as this machine's
  // tables.
  guard
    let hardware = Aarch64ProtectedAlias(
      cpus: ProbeCPUs(), mask: ProbeInterruptMask(), asidBits: 16, format: .bits48,
      physicalAddressBits: 32)
  else {
    report.check(suite, "alias-port", "built", false)
    return
  }
  #elseif arch(x86_64)
  // The probe machine is not memory-encrypted, so its exact encryption
  // evidence is nil; the encrypted-machine encoding is proven below from
  // synthetic geometry.
  guard
    let hardware = X64ProtectedAlias(
      cpus: ProbeCPUs(), la57: false, physicalAddressBits: 36, encryption: nil)
  else {
    report.check(suite, "alias-port", "built", false)
    return
  }
  #elseif arch(riscv64)
  // The probe composition deliberately uses the narrowest rv64 physical
  // profile: every frame in its fixed low-memory layout is inside it, and
  // the width exercises fail-closed evidence rather than implying the
  // architectural PPN field is implemented.
  guard
    let hardware = Rv64ProtectedAlias(cpus: ProbeCPUs(), sv57: false, physicalAddressBits: 32)
  else {
    report.check(suite, "alias-port", "built", false)
    return
  }
  #endif
  guard let frames = pinned.take(UInt64.self, 4), let slots = pinned.take(ProtectedAliasSlot.self, 1),
    let entry = UnsafeMutablePointer<UInt64>(bitPattern: UInt(Place.aliasTable)),
    let words = UnsafePointer<UInt64>(bitPattern: UInt(Place.protected))
  else {
    report.check(suite, "alias-port", "built", false)
    return
  }
  for page in 0..<4 { frames[page] = Place.protected + UInt64(page) * Machine.pageBytes }
  slots.initializeElement(
    at: 0, to: ProtectedAliasSlot(entry: entry, address: UInt(Machine.aliasBase)))
  guard
    let port = AliasProtectedMemoryPort(
      hardware: hardware, words: words, pageWordCount: pageWords,
      frames: UnsafeBufferPointer(frames), slots: slots)
  else {
    report.check(suite, "alias-port", "built", false)
    return
  }
  protectedLifetime(
    &report, suite, port: port, run: Place.protected, pinned: &pinned,
    refused: { Machine.accessRefused(write: true, at: $0) },
    direct: "direct-store", recorded: "alias-image-record", executable: "alias-execution-mark",
    entitled: "alias-other-pages", overlap: "alias-overlap-refused",
    after: "direct-store-after-alias",
    removed: "alias-removal")
  // The alias is gone with the last store.
  resetObservations()
  report.check(
    suite, "alias-after-stores", "closed",
    attempt(Routine.load, Machine.aliasBase, 0) == 1 && Machine.notMapped(at: Machine.aliasBase)
      && load(Place.aliasTable) == 0)
  // A port is not built over memory it cannot guard: an alias entry that
  // already maps something.
  store(Place.aliasTable, 1)
  let unguarded =
    AliasProtectedMemoryPort(
      hardware: hardware, words: words, pageWordCount: pageWords,
      frames: UnsafeBufferPointer(frames), slots: slots) == nil
  store(Place.aliasTable, 0)
  report.check(suite, "alias-entry-in-use", "refused", unguarded)

  #if arch(x86_64)
  // The alias leaf is machine-format exact about memory encryption. The
  // probe machine is not encrypted, so the geometry is synthetic evidence
  // of the exact shape CPUID supplies on an encrypted machine: host width
  // 36, a four-bit reduction to data width 32, and the architectural C-bit
  // at position 35. CPUID encodes the position in ebx bits 5:0 and the
  // reduction in ebx bits 11:6.
  let encryptionCPUID = X64AMDMemoryEncryptionCPUID(
    eax: X64AMDMemoryEncryptionFeature.secureMemoryEncryption,
    ebx: 35 | (4 << 6))
  let amdEncoding = X64MemoryEncryptionEncoding(cpuid: encryptionCPUID, hostAddressBits: 36)
  let encryption = amdEncoding.map { X64ProtectedMemoryEncryption.amd($0) }
  let encryptedAlias = encryption.flatMap {
    X64ProtectedAlias(cpus: ProbeCPUs(), la57: false, physicalAddressBits: 36, encryption: $0)
  }
  report.check(
    suite, "alias-encryption-geometry", "admitted",
    amdEncoding?.dataAddressBits == 32 && amdEncoding?.encryptionBitMask == UInt64(1) << 35
      && encryption?.dataAddressBits == 32 && encryptedAlias != nil
      && encryption?.validationEvidence == .amdEncrypted
      && encryption?.pageTableAddressing?.encryptionEncodingKind == .amd
      && encryption?.pageTableAddressing?.encryptionMetadataMask == UInt64(1) << 35)
  // A leaf inside the reduced data width carries the exact C-bit beside an
  // exact data address; the same frame on the unencrypted machine encodes
  // without it.
  let encryptedLeaf = encryptedAlias?.writableLeaf(physical: 0x1000) ?? 0
  let plainLeaf = hardware.writableLeaf(physical: 0x1000)
  report.check(
    suite, "alias-encryption-leaf", "exact",
    encryptedLeaf == 0x1000 | 1 | 2 | (UInt64(1) << 63) | (UInt64(1) << 35)
      && plainLeaf == 0x1000 | 1 | 2 | (UInt64(1) << 63))
  // The frame at 2^32 is representable in the host width but not in the
  // encryption-reduced data width: the encrypted machine cannot alias it,
  // while the unencrypted machine can. The last frame inside the reduced
  // width remains exact in both geometries.
  let beyondDataWidth = UInt64(1) << 32
  let lastInside = beyondDataWidth - 0x1000
  report.check(
    suite, "alias-encryption-width", "exact",
    encryptedAlias?.writableLeaf(physical: beyondDataWidth) == 0
      && hardware.writableLeaf(physical: beyondDataWidth) != 0
      && encryptedAlias?.writableLeaf(physical: lastInside)
        == lastInside | 1 | 2 | (UInt64(1) << 63) | (UInt64(1) << 35))
  // Encryption evidence paired with another host width, and a host width
  // outside Tarwin's supported range, are malformed machine evidence: no
  // alias port exists for them.
  report.check(
    suite, "alias-encryption-evidence", "refused",
    encryption != nil
      && X64ProtectedAlias(
        cpus: ProbeCPUs(), la57: false, physicalAddressBits: 48, encryption: encryption) == nil
      && X64ProtectedAlias(
        cpus: ProbeCPUs(), la57: false, physicalAddressBits: 20, encryption: nil) == nil
      && X64ProtectedAlias(
        cpus: ProbeCPUs(), la57: false, physicalAddressBits: 53, encryption: nil) == nil)

  // Intel TME uses a contiguous KeyID field rather than one C-bit. The
  // synthetic geometry has the same reduced data width as the AMD case;
  // key five is ownership evidence of the kernel-memory alias. The leaf is
  // built against the reduced width and then has the exact key applied in
  // bits [35:32].
  let intelGeometry = X64IntelMemoryEncryptionGeometry(hostAddressBits: 36, keyIDBits: 4)
  let intelEncryption = intelGeometry.flatMap {
    X64ProtectedMemoryEncryption.intel($0, keyID: 5)
  }
  let intelAlias = intelEncryption.flatMap {
    X64ProtectedAlias(cpus: ProbeCPUs(), la57: false, physicalAddressBits: 36, encryption: $0)
  }
  let intelLeaf = intelAlias?.writableLeaf(physical: 0x1000) ?? 0
  report.check(
    suite, "alias-intel-keyid-leaf", "exact",
    intelEncryption?.dataAddressBits == 32 && intelAlias != nil
      && intelEncryption?.validationEvidence == .intelKeyID(5)
      && intelEncryption?.pageTableAddressing?.encryptionEncodingKind == .intel
      && intelEncryption?.pageTableAddressing?.encryptionMetadataMask == UInt64(0xf) << 32
      && intelLeaf == 0x1000 | 1 | 2 | (UInt64(1) << 63) | (UInt64(5) << 32))
  report.check(
    suite, "alias-intel-keyid-width", "exact",
    intelAlias?.writableLeaf(physical: beyondDataWidth) == 0
      && intelAlias?.writableLeaf(physical: lastInside)
        == lastInside | 1 | 2 | (UInt64(1) << 63) | (UInt64(5) << 32))
  // A numeric key outside the activated width, and geometry paired with
  // another host width, are malformed evidence rather than aliases with
  // clipped encryption metadata.
  report.check(
    suite, "alias-intel-keyid-evidence", "refused",
    intelGeometry != nil
      && intelGeometry.flatMap { X64ProtectedMemoryEncryption.intel($0, keyID: 16) } == nil
      && intelEncryption != nil
      && X64ProtectedAlias(
        cpus: ProbeCPUs(), la57: false, physicalAddressBits: 48, encryption: intelEncryption) == nil)
  guard Machine.hasProtectionKeys else {
    report.notRun(suite, "protection-key", "the CPU has no supervisor protection keys")
    return
  }
  guard let keys = X64ProtectionKey(cpus: ProbeCPUs(), key: Machine.protectionKey),
    let open = pinned.take(Int.self, 1),
    let keyed = UnsafeMutablePointer<UInt64>(bitPattern: UInt(Place.keyed))
  else {
    report.check(suite, "key-port", "built", false)
    return
  }
  let installed = keys.install()
  // IA32_PKRS exists only once installation has enabled the mechanism.
  let keyClosed = installed && (X64SupervisorProtectionKeys.pkrsPair(
    x64ReadSupervisorProtectionKeys(), key: Machine.protectionKey)?.writeDisabled ?? false)
  report.check(
    suite, "key-install", "closed",
    installed && (x64ReadControl4() & X64CR4.pks) != 0 && keyClosed)
  guard installed,
    let keyedPort = KeyedProtectedMemoryPort(
      hardware: keys, words: keyed, pageWordCount: pageWords, pageCount: 4, open: open)
  else {
    report.check(suite, "key-port", "built", false)
    return
  }
  let closed = x64ReadSupervisorProtectionKeys()
  protectedLifetime(
    &report, suite, port: keyedPort, run: Place.keyed, pinned: &pinned,
    refused: { Machine.keyRefused(at: $0) },
    direct: "keyed-direct-store", recorded: "key-image-record",
    executable: "key-execution-mark", entitled: "key-other-pages",
    overlap: "key-overlap-refused",
    after: "direct-store-after-key", removed: "key-removal")
  // The key is closed again on this CPU, and no translation was edited.
  report.check(
    suite, "key-after-stores", "closed",
    x64ReadSupervisorProtectionKeys() == closed && closed != 0)
  #endif

  #if arch(arm64)
  // The alias leaf is machine-format exact. The probe machine runs the
  // 48-bit descriptor format; the 52-bit FEAT_LPA2 regime is proven as
  // encoding arithmetic because QEMU's virt machine does not select it
  // here. A privileged writable data page carries the access flag, UXN,
  // PXN and the page descriptor type in either format; what changes is the
  // output-address encoding.
  let leafPermissions = UInt64(0x400) | (UInt64(1) << 53) | (UInt64(1) << 54)
  guard
    let lpa2Hardware = Aarch64ProtectedAlias(
      cpus: ProbeCPUs(), mask: ProbeInterruptMask(), asidBits: 16, format: .bits52,
      physicalAddressBits: 52)
  else {
    report.check(suite, "alias-format-port", "built", false)
    return
  }
  // Inside the 48-bit regime the leaf is the contiguous output address,
  // inner-shareable bits [9:8], and exactly the data permissions.
  report.check(
    suite, "alias-format-48", "exact",
    hardware.writableLeaf(physical: 0x4000)
      == 0x4000 | (UInt64(3) << 8) | 3 | leafPermissions)
  // A frame at 2^48 does not exist in the 48-bit output range — the alias
  // then translates nothing — while the 52-bit regime encodes it
  // contiguously and without shareability bits, which that format moves to
  // the translation control register.
  let at48 = UInt64(1) << 48
  report.check(
    suite, "alias-format-edge", "exact",
    hardware.writableLeaf(physical: at48) == 0
      && lpa2Hardware.writableLeaf(physical: at48)
        == at48 | 3 | leafPermissions)
  // Output-address bits [51:50] of the 52-bit format live in descriptor
  // bits [9:8]: the frame at 2^50 sets descriptor bit 8 and no contiguous
  // address bit, the exact field the 48-bit format would have read as
  // shareability.
  let at50 = UInt64(1) << 50
  report.check(
    suite, "alias-format-52", "exact",
    lpa2Hardware.writableLeaf(physical: at50)
      == (UInt64(1) << 8) | 3 | leafPermissions
      && lpa2Hardware.writableLeaf(physical: at50 + 0x4000)
        == 0x4000 | (UInt64(1) << 8) | 3 | leafPermissions)
  // A misaligned frame and a frame at the 52-bit limit encode as
  // not-present in the regime that cannot name them.
  report.check(
    suite, "alias-format-refused", "exact",
    lpa2Hardware.writableLeaf(physical: 0x2000) == 0
      && lpa2Hardware.writableLeaf(physical: UInt64(1) << 52) == 0
      && hardware.writableLeaf(physical: 0x2000) == 0)
  // Output-width evidence is exact rather than a descriptor-container
  // assumption: the minimum-width port names the last 16 KiB frame below
  // 4 GiB, refuses the first frame at 4 GiB even though the 48-bit
  // descriptor format has bits for it, and rejects widths outside the
  // PARange values Tarwin can program. A composition admitting forty output
  // bits encodes that same frame.
  let width40 = Aarch64ProtectedAlias(
    cpus: ProbeCPUs(), mask: ProbeInterruptMask(), asidBits: 16, format: .bits48,
    physicalAddressBits: 40)
  let last32BitFrame = (UInt64(1) << 32) - 0x4000
  let firstAbove32Bit = UInt64(1) << 32
  report.check(
    suite, "alias-aarch64-width", "exact",
    hardware.writableLeaf(physical: last32BitFrame)
      == last32BitFrame | (UInt64(3) << 8) | 3 | leafPermissions
      && hardware.writableLeaf(physical: firstAbove32Bit) == 0
      && width40?.writableLeaf(physical: firstAbove32Bit)
        == firstAbove32Bit | (UInt64(3) << 8) | 3 | leafPermissions)
  report.check(
    suite, "alias-aarch64-width-evidence", "refused",
    width40 != nil
      && Aarch64ProtectedAlias(
        cpus: ProbeCPUs(), mask: ProbeInterruptMask(), asidBits: 16, format: .bits48,
        physicalAddressBits: 33) == nil
      && Aarch64ProtectedAlias(
        cpus: ProbeCPUs(), mask: ProbeInterruptMask(), asidBits: 16, format: .bits48,
        physicalAddressBits: 54) == nil)
  // The alias invalidation uses the same format evidence. This high-half
  // address is canonical in the 52-bit input regime but not in the 48-bit
  // one, so an operand exists only with the former. The operation is the
  // all-ASID leaf form because kernel leaves are global; giving that form
  // a nonzero ASID is malformed and no operand exists.
  let va52 = UInt64(0xfff0_0000_0000_0000) + 0x4000
  let operandMask = (UInt64(1) << 44) - 1
  report.check(
    suite, "alias-format-invalidation", "exact",
    armTlbiOperandForASIDWidth(
      .vaale1is, va: va52, asid: 0, asidBits: 16, format: .bits52)
      == ((va52 >> 12) & operandMask)
      && armTlbiOperandForASIDWidth(
        .vaale1is, va: va52, asid: 0, asidBits: 16, format: .bits48) == nil
      && armTlbiOperandForASIDWidth(
        .vaale1is, va: va52, asid: 1, asidBits: 16, format: .bits52) == nil)
  // An ASID width outside the architecture's two encodable widths is
  // malformed machine evidence at construction, not a port whose every
  // invalidation later fails.
  report.check(
    suite, "alias-asid-evidence", "refused",
    Aarch64ProtectedAlias(
      cpus: ProbeCPUs(), mask: ProbeInterruptMask(), asidBits: 12, format: .bits48,
      physicalAddressBits: 32) == nil)
  guard Machine.hasPermissionOverlay else {
    report.notRun(suite, "permission-overlay", "the CPU has no permission overlay")
    return
  }
  guard
    let overlay = Aarch64PermissionOverlay(
      cpus: ProbeCPUs(), mask: ProbeInterruptMask(), index: Machine.overlayIndex),
    overlay.install(),
    let overlayOpen = pinned.take(Int.self, 1),
    let overlaid = UnsafeMutablePointer<UInt64>(bitPattern: UInt(Place.keyed)),
    let overlayPort = KeyedProtectedMemoryPort(
      hardware: overlay, words: overlaid, pageWordCount: pageWords, pageCount: 4,
      open: overlayOpen)
  else {
    report.check(suite, "overlay-port", "built", false)
    return
  }
  protectedLifetime(
    &report, suite, port: overlayPort, run: Place.keyed, pinned: &pinned,
    refused: { Machine.accessRefused(write: true, at: $0) },
    direct: "overlay-direct-store", recorded: "overlay-image-record",
    executable: "overlay-execution-mark", entitled: "overlay-other-pages",
    overlap: "overlay-overlap-refused",
    after: "direct-store-after-overlay", removed: "overlay-removal")
  #endif
  #if arch(riscv64)
  // Width evidence is exact rather than an architectural-field assumption:
  // the minimum-width port names the last frame below 4 GiB, refuses the
  // first frame at 4 GiB, and rejects malformed width evidence at
  // construction. A composition admitting forty physical bits encodes that
  // same frame. The expected low bits are V, R, W, A and D for a supervisor
  // writable non-executable leaf.
  let width40 = Rv64ProtectedAlias(cpus: ProbeCPUs(), sv57: false, physicalAddressBits: 40)
  let last32BitFrame = (UInt64(1) << 32) - 0x1000
  let firstAbove32Bit = UInt64(1) << 32
  let leafLowBits = UInt64(1) | 2 | 4 | 64 | 128
  report.check(
    suite, "alias-rv64-width", "exact",
    hardware.writableLeaf(physical: last32BitFrame)
      == ((last32BitFrame >> 12) << 10) | leafLowBits
      && hardware.writableLeaf(physical: firstAbove32Bit) == 0
      && width40?.writableLeaf(physical: firstAbove32Bit)
        == ((firstAbove32Bit >> 12) << 10) | leafLowBits)
  report.check(
    suite, "alias-rv64-width-evidence", "refused",
    width40 != nil
      && Rv64ProtectedAlias(cpus: ProbeCPUs(), sv57: false, physicalAddressBits: 31) == nil
      && Rv64ProtectedAlias(cpus: ProbeCPUs(), sv57: false, physicalAddressBits: 57) == nil)
  #endif
}

/// Map the image with the permissions section 25.2 gives each part, and the
/// user pages at their own addresses.  Runs before translation is on.
func buildTables() -> Tables? {
  guard var tables = Tables(pool: Place.tablesStart..<Place.tablesEnd) else { return nil }
  var page = Place.textStart
  while page < Place.aliasTable + Machine.pageBytes {
    let word: UInt64
    if page < Place.textEnd {
      word = Machine.leaf(page, user: false, writable: false, executable: true)
    } else if page < Place.constantsEnd {
      word = Machine.leaf(page, user: false, writable: false, executable: false)
    } else if page < Place.dataEnd {
      word = Machine.leaf(page, user: false, writable: true, executable: false)
    } else if page < Place.tablesEnd {
      // Page tables are protected data: read-only to the kernel itself.
      word = Machine.leaf(page, user: false, writable: false, executable: false)
    } else {
      // The alias slot's own table is the gate primitive's private state.
      word = Machine.leaf(page, user: false, writable: true, executable: false)
    }
    guard tables.map(page, word) else { return nil }
    page += Machine.pageBytes
  }
  page = Place.protected
  while page <= Place.portState {
    var word = Machine.leaf(
      page, user: false, writable: page == Place.portState, executable: false)
    #if arch(x86_64)
    // Under a key the run is writable in its leaves and the key refuses
    // the store; without keys it is left read-only and unused.
    if page >= Place.keyed, page < Place.portState, Machine.hasProtectionKeys {
      word = x64KernelPageCached(
        page, paBits: 36, write: true, execute: false, cachePolicy: .writeBack,
        protectionKey: Machine.protectionKey)
    }
    #endif
    #if arch(arm64)
    // The overlay works the same way: the leaf is writable and names the
    // run's index, and the closed overlay refuses the store.
    if page >= Place.keyed, page < Place.portState, Machine.hasPermissionOverlay {
      word =
        ArmStage1PermissionOverlay.leaf(
          Machine.leaf(page, user: false, writable: true, executable: false),
          index: Machine.overlayIndex) ?? word
    }
    #endif
    guard tables.map(page, word) else { return nil }
    page += Machine.pageBytes
  }
  guard
    tables.map(
      Machine.userData,
      Machine.leaf(Place.userData, user: true, writable: true, executable: false)),
    tables.map(
      Machine.userCode,
      Machine.leaf(Place.userCode, user: true, writable: false, executable: true)),
    tables.map(Machine.aliasBase, 0, leafTable: Place.aliasTable)
  else { return nil }
  #if arch(riscv64)
  if feature(1) != 0 {
    guard tables.map(Place.shadowStack, Machine.shadowStackLeaf(Place.shadowStack)) else {
      return nil
    }
  }
  #endif
  return tables
}

@_cdecl("probe_main")
public func probeMain() -> UInt64 {
  var report = Report()
  let marker: UInt64 = 0x7a11_5eed_0b5e_55ed
  // The user pages have no kernel mapping once translation is on; give them
  // their contents now.
  store(Place.userData, marker)
  UnsafeMutablePointer<UInt32>(bitPattern: UInt(Place.userCode)).unsafelyUnwrapped.pointee =
    Machine.returnInstruction
  guard let tables = buildTables() else {
    report.check("security-setup", "translation-tables", "built", false)
    return 1
  }
  #if arch(arm64)
  report.check("security-setup", "pointer-authentication", "present", feature(0) != 0)
  report.check("security-setup", "branch-target-identification", "present", feature(1) != 0)
  report.check("security-setup", "privileged-access-never", "present", feature(2) != 0)
  #elseif arch(x86_64)
  report.check("security-setup", "supervisor-execution-prevention", "present", feature(0) != 0)
  report.check("security-setup", "supervisor-access-prevention", "present", feature(1) != 0)
  #endif
  guard report.failures == 0 else { return 1 }
  enableProtections(tables.root)

  let busy = UnsafeMutablePointer<Bool>(bitPattern: UInt(Place.scratch + 16)).unsafelyUnwrapped
  let gate = UserCopyGate(busyState: busy)
  userMemory(&report, gate, marker: marker)
  controlFlow(&report)
  codePointers(&report)
  stackProtector(&report)
  gatedWriter(&report, gate, tables, marker: ~marker)
  protectedData(&report)
  return report.failures == 0 ? 0 : 1
}

// Runs Tarwin's rv64 firmware idle entry against firmware that really loses
// the hart (Firmware.S).
//
// `probe_boot` runs at physical addresses with satp = 0, as section 6.6
// hands the kernel a hart. It builds a kernel root (the image and one
// shadow-stack page) and the transition root with the package's table
// writers and turns translation on. `probe_high` then runs at the image's
// linked upper-half address and enters idle states through
// `enterRvFirmwareIdle`: the hart waits until its timer comparator fires,
// and after a non-retentive state, in which firmware rewrites every
// register, the callee-saved registers, the supervisor and hypervisor
// CSRs (including hstateen0...3), the interrupt file and the shadow stack
// are what they were.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchRv64

@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_block_address") func blockAddress() -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_seed_state") func seedState()
@_extern(c, "probe_snapshot") func snapshot(_ words: UnsafeMutablePointer<UInt64>)
@_extern(c, "probe_pending") func pendingInterrupts() -> UInt64
@_extern(c, "probe_firmware_facts") func firmwareFacts(_ which: UInt64) -> UInt64
@_extern(c, "probe_damage_word") func registerDamage() -> UInt64

/// Upper-half address of physical address `pa` of the image.
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// The shadow-stack page; Boot.S loads ssp with its end.
let shadowBase: UInt64 = 0xffff_a000_0000_0000

// run.sh gives the machine 256 MiB of RAM from 0x8000_0000. The image is in
// the first 16 MiB; the tables and the shadow-stack frame follow it.
let kernelTables: UInt64 = 0x8100_0000
let kernelTablePages = 16
let transitionTables: UInt64 = 0x8110_0000
let transitionTablePages = 8
let shadowFrame: UInt64 = 0x8120_0000

let supervisorTimer: UInt64 = 1 << 5
/// Timer ticks an idle state lasts: 10 ms on the machine's 10 MHz counter.
let idleTicks: UInt64 = 100_000
/// The interrupt file run.sh's machine gives a hart has 255 identities.
let interruptIdentities: UInt32 = 255
let snapshotWords = 26

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text < imageOffset, text & 4095 == 0, rodata & 4095 == 0, data & 4095 == 0,
    end & 4095 == 0, end <= kernelTables, rv64Satp() == 0
  else { return 2 }

  // Invariant: With satp = 0 these integers are physical addresses of RAM
  // that run.sh's machine has and that nothing else uses: they lie above
  // the image (checked against `end`), are 4 KiB aligned, and each extent
  // is the page count given.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(kernelTables)),
    let transitionBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(transitionTables))
  else { return 3 }
  guard
    var kernel = unsafe RvKernelTranslation(
      backing: UnsafeMutableRawBufferPointer(start: kernelBase, count: kernelTablePages * 4096),
      physical: kernelTables),
    var transition = unsafe RvTransitionTranslation(
      backing: UnsafeMutableRawBufferPointer(
        start: transitionBase, count: transitionTablePages * 4096),
      physical: transitionTables)
  else { return 3 }

  var page = text
  while page < end {
    guard
      kernel.insert(
        virtual: page + imageOffset, physical: page, write: page >= data,
        execute: page < rodata, global: true)
    else { return 4 }
    page += 4096
  }
  guard kernel.insertShadow(virtual: shadowBase, physical: shadowFrame) else { return 5 }
  guard kernel.freezeTemplate(), transition.importKernelHalf(kernel),
    rvMapEnterTrampoline(into: &transition)
  else { return 6 }
  guard kernel.finish() != nil, let finishedTransition = transition.finish() else { return 7 }

  // What the upper half needs from here: where firmware restarts the hart,
  // the transition root and the suspend block, all physical.
  // Invariant: Boot.S reserves eight words at this address, which is the
  // physical one while satp = 0.
  guard let words = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(wordsAddress()))
  else { return 8 }
  unsafe words[0] = rvSuspendResumeEntryAddress()
  unsafe words[1] = finishedTransition.physical
  unsafe words[2] = blockAddress()

  // Invariant: The kernel half built above maps the image, with the
  // continuation executable and the boot stack writable, at `imageOffset`.
  _ = unsafe enterRv64KernelTranslation(
    transition: finishedTransition, continuation: highEntry() + imageOffset,
    stackTop: bootStackTop() + imageOffset, argument: 0)
  return 9
}

/// The registers a suspend block can hold, as Boot.S reads them.
func state() -> InlineArray<26, UInt64> {
  var words = InlineArray<26, UInt64>(repeating: 0)
  // Invariant: The span covers the 26 words Boot.S stores and lives for the
  // call.
  var span = words.mutableSpan
  span.withUnsafeMutableBufferPointer { buffer in
    if let base = buffer.baseAddress { unsafe snapshot(base) }
  }
  return words
}

func same(_ a: InlineArray<26, UInt64>, _ b: InlineArray<26, UInt64>) -> Bool {
  var index = 0
  while index < snapshotWords {
    if a[index] != b[index] { return false }
    index += 1
  }
  return true
}

/// Idle in `type` until the timer comparator fires `idleTicks` from now.
/// Nil unless the outcome is `expected`, the hart was idle for at least
/// that long with its timer interrupt pending at the end, firmware received
/// exactly one call of that type, the hart was lost exactly when
/// `expected` says so, and every register is what it was.
func idle(
  _ type: RvHartSuspendType, context: RvSuspendContext, expecting expected: RvFirmwareIdleOutcome
) -> Bool {
  let calls = firmwareFacts(0)
  let losses = firmwareFacts(1)
  let deadline = rv64TimeCounter() &+ idleTicks
  rv64WriteSupervisorTimeCompare(deadline)
  let before = state()
  let outcome = enterRvFirmwareIdle(type, context: context)
  let now = rv64TimeCounter()
  let after = state()
  let lost: UInt64 = expected == .woke(contextLost: true) ? 1 : 0
  return outcome == expected && now >= deadline && pendingInterrupts() & supervisorTimer != 0
    && firmwareFacts(0) == calls + 1 && firmwareFacts(1) == losses + lost
    && firmwareFacts(2) == UInt64(type.rawValue) && same(before, after)
    && registerDamage() == 0 && !rv64InterruptsUnmasked()
}

@_cdecl("probe_high")
public func probeHigh() -> UInt64 {
  // Invariant: The same eight words `probe_boot` filled, at their linked
  // address now that the kernel half maps the image.
  guard let words = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(wordsAddress()))
  else { return 16 }
  let resumeEntry = unsafe words[0]
  let transitionRoot = unsafe words[1]
  let blockPhysical = unsafe words[2]
  let blockVirtual = blockAddress()
  guard blockVirtual == blockPhysical + imageOffset, resumeEntry < imageOffset,
    let enableWords = RvSuspendContextLayout.enableWords(identities: interruptIdentities),
    // Invariant: Boot.S reserves the block: `RvSuspendContextLayout.size`
    // bytes at a 64-byte boundary of the image's data, mapped writable for
    // the whole run and used by nothing else.
    let storage = unsafe UnsafeMutableRawPointer(bitPattern: UInt(blockVirtual))
  else { return 16 }
  guard rvFirmwareIdleAvailable(),
    let enforced = rv64SupervisorControlFlowIntegrity(), enforced.landingPads,
    enforced.shadowStacks
  else { return 17 }

  // A block that is misplaced, misaligned or misdescribed is no context.
  // Invariant: None of these is accepted, so nothing is stored through
  // them; the accepted one is the block described above.
  let banks = RvSuspendRegisterBanks.all
  guard
    unsafe RvSuspendContext(
      storage: storage + 8, physical: blockPhysical + 8, resumeEntry: resumeEntry,
      transitionRoot: transitionRoot, banks: banks, interruptEnableWords: enableWords) == nil,
    unsafe RvSuspendContext(
      storage: storage, physical: 0, resumeEntry: resumeEntry,
      transitionRoot: transitionRoot, banks: banks, interruptEnableWords: enableWords) == nil,
    unsafe RvSuspendContext(
      storage: storage, physical: blockPhysical, resumeEntry: resumeEntry + 1,
      transitionRoot: transitionRoot, banks: banks, interruptEnableWords: enableWords) == nil,
    unsafe RvSuspendContext(
      storage: storage, physical: blockPhysical, resumeEntry: resumeEntry,
      transitionRoot: transitionRoot + 1, banks: banks, interruptEnableWords: enableWords)
      == nil,
    unsafe RvSuspendContext(
      storage: storage, physical: blockPhysical, resumeEntry: resumeEntry,
      transitionRoot: transitionRoot, banks: banks,
      interruptEnableWords: RvSuspendContextLayout.maximumEnableWords + 1) == nil,
    let lowStorage = unsafe UnsafeMutableRawPointer(bitPattern: UInt(blockPhysical)),
    unsafe RvSuspendContext(
      storage: lowStorage, physical: blockPhysical, resumeEntry: resumeEntry,
      transitionRoot: transitionRoot, banks: banks, interruptEnableWords: enableWords) == nil
  else { return 18 }
  guard
    let context = unsafe RvSuspendContext(
      storage: storage, physical: blockPhysical, resumeEntry: resumeEntry,
      transitionRoot: transitionRoot, banks: banks, interruptEnableWords: enableWords)
  else { return 19 }

  seedState()

  // With interrupts on, nothing is asked of firmware.
  let calls = firmwareFacts(0)
  rv64UnmaskInterrupts()
  let open = enterRvFirmwareIdle(.defaultNonRetentive, context: context)
  _ = rv64MaskInterrupts()
  guard open == .refused, firmwareFacts(0) == calls else { return 20 }

  rv64EnableInterruptSources(supervisorTimer)

  // Retentive states: the default and the platform's.
  guard idle(.defaultRetentive, context: context, expecting: .woke(contextLost: false))
  else { return 21 }
  guard let platform = RvHartSuspendType(rawValue: 0x1000_0000),
    idle(platform, context: context, expecting: .woke(contextLost: false))
  else { return 22 }

  // The non-retentive state: firmware restarts the hart with nothing left.
  guard idle(.defaultNonRetentive, context: context, expecting: .woke(contextLost: true))
  else { return 23 }
  // The block is ready again, and a second loss is survived like the first.
  guard idle(.defaultNonRetentive, context: context, expecting: .woke(contextLost: true))
  else { return 24 }
  guard let again = rv64SupervisorControlFlowIntegrity(), again.landingPads, again.shadowStacks
  else { return 25 }

  // A wake event that is already pending: firmware returns without taking
  // the hart down, and that is a wake with nothing lost.
  let losses = firmwareFacts(1)
  rv64WriteSupervisorTimeCompare(0)
  let before = state()
  guard pendingInterrupts() & supervisorTimer != 0,
    enterRvFirmwareIdle(.defaultNonRetentive, context: context) == .woke(contextLost: false),
    firmwareFacts(1) == losses, same(before, state()), registerDamage() == 0
  else { return 26 }

  // States firmware does not have. Reserved values never become a type.
  guard RvHartSuspendType(rawValue: 1) == nil, RvHartSuspendType(rawValue: 0x8000_0001) == nil,
    RvHartSuspendType(rawValue: 0x0fff_ffff) == nil,
    let absentRetentive = RvHartSuspendType(rawValue: 0x1000_0001),
    let absentLosing = RvHartSuspendType(rawValue: 0x9000_0000),
    !absentRetentive.losesContext, absentLosing.losesContext
  else { return 27 }
  guard
    enterRvFirmwareIdle(absentRetentive, context: context) == .failure(.notSupported),
    enterRvFirmwareIdle(absentLosing, context: context) == .failure(.notSupported),
    same(before, state()), registerDamage() == 0
  else { return 28 }

  // And after the refusals the block still carries the hart through a loss.
  guard idle(.defaultNonRetentive, context: context, expecting: .woke(contextLost: true))
  else { return 29 }
  return 0
}

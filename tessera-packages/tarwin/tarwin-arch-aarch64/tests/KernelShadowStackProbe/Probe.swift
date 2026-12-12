// Runs Tarwin's kernel on aarch64 guarded control stacks (Tarwin section
// 8.3: "a shadow stack ... aarch64 GCS when present ... beside it", and
// "Interrupts and exceptions run on per-CPU stacks of the same size").
//
// `probe_boot` runs at physical addresses with the MMU off. It builds a
// kernel root of the guarded permission layout whose shadow-stack pages
// carry the package's shadow-stack descriptor and turns translation on.
// `probe_high` checks what the walker makes of those pages and gives a
// second thread its shadow stack the way a kernel does: seeded as data,
// then changed to a shadow-stack page in the live root. `probe_guarded`
// then runs with the guarded control stack on: a forged return and an
// ordinary store into the stack are refused by the CPU, two threads switch
// with their own stacks, and exceptions run on the CPU's exception shadow
// stack, nested ones too, while thread work runs on the thread's. Finally a
// real EL0 thread runs with user GCS enabled: a checked call is live when a
// syscall traps, the vector captures and restores GCSPR_EL0 exactly, the
// checked return completes, and a second syscall proves the user control
// stack popped back to its initial end marker. At the kernel and user traps
// the production guarded-control-chain walker is additionally compared with
// independent hardware return-order evidence: the interrupted kernel call's
// captured x30 target and the user return's known position in its mapping.
//
// A nonzero result or the argument of `probe_fail` is a failure number,
// printed by Boot.S as two letters ('a' is 0): the high and low four bits.
// `probe_boot` returning zero reports a CPU without the features.
import KCore
import TarwinArchAarch64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
@_extern(c, "probe_pass") func reportPass()
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_guarded_entry_address") func guardedEntry() -> UInt64
@_extern(c, "probe_guarded_return_address") func guardedReturnAddress() -> UInt64
@_extern(c, "probe_second_entry_address") func secondEntry() -> UInt64
@_extern(c, "probe_second_stack_top") func secondStackTop() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_contexts_address") func contextsAddress() -> UInt64
@_extern(c, "probe_vectors_address") func vectorsAddress() -> UInt64
@_extern(c, "probe_memory_features") func memoryFeatures() -> UInt64
@_extern(c, "probe_memory_features3") func memoryFeatures3() -> UInt64
@_extern(c, "probe_processor_features1") func processorFeatures1() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_call_depth") func pointerOneCallDown() -> UInt64
@_extern(c, "probe_kernel_trap") func kernelTrap()
@_extern(c, "probe_kernel_trap_unmasked") func kernelTrapUnmasked()
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64
@_extern(c, "probe_try_write") func tryWrite(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_try_forged_return") func tryForgedReturn() -> UInt64
@_extern(c, "probe_last_syndrome") func lastSyndrome() -> UInt64
@_extern(c, "probe_kernel_trap_link_value") func kernelTrapLinkValue() -> UInt64
@_extern(c, "probe_user_text_start_address") func userTextStart() -> UInt64
@_extern(c, "probe_user_main_address") func userMain() -> UInt64
@_extern(c, "probe_user_return_address") func userReturnAddress() -> UInt64
@_extern(c, "probe_roots_address") func probeRootsAddress() -> UInt64
@_extern(c, "probe_user_frame_address") func userFrameAddress() -> UInt64
@_extern(c, "probe_user_load_access_address") func userLoadAccessAddress() -> UInt64
@_extern(c, "probe_user_load_fixup_address") func userLoadFixupAddress() -> UInt64

struct ProbeRoots: ~Copyable {
  let host: ArmFinishedKernelRoot
  let user: ArmFinishedUserRoot
}

let pageBytes: UInt64 = 16384
let imageOffset: UInt64 = 0xffff_8000_0000_0000
/// Where one table page of the kernel root is mapped a second time, so the
/// probe can make the live edit a kernel makes through its gated writer.
let tableAlias: UInt64 = 0xffff_a000_0000_0000
/// A frame the alias page names until the harness points it at a table page.
let aliasPlaceholder: UInt64 = 0x4140_0000
/// Shadow stacks, each one page above an unmapped guard page.
let shadowBase: UInt64 = 0xffff_b000_0000_0000
let bootShadow = (shadowBase + pageBytes)..<(shadowBase + 2 * pageBytes)
let secondShadow = (shadowBase + 3 * pageBytes)..<(shadowBase + 4 * pageBytes)
let exceptionShadow = (shadowBase + 5 * pageBytes)..<(shadowBase + 6 * pageBytes)

// QEMU's virt machine has RAM from 1 GiB; run.sh gives it 128 MiB. These
// frames lie above the image and are used by nothing else.
let kernelTables: UInt64 = 0x4100_0000
let kernelTablePages: UInt64 = 16
let transitionTables: UInt64 = 0x4110_0000
let bootShadowFrame: UInt64 = 0x4130_0000
let secondShadowFrame: UInt64 = 0x4130_4000
let exceptionShadowFrame: UInt64 = 0x4130_8000
let userTables: UInt64 = 0x4160_0000
let userTablePages: UInt64 = 16
let userStackFrame: UInt64 = 0x4170_0000
let userTCBFrame: UInt64 = 0x4170_4000
let userShadowFrame: UInt64 = 0x4170_8000

let userCodePage: UInt64 = 1 << 32
let userOrdinaryBase: UInt64 = 1 << 43
let userTCBPage = userOrdinaryBase + pageBytes
let userShadow = (userOrdinaryBase + 3 * pageBytes)..<(userOrdinaryBase + 4 * pageBytes)
let userStack = (userOrdinaryBase + 16 * pageBytes)..<(userOrdinaryBase + 17 * pageBytes)

// One CPU runs this image with interrupts masked; each word is written by
// the only code that owns it.
nonisolated(unsafe) var secondRan: UInt64 = 0
nonisolated(unsafe) var dispatches: UInt64 = 0
nonisolated(unsafe) var nestedDispatches: UInt64 = 0
nonisolated(unsafe) var threadWorks: UInt64 = 0
nonisolated(unsafe) var interruptedPointer: UInt64 = 0
nonisolated(unsafe) var outerExceptionPointer: UInt64 = 0
nonisolated(unsafe) var userTraps: UInt64 = 0

/// The features the CPU reports, as the admission code would hand them on.
func features() -> ArmOptionalProcessorFeatures {
  var value = ArmOptionalProcessorFeatures(rawValue: 0)
  if memoryFeatures3() & 0xf != 0 { value.insert(.translationControl2) }
  if (memoryFeatures3() >> 8) & 0xf != 0 { value.insert(.stage1PermissionIndirection) }
  if (processorFeatures1() >> 44) & 0xf != 0 { value.insert(.gcs) }
  return value
}

func asidBits() -> UInt8 { (memoryFeatures() >> 4) & 0xf == 2 ? 16 : 8 }

func configuration() -> ArmEL2TranslationConfiguration? {
  let bits: UInt8
  switch memoryFeatures() & 0xf {
  case 0: bits = 32
  case 1: bits = 36
  case 2: bits = 40
  case 3: bits = 42
  case 4: bits = 44
  case 5: bits = 48
  case 6: bits = 52
  default: return nil
  }
  return ArmEL2TranslationConfiguration(
    physicalAddressBits: bits, asidBits: asidBits(), layout: .guarded,
    machineWideFeatures: features())
}

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  let present = features()
  guard present.contains(.gcs), present.contains(.stage1PermissionIndirection),
    present.contains(.translationControl2)
  else { return 0 }
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text < 0xffff_0000_0000_0000, text & 16383 == 0, rodata & 16383 == 0,
    data & 16383 == 0, end & 16383 == 0, end <= kernelTables
  else { return 2 }

  // Invariant: With the MMU off these integers are physical addresses of RAM
  // that run.sh's 128 MiB machine has and that nothing else uses: they lie
  // above the image (checked against `end`), are 16 KiB aligned, and each
  // extent is the page count given.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(kernelTables)),
    let transitionBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(transitionTables)),
    let directBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(transitionTables + 0x10_0000))
  else { return 3 }
  // A root of the direct layout has no shadow-stack permission to give.
  guard
    var direct = unsafe ArmKernelTranslation(
      backing: UnsafeMutableRawBufferPointer(start: directBase, count: 4 * 16384),
      physical: transitionTables + 0x10_0000),
    !direct.insertShadowStack(virtual: bootShadow.lowerBound, physical: bootShadowFrame),
    direct.insert(
      virtual: bootShadow.lowerBound, physical: bootShadowFrame, write: true, execute: false),
    !direct.protectShadowStack(virtual: bootShadow.lowerBound, physical: bootShadowFrame)
  else { return 4 }
  guard
    var kernel = unsafe ArmKernelTranslation(
      backing: UnsafeMutableRawBufferPointer(
        start: kernelBase, count: Int(kernelTablePages) * 16384),
      physical: kernelTables, layout: .guarded),
    var transition = unsafe ArmTransitionTranslation(
      backing: UnsafeMutableRawBufferPointer(start: transitionBase, count: 4 * 16384),
      physical: transitionTables)
  else { return 5 }

  var page = text
  while page < end {
    guard
      kernel.insert(
        virtual: page + imageOffset, physical: page, write: page >= data, execute: page < rodata)
    else { return 6 }
    page += pageBytes
  }
  // The boot thread's and the CPU's exception shadow stacks are shadow-stack
  // pages from the start. The second thread's is data until its first
  // return address has been stored.
  guard kernel.insertShadowStack(virtual: bootShadow.lowerBound, physical: bootShadowFrame),
    kernel.insertShadowStack(virtual: exceptionShadow.lowerBound, physical: exceptionShadowFrame),
    kernel.insert(
      virtual: secondShadow.lowerBound, physical: secondShadowFrame, write: true, execute: false),
    kernel.mapsShadowStackPage(bootShadow.lowerBound, physical: bootShadowFrame),
    !kernel.mapsPrivateDataPage(bootShadow.lowerBound, physical: bootShadowFrame),
    !kernel.mapsShadowStackPage(secondShadow.lowerBound, physical: secondShadowFrame)
  else { return 8 }

  // The writer refuses to map a root's own table pages, which is what keeps
  // a kernel's tables out of reach of an ordinary store. A kernel edits a
  // live leaf through its gated writer (section 25.2.1); this harness stands
  // in for one by pointing one alias page at the table page that holds the
  // second shadow stack's leaf, with stores made while translation is off.
  guard
    kernel.insert(virtual: tableAlias, physical: aliasPlaceholder, write: true, execute: false),
    let target = physicalLeafCell(secondShadow.lowerBound),
    let alias = physicalLeafCell(tableAlias)
  else { return 7 }
  let aliasLeaf = armKernelPage(target & ~(pageBytes - 1), access: .data, layout: .guarded)
  guard aliasLeaf != 0 else { return 7 }
  store(alias, 0, aliasLeaf)

  // The proof a CPU needs before it turns the stack on: refused without the
  // feature, with a stack that is still data, and with overlapping extents.
  guard
    ArmKernelShadowStacks(
      tables: kernel, machineWideFeatures: present.subtracting(.gcs), thread: bootShadow,
      threadPhysical: bootShadowFrame, exception: exceptionShadow,
      exceptionPhysical: exceptionShadowFrame) == nil,
    ArmKernelShadowStacks(
      tables: kernel, machineWideFeatures: present, thread: secondShadow,
      threadPhysical: secondShadowFrame, exception: exceptionShadow,
      exceptionPhysical: exceptionShadowFrame) == nil,
    ArmKernelShadowStacks(
      tables: kernel, machineWideFeatures: present, thread: bootShadow,
      threadPhysical: bootShadowFrame, exception: bootShadow,
      exceptionPhysical: bootShadowFrame) == nil,
    let stacks = ArmKernelShadowStacks(
      tables: kernel, machineWideFeatures: present, thread: bootShadow,
      threadPhysical: bootShadowFrame, exception: exceptionShadow,
      exceptionPhysical: exceptionShadowFrame),
    stacks.threadPointer == bootShadow.upperBound,
    stacks.exceptionPointer == exceptionShadow.upperBound
  else { return 9 }

  // Build the first user root while physical memory is directly addressable.
  // The user text input section is page-aligned in Boot.S; only its first
  // page is executable at EL0.  The TCB, ordinary stack and control stack are
  // distinct frames and their descriptors come from the package's guarded
  // permission layout.
  let userText = userTextStart()
  let userEntryPhysical = userMain()
  guard userText & 16383 == 0, userEntryPhysical > userText,
    userEntryPhysical - userText >= 4, userEntryPhysical - userText < pageBytes - 4,
    let userBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(userTables))
  else { return 13 }
  guard
    var user = unsafe ArmUserTranslation(
      backing: UnsafeMutableRawBufferPointer(
        start: userBase, count: Int(userTablePages) * 16384),
      physical: userTables, layout: .guarded),
    user.insert(
      virtual: userCodePage, physical: userText, write: false, execute: true),
    user.insert(
      virtual: userTCBPage, physical: userTCBFrame, write: true, execute: false),
    user.insert(
      virtual: userStack.lowerBound, physical: userStackFrame, write: true, execute: false),
    user.insertControlPage(virtual: userShadow.lowerBound, physical: userShadowFrame)
  else { return 14 }
  let userEntry = userCodePage + userEntryPhysical - userText
  guard
    let control = ArmInitialControlStack(
      tables: user, shadow: userShadow, physical: userShadowFrame, stackBytes: pageBytes),
    control.pointer == userShadow.upperBound - 8,
    let state = ArmInitialState(
      tables: user, entry: userEntry, imageRX: userCodePage..<userCodePage + pageBytes,
      bootstrapChannel: 1, stack: userStack, tcb: userTCBPage, controlStack: control),
    let frameBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(userFrameAddress())),
    unsafe state.writeTrapFrame(
      into: UnsafeMutableRawBufferPointer(
        start: frameBase, count: ArmTrapLayout.allocationSize)),
    let finishedUser = user.finish()
  else { return 15 }

  guard armMapEnableTrampoline(into: &transition) else { return 10 }
  guard let finishedKernel = kernel.finish(), let finishedTransition = transition.finish(),
    let configuration = configuration()
  else { return 11 }
  // The finished roots are move-only proofs. Put them in pinned probe memory
  // before translation so the high-half continuation can borrow the same
  // proofs when it publishes the user root.
  unsafe UnsafeMutablePointer<ProbeRoots>(bitPattern: UInt(probeRootsAddress()))!.initialize(
    to: ProbeRoots(host: finishedKernel, user: finishedUser))
  let roots = unsafe UnsafePointer<ProbeRoots>(bitPattern: UInt(probeRootsAddress()))!
  // armEnableTranslation's precondition: the indirection registers hold the
  // configuration's values before the MMU goes on.
  guard let tcr2 = configuration.translationControl2,
    let pir = configuration.permissionIndirection,
    let pire0 = configuration.userPermissionIndirection
  else { return 11 }
  armWriteEL2PermissionIndirection(pir)
  armWriteEL0PermissionIndirection(pire0)
  armWriteEL2TranslationControl2(tcr2)
  let systemControl = armReadEL2SystemControl() | 1 | (1 << 2) | (1 << 12) | (1 << 19)
  _ = armEnableTranslation(
    transition: finishedTransition, kernel: roots.pointee.host, configuration: configuration,
    systemControl: systemControl, continuation: highEntry() + imageOffset,
    stackTop: bootStackTop() + imageOffset, argument: 0)
  return 12
}

/// Read `address`, or nil when the access faults.
func read(_ address: UInt64) -> UInt64? {
  var value: UInt64 = 0
  // Invariant: `value` is a live local for the whole call, which stores at
  // most one word through the pointer.
  let completed = withUnsafeMutablePointer(to: &value) { unsafe tryRead(address, $0) }
  return completed == 1 ? value : nil
}

/// Exception class of the last recovered fault (ESR_EL2.EC) and whether it
/// is a permission fault.
func lastFault() -> (kind: UInt64, permission: Bool) {
  let syndrome = lastSyndrome()
  return ((syndrome >> 26) & 0x3f, syndrome & 0x3c == 0x0c)
}

// Invariant: `address` is a 16-byte-aligned block Boot.S reserves and
// `offset` a word offset inside it.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

/// Physical address of the level-three entry that translates `virtual` in
/// the kernel root being built. Called with translation off, when a physical
/// address is the address.
func physicalLeafCell(_ virtual: UInt64) -> UInt64? {
  var table = kernelTables
  var level: UInt8 = 0
  while level < 3 {
    let link = load(table, Int(armWalkIndex(virtual, level: level)) * 8)
    let child = link & 0x0000_ffff_ffff_c000
    guard link & 3 == 3, child >= kernelTables,
      child < kernelTables + kernelTablePages * pageBytes
    else { return nil }
    table = child
    level += 1
  }
  return table + armWalkIndex(virtual, level: 3) * 8
}

/// Address, through the alias page, of the level-three entry that translates
/// the second shadow stack's page in the live kernel root.
func leafEntry(_ virtual: UInt64) -> UInt64? {
  virtual == secondShadow.lowerBound ? tableAlias + armWalkIndex(virtual, level: 3) * 8 : nil
}

func context(_ index: UInt64) -> UInt64 { contextsAddress() + index * 1024 }

func within(_ pointer: UInt64, _ range: Range<UInt64>) -> Bool {
  pointer > range.lowerBound && pointer <= range.upperBound && pointer & 7 == 0
}

/// Non-faulting reads of live kernel guarded-control memory for the
/// architectural walker. `try_read` is the probe's safe memory primitive: a
/// translation or permission failure is nil evidence, never a guessed word.
struct ProbeKernelGuardedMemory: ArmCallChainMemory {
  mutating func readWord(at address: UInt64) -> UInt64? {
    read(address)
  }
}

/// Non-faulting reads of the current user thread's guarded-control memory
/// through user permissions. Kernel shadow memory is privileged and can use
/// `try_read`; user shadow memory is deliberately not privileged-readable, so
/// the same architectural walker must receive an unprivileged user-load
/// authority just as a composition's safe-copy reader would. Dispatch below
/// recognizes only this primitive's exact architectural access/fixup pair.
struct ProbeUserGuardedMemory: ArmCallChainMemory {
  mutating func readWord(at address: UInt64) -> UInt64? {
    var value: UInt64 = 0
    // Invariant: `value` is a live local for the whole access, which stores
    // at most one word through the pointer.
    let completed = withUnsafeMutablePointer(to: &value) {
      unsafe armLoadUserWordUnprivileged(address: address, into: $0)
    }
    return completed ? value : nil
  }
}

/// Prove that the walker sees the interrupted boot thread's live kernel GCS
/// in the same order hardware returns consume it. The first answer is the x30
/// value `probe_kernel_trap` captured immediately before its SVC; that is not
/// memory the walker already read. The second is the assembly return point of
/// the call that entered `probe_guarded`. Anything else means the walker's
/// architectural pop order has diverged from hardware, even if both happen to
/// contain nonzero entries.
func validatesKernelGuardedPopOrder(_ frameAddress: UInt64) -> Bool {
  guard let frameBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(frameAddress)),
    let window = ArmGuardedControlStackWindow(
      baseAddress: bootShadow.lowerBound, length: bootShadow.upperBound - bootShadow.lowerBound),
    let walker = ArmGuardedControlCallChainWalker(window: window, depth: 8)
  else { return false }
  let bytes = unsafe UnsafeMutableRawBufferPointer(
    start: frameBase, count: ArmTrapLayout.allocationSize)
  guard case .some(let frame) = unsafe ArmTrapFrame(bytes: bytes) else { return false }
  var memory = ProbeKernelGuardedMemory()
  let chain = frame.captureGuardedControlCallChain(walker: walker, memory: &memory)
  let trapReturn = kernelTrapLinkValue()
  return chain.termination == .complete && chain.count == 2
    && chain[0] == trapReturn && trapReturn != 0
    && chain[1] == guardedReturnAddress()
    && chain[2] == nil
}

/// Prove the same architectural order on the live user GCS. The expected
/// first answer is the user-virtual address of the instruction after the
/// checked user call, derived from the user mapping rather than from the
/// shadow memory being tested. After that return has completed the initial
/// zero end marker is all that remains, so the second syscall must capture a
/// complete empty chain.
func validatesUserGuardedPopOrder(_ frameAddress: UInt64, firstTrap: Bool) -> Bool {
  guard let frameBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(frameAddress)),
    let window = ArmGuardedControlStackWindow(
      baseAddress: userShadow.lowerBound, length: userShadow.upperBound - userShadow.lowerBound),
    let walker = ArmGuardedControlCallChainWalker(window: window, depth: 8)
  else { return false }
  let bytes = unsafe UnsafeMutableRawBufferPointer(
    start: frameBase, count: ArmTrapLayout.allocationSize)
  guard case .some(let frame) = unsafe ArmTrapFrame(bytes: bytes) else { return false }
  var memory = ProbeUserGuardedMemory()
  let chain = frame.captureGuardedControlCallChain(walker: walker, memory: &memory)
  guard chain.termination == .complete else { return false }
  if firstTrap {
    let expected = userCodePage + userReturnAddress() - userTextStart()
    return chain.count == 1 && chain[0] == expected && chain[1] == nil
  }
  return chain.count == 0 && chain[0] == nil
}

@_cdecl("probe_high")
public func probeHigh(_ argument: UInt64) -> UInt64 {
  // The walker's view of a shadow-stack page: an ordinary load reads it, an
  // ordinary store is a permission fault, whether or not GCS is on.
  let top = bootShadow.upperBound - 8
  guard read(top) == 0 else { return 0x20 }
  guard tryWrite(top, 1) == 0 else { return 0x2b }
  guard lastFault().permission, lastFault().kind == 0x25 else { return 0x2c }
  guard read(top) == 0, read(bootShadow.lowerBound - 8) == nil else { return 0x2d }
  // Without return checking a forged return is simply taken.
  guard tryForgedReturn() == 1 else { return 0x21 }

  // The second thread: its first return address is stored while the page is
  // data, then the page becomes a shadow-stack page in the live root.
  let secondTop = secondShadow.upperBound - 8
  guard
    unsafe initializeArmMachineContext(
      storage: context(1), stackTop: secondStackTop(), entry: secondEntry(), argument: 7,
      shadowStackPointer: secondTop),
    let seeded = read(secondTop), seeded != 0,
    seeded == load(context(1), ArmMachineContextLayout.x30),
    let entry = leafEntry(secondShadow.lowerBound),
    read(entry) == armKernelPage(secondShadowFrame, access: .data, layout: .guarded)
  else { return 0x22 }
  let shadow = armKernelShadowStackPage(secondShadowFrame, layout: .guarded)
  guard shadow != 0, tryWrite(entry, shadow) == 1 else { return 0x23 }
  armInvalidateLocalStage1()
  guard read(secondTop) == seeded, tryWrite(secondTop, 0) == 0, lastFault().permission
  else { return 0x24 }

  // Invariant: both extents were proved against the unpublished root by
  // probe_boot (the checked initializer), and the features with them.
  guard
    let stacks = unsafe ArmKernelShadowStacks(
      uncheckedThread: bootShadow, exception: exceptionShadow, format: .bits48)
  else { return 0x25 }
  // No per-CPU block: nowhere to publish the exception shadow stack.
  let continuation = guardedEntry()
  let stackTop = bootStackTop()
  guard !armKernelShadowStackActive(),
    unsafe !stacks.enter(continuation: continuation, stackTop: stackTop, argument: 0x1234)
  else { return 0x26 }
  var offset = 0
  while offset < ArmPerCPUExceptionLayout.minimumSize {
    store(perCPUAddress(), offset, 0)
    offset += 8
  }
  let perCPU = perCPUAddress()
  guard let section = ArmPerCPUSection(), let stride = section.blockStride, stride <= 128,
    unsafe section.initializeBlock(
      base: perCPU,
      control: ArmPerCPUControl(
        exceptionStackTop: exceptionStackTop(), speculation: .none,
        threadStackTop: bootStackTop(), processor: 0)),
    armInstallPerCPUBase(perCPU), !armKernelShadowStackActive()
  else { return 0x27 }
  // A CPU inside an exception may not turn it on, and a stack top that is
  // not one is refused.
  store(perCPUAddress(), ArmPerCPUExceptionLayout.exceptionNesting, 1)
  guard unsafe !stacks.enter(continuation: continuation, stackTop: stackTop, argument: 0x1234)
  else { return 0x28 }
  store(perCPUAddress(), ArmPerCPUExceptionLayout.exceptionNesting, 0)
  guard unsafe !stacks.enter(continuation: continuation, stackTop: stackTop - 8, argument: 0x1234),
    unsafe !stacks.enter(continuation: continuation, stackTop: 0, argument: 0x1234),
    armReadGCSControl() & 1 == 0, !armKernelShadowStackActive()
  else { return 0x29 }
  _ = unsafe stacks.enter(continuation: continuation, stackTop: stackTop, argument: 0x1234)
  return 0x2a
}

/// The boot thread, on its guarded control stack.
@_cdecl("probe_guarded")
func guarded(_ argument: UInt64) -> Never {
  guard argument == 0x1234, armKernelShadowStackActive(),
    armReadGCSControl() == ArmKernelShadowStacks.control
  else { fail(0x30) }
  // Calls push: the entry call's return address is the first entry, and
  // each further call is one entry lower.
  let here = armReadGCSPointer()
  guard within(here, bootShadow), read(bootShadow.upperBound - 8) ?? 0 != 0,
    pointerOneCallDown() == here - 8, armReadGCSPointer() == here
  else { fail(0x31) }

  // A return to an address the call did not push is refused by the CPU, and
  // so is an ordinary store into the stack.
  guard tryForgedReturn() == 0, lastFault().kind == 0x2d, armReadGCSPointer() == here
  else { fail(0x32) }
  guard tryWrite(here, 0) == 0, lastFault().permission, lastFault().kind == 0x25,
    tryWrite(bootShadow.upperBound - 8, 0) == 0
  else { fail(0x33) }

  // Two threads, each on its own shadow stack.
  unsafe switchArmMachineContextGCS(save: context(0), restore: context(1))
  guard secondRan == 1, armReadGCSPointer() == here, armKernelShadowStackActive() else {
    fail(0x34)
  }

  // Exceptions: the package's vectors, dispatcher below.
  guard unsafe installArmExceptionVectors(table: vectorsAddress()) else { fail(0x35) }
  kernelTrap()
  guard dispatches == 1, nestedDispatches == 1, threadWorks == 0,
    armReadGCSPointer() == here,
    load(perCPUAddress(), ArmPerCPUExceptionLayout.exceptionNesting) == 0
  else { fail(0x36) }
  // The exception shadow stack is empty again: a second exception starts
  // where the first did.
  let firstOuter = outerExceptionPointer
  kernelTrapUnmasked()
  guard dispatches == 2, nestedDispatches == 2, threadWorks == 1,
    outerExceptionPointer == firstOuter, armReadGCSPointer() == here
  else { fail(0x37) }

  // User GCS: publish the user root built against the unpublished tables in
  // probe_boot, enable EL0 control-flow enforcement through the production
  // activation boundary, and enter the validated first frame. The syscall
  // dispatcher below proves both capture and restoration of GCSPR_EL0;
  // reaching its second user syscall is the pass.
  guard let configuration = configuration() else { fail(0x38) }
  let roots = unsafe UnsafePointer<ProbeRoots>(bitPattern: UInt(probeRootsAddress()))!
  guard
    unsafe switchArmUserRoot(
      roots.pointee.user, host: roots.pointee.host, asid: 1, asidBits: asidBits(),
      configuration: configuration)
  else { fail(0x39) }
  guard unsafe armPublishUserGuardedControlStack(machineWideFeatures: features()) else {
    fail(0x3a)
  }
  unsafe enterArmUserFrame(frame: userFrameAddress(), kernelStackTop: bootStackTop())
}

@_cdecl("probe_second")
func second(_ argument: UInt64) -> Never {
  let pointer = armReadGCSPointer()
  let sp = stackPointer()
  guard argument == 7, within(pointer, secondShadow), sp < secondStackTop(),
    sp >= secondStackTop() - 32768, pointerOneCallDown() == pointer - 8
  else { fail(0x40) }
  secondRan = 1
  unsafe switchArmMachineContextGCS(save: context(1), restore: context(0))
  fail(0x41)
}

/// Runs on the per-CPU exception stack and exception shadow stack.
@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frame: UInt64, _ slot: UInt64) {
  let pointer = armReadGCSPointer()
  let sp = stackPointer()
  let saved = load(frame, ArmTrapLayout.kernelGCSPointer)
  guard within(pointer, exceptionShadow), sp < exceptionStackTop(),
    sp >= exceptionStackTop() - 32768, pointerOneCallDown() == pointer - 8
  else { fail(0x50) }
  let syndrome = ArmExceptionSyndrome(rawValue: load(frame, ArmTrapLayout.esr))
  if syndrome.exceptionClass == .dataAbortCurrent {
    // The user-shadow walker reads through the production LDTR primitive.
    // Its exact access/fixup pair is the non-faulting memory authority: only
    // that one faulting instruction is redirected, so an unrelated kernel
    // data abort remains fatal evidence instead of being hidden here.
    guard load(frame, ArmTrapLayout.elr) == userLoadAccessAddress() else { fail(0x56) }
    store(frame, ArmTrapLayout.elr, userLoadFixupAddress())
    return
  }
  guard syndrome.exceptionClass == .svc64 else { fail(0x51) }
  if slot == UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue) {
    let initialPointer = userShadow.upperBound - 8
    let captured = load(frame, ArmTrapLayout.userGCSPointer)
    guard within(pointer, exceptionShadow), sp < exceptionStackTop(),
      sp >= exceptionStackTop() - 32768
    else { fail(0x70) }
    switch syndrome.immediate16 {
    case 0x66:
      // The SVC is inside the user call: the entry is live and exactly one
      // return-address entry below the initial end marker. Walk it through the
      // production walker and compare the first answer with the user-virtual
      // return target the hardware will actually consume.
      guard userTraps == 0, captured == initialPointer - 8,
        validatesUserGuardedPopOrder(frame, firstTrap: true)
      else { fail(0x71) }
      userTraps = 1
    case 0x67:
      // The first return restored that pointer exactly, the checked user ret
      // popped it, and this second trap captured the initial end marker. The
      // walker must agree that no live return entries remain.
      guard userTraps == 1, captured == initialPointer,
        validatesUserGuardedPopOrder(frame, firstTrap: false)
      else { fail(0x72) }
      reportPass()
      while true {}
    default:
      fail(0x73)
    }
    return
  }
  guard slot == UInt64(ArmExceptionVectorSlot.currentSPxSync.rawValue) else { fail(0x50) }
  switch syndrome.immediate16 {
  case 0x55, 0x56:
    // First level: the frame holds the thread's pointer, and this CPU's
    // exception shadow stack was empty. On the 0x55 trap the live walker also
    // proves its pop order against the interrupted call's independently saved
    // x30 target before hardware resumes and consumes that entry.
    guard within(saved, bootShadow),
      load(perCPUAddress(), ArmPerCPUExceptionLayout.exceptionNesting) == 1,
      syndrome.immediate16 != 0x55 || validatesKernelGuardedPopOrder(frame)
    else { fail(0x52) }
    interruptedPointer = saved
    outerExceptionPointer = pointer
    dispatches &+= 1
    // A nested exception stays on the exception shadow stack, below this
    // dispatcher's entries, and returns to it.
    asmNestedTrap()
    guard armReadGCSPointer() == pointer else { fail(0x53) }
    if syndrome.immediate16 == 0x56 { unsafe armRequestThreadWork() }
  case 0x57:
    guard within(saved, exceptionShadow), saved <= outerExceptionPointer, pointer < saved,
      load(perCPUAddress(), ArmPerCPUExceptionLayout.exceptionNesting) == 2
    else { fail(0x54) }
    nestedDispatches &+= 1
  default:
    fail(0x55)
  }
}

@_extern(c, "probe_nested_trap") func asmNestedTrap()

/// Runs on the interrupted thread's kernel stack and its own shadow stack.
@_cdecl("tarwin_aarch64_thread_work")
func threadWork(_ frame: UInt64, _ slot: UInt64) {
  let pointer = armReadGCSPointer()
  let sp = stackPointer()
  guard unsafe armTakeThreadWork(), within(pointer, bootShadow),
    // The call into this function is the one entry pushed since.
    pointer == interruptedPointer - 16,
    load(frame, ArmTrapLayout.kernelGCSPointer) == interruptedPointer,
    sp < bootStackTop(), sp >= bootStackTop() - 65536,
    load(perCPUAddress(), ArmPerCPUExceptionLayout.exceptionNesting) == 0
  else { fail(0x60) }
  threadWorks &+= 1
}

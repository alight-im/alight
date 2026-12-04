// Runs Tarwin's switch of the x64 boot CPU into five-level paging on a CPU.
//
// `probe_boot` runs at physical addresses on the boot loader's four-level
// identity map, as section 6.6 hands the kernel a CPU. It builds five-level
// kernel tables for the image, the five-level transition root and the
// four-level hop root with the package's table writers, publishes the switch
// page and switches. `probe_high` then runs at the image's linked address,
// which only five-level paging can translate, and checks the CPU's mode, the
// roots, that the published stack and argument arrived, and that the
// identity mappings are gone once the transition root is retired.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchX64

@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_features") func features() -> UInt64
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64
@_extern(c, "probe_try_write") func tryWrite(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_last_fault") func lastFaultWord() -> UInt64
@_extern(c, "probe_note_unavailable") func noteUnavailable()

/// Upper-half address of physical address `pa` of the image: the first
/// address of the five-level kernel half, below the four-level one.
let imageOffset: UInt64 = 0xff00_0000_0000_0000
/// A page mapped far from the image, in another top-level entry.
let aliasAddress: UInt64 = 0xff80_1234_5678_9000

// run.sh gives the machine RAM from address 0 and Boot.S identity-maps the
// first 128 MiB. The image is in the first 16 MiB; these frames follow it.
let kernelTables: UInt64 = 0x100_0000
let kernelTablePages = 24
let transitionTables: UInt64 = 0x110_0000
let transitionTablePages = 8
let hopTables: UInt64 = 0x118_0000
let hopTablePages = 8
let switchPage: UInt64 = 0x120_0000
let aliasFrame: UInt64 = 0x130_0000
let argumentMark: UInt64 = 0x5a5a_0000_0000_0000

func physicalBits() -> UInt8 { UInt8(truncatingIfNeeded: features() >> 8) }

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text < imageOffset, text & 4095 == 0, rodata & 4095 == 0, data & 4095 == 0,
    end & 4095 == 0, end <= kernelTables
  else { return 2 }
  guard !x64FiveLevelPagingActive() else { return 3 }

  // Invariant: On the boot identity map these integers are physical
  // addresses of RAM that run.sh's machine has, that Boot.S's identity map
  // covers and that nothing else uses: they lie above the image (checked
  // against `end`), are 4 KiB aligned, and each extent is the page count
  // given.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(kernelTables)),
    let transitionBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(transitionTables)),
    let hopBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(hopTables)),
    let pageBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(switchPage)),
    let aliasBase = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(aliasFrame))
  else { return 4 }
  let page = unsafe UnsafeMutableRawBufferPointer(start: pageBase, count: 4096)
  guard
    var kernel = unsafe X64KernelTranslation(
      backing: UnsafeMutableRawBufferPointer(start: kernelBase, count: kernelTablePages * 4096),
      physical: kernelTables, paBits: physicalBits(), la57: true),
    var transition = unsafe X64TransitionTranslation(
      backing: UnsafeMutableRawBufferPointer(
        start: transitionBase, count: transitionTablePages * 4096),
      physical: transitionTables, paBits: physicalBits(), la57: true),
    var hop = unsafe X64TransitionTranslation(
      backing: UnsafeMutableRawBufferPointer(start: hopBase, count: hopTablePages * 4096),
      physical: hopTables, paBits: physicalBits(), la57: false)
  else { return 5 }

  // The image at its linked addresses, W^X, and one data page elsewhere.
  var address = text
  while address < end {
    guard
      kernel.insert(
        virtual: address + imageOffset, physical: address, write: address >= data,
        execute: address < rodata, global: true)
    else { return 6 }
    address += 4096
  }
  unsafe aliasBase.pointee = argumentMark
  guard
    kernel.insert(
      virtual: aliasAddress, physical: aliasFrame, write: true, execute: false, global: true),
    kernel.freezeTemplate(), transition.importKernelHalf(kernel)
  else { return 7 }

  let continuation = highEntry() + imageOffset
  let stackTop = bootStackTop() + imageOffset
  // A publication is refused while the five-level root does not map the
  // switch page, and for a root that is not five-level.
  // Invariant (for every publication below): `page` is the frame at
  // `switchPage`, identity-mapped, used by nothing else and not executing.
  guard
    unsafe !x64PublishFiveLevelSwitch(
      into: page, physical: switchPage, transition: transition, continuation: continuation,
      stackTop: stackTop, argument: argumentMark),
    unsafe !x64PublishFiveLevelSwitch(
      into: page, physical: switchPage, transition: hop, continuation: continuation,
      stackTop: stackTop, argument: argumentMark)
  else { return 8 }
  guard transition.insertIdentityCode(physical: switchPage) else { return 9 }
  // A continuation or stack outside the kernel half is refused.
  guard
    unsafe !x64PublishFiveLevelSwitch(
      into: page, physical: switchPage, transition: transition, continuation: highEntry(),
      stackTop: stackTop, argument: argumentMark),
    unsafe !x64PublishFiveLevelSwitch(
      into: page, physical: switchPage, transition: transition, continuation: continuation,
      stackTop: bootStackTop(), argument: argumentMark)
  else { return 10 }
  guard
    unsafe x64PublishFiveLevelSwitch(
      into: page, physical: switchPage, transition: transition, continuation: continuation,
      stackTop: stackTop, argument: argumentMark),
    let published = unsafe X64FiveLevelSwitch.decode(UnsafeRawBufferPointer(page)),
    published.root == transitionTables, published.continuation == continuation,
    published.stackTop == stackTop, published.argument == argumentMark
  else { return 11 }

  // The hop root maps the routine that starts the switch and the page.
  guard x64MapFiveLevelEnter(into: &hop), hop.insertIdentityCode(physical: switchPage),
    let finishedHop = hop.finishFiveLevelHop(switchPage: switchPage)
  else { return 12 }

  let bootRoot = x64ReadControl3()
  guard features() & 1 != 0 else {
    // No five-level paging on this CPU: the switch refuses and nothing
    // changed.
    // Invariant: As for the switch below; a refusal changes nothing.
    guard unsafe !x64EnterFiveLevelTranslation(hop: finishedHop),
      x64ReadControl3() == bootRoot, !x64FiveLevelPagingActive()
    else { return 13 }
    noteUnavailable()
    return 14
  }
  // Invariant: The kernel half built above maps the image, with the
  // continuation executable and the boot stack writable, at `imageOffset`;
  // the page was published above against the root that maps it; the hop
  // root maps the entry routine; interrupts are off and nothing else runs.
  _ = unsafe x64EnterFiveLevelTranslation(hop: finishedHop)
  return 15
}

/// Read `address`, or nil when the access faults.
func read(_ address: UInt64) -> UInt64? {
  var value: UInt64 = 0
  // Invariant: `value` is a live local for the whole call, which stores at
  // most one word through the pointer.
  let completed = withUnsafeMutablePointer(to: &value) { unsafe tryRead(address, $0) }
  return completed == 1 ? value : nil
}

@_cdecl("probe_high")
public func probeHigh(_ argument: UInt64) -> UInt64 {
  // Running at the linked address, which is not canonical with four levels,
  // translated by the five-level transition root, in 64-bit mode with
  // execute-disable and global pages on.
  guard argument == argumentMark, textStart() >= imageOffset,
    !x64CanonicalKernelAddress(textStart(), la57: false)
  else { return 16 }
  guard x64FiveLevelPagingActive(), x64ReadControl3() & ~4095 == transitionTables,
    x64MSR(0xc000_0080) & (1 << 11) != 0, x64MSR(0xc000_0080) & (1 << 10) != 0,
    x64ReadControl4() & (1 << 7) != 0
  else { return 17 }
  // The published stack is the one in use: a local lies just below its top.
  var local: UInt64 = 0
  let localAddress = withUnsafeMutablePointer(to: &local) { UInt64(UInt(bitPattern: $0)) }
  guard localAddress < bootStackTop(), bootStackTop() - localAddress < 4096 else { return 18 }

  // A page in another top-level entry reads and writes; the image's
  // constants do not write.
  guard read(aliasAddress) == argumentMark, tryWrite(aliasAddress, ~argumentMark) == 1,
    read(aliasAddress) == ~argumentMark
  else { return 19 }
  guard tryWrite(rodataStart(), 0) == 0, lastFaultWord() >> 32 == 14 else { return 20 }

  // The switch page's identity mapping is live, read only, until the
  // transition root is retired; afterwards the lower half is empty.
  guard read(switchPage) != nil, tryWrite(switchPage, 0) == 0 else { return 21 }
  // Invariant: `kernelTables` is the frozen template the transition root
  // imported; the probe runs wholly in the upper half with Boot.S's
  // upper-half descriptor tables.
  guard unsafe x64RetireTransitionRoot(transitionRoot: transitionTables, kernelRoot: kernelTables),
    x64ReadControl3() & ~4095 == kernelTables, x64FiveLevelPagingActive()
  else { return 22 }
  guard read(switchPage) == nil, lastFaultWord() >> 32 == 14, lastFaultWord() & 1 == 0,
    read(aliasAddress) == ~argumentMark
  else { return 23 }
  return 0
}

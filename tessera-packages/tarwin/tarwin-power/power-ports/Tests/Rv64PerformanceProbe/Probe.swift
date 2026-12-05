// Runs TarwinPowerPorts' rv64 performance port against firmware that really
// answers SBI CPPC probes and writes (this directory's machine-mode stand-in).
//
// `probe_boot` runs at physical addresses with satp = 0, as section 6.6
// hands the kernel a hart. It builds a kernel root (the image and one
// shadow-stack page) and the transition root with the architecture package's
// table writers and turns translation on. `probe_high` then runs at the
// image's linked upper-half address and makes performance requests through
// `RvPerformancePort`: firmware probing bounds what each field holds, a
// maximum is written before its desired level, values too wide never reach
// firmware, and a firmware refusal stops or propagates exactly as the port
// contract requires.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchRv64
import TarwinPower
import TarwinPowerPorts

@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_block_address") func blockAddress() -> UInt64
@_extern(c, "probe_firmware_facts") func firmwareFacts(_ which: UInt64) -> UInt64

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

  // Invariant: The kernel half built above maps the image, with the
  // continuation executable and the boot stack writable, at `imageOffset`.
  _ = unsafe enterRv64KernelTranslation(
    transition: finishedTransition, continuation: highEntry() + imageOffset,
    stackTop: bootStackTop() + imageOffset, argument: 0)
  return 9
}

/// A firmware performance register as ACPI's functional-fixed-hardware
/// description names it: type 1 in the top address bits, with the SBI
/// register number in the low 32.
func sbiRegister(_ id: UInt64, width: UInt8, offset: UInt8 = 0) -> PerformanceRegister {
  PerformanceRegister(
    space: PerformanceRegister.fixedHardware, bitWidth: width, bitOffset: offset, accessSize: 0,
    address: 1 << 60 | id)
}

/// Twelve bits of firmware's write journal for one attempted write: the
/// register's low nibble over the low byte of the value.
func writeEvent(_ register: UInt64, _ value: UInt64) -> UInt64 {
  ((register & 0xf) << 8) | (value & 0xff)
}

func journal2(_ first: UInt64, _ second: UInt64) -> UInt64 {
  (first << 12) | second
}

func journal4(_ first: UInt64, _ second: UInt64, _ third: UInt64, _ fourth: UInt64) -> UInt64 {
  (journal2(first, second) << 24) | (third << 12) | fourth
}

func journal5(
  _ first: UInt64, _ second: UInt64, _ third: UInt64, _ fourth: UInt64, _ fifth: UInt64
) -> UInt64 {
  (journal4(first, second, third, fourth) << 12) | fifth
}

@_cdecl("probe_high")
public func probeHigh() -> UInt64 {
  guard firmwareFacts(0) == 0, firmwareFacts(1) == 0, firmwareFacts(2) == 0 else { return 16 }

  // Malformed descriptions are refused before firmware is asked. A type-2
  // register is feedback rather than a request register, a nonzero bit
  // offset cannot be written whole, and memory is not this port.
  guard rvPerformanceField(sbiRegister(5, width: 32, offset: 8)) == nil else { return 17 }
  let typed = PerformanceRegister(
    space: PerformanceRegister.fixedHardware, bitWidth: 32, bitOffset: 0, accessSize: 0,
    address: 2 << 60 | 5)
  let memory = PerformanceRegister(
    space: PerformanceRegister.systemMemory, bitWidth: 32, bitOffset: 0, accessSize: 0,
    address: 1 << 60 | 5)
  guard rvPerformanceField(typed) == nil, rvPerformanceField(memory) == nil,
    firmwareFacts(0) == 0
  else { return 17 }

  // Firmware probes bound the table widths: both request registers are
  // deliberately tabled as 64 bits while firmware states the CPPC table's
  // real 32, and the read-only reference counter is tabled at its real 32.
  guard
    let desired = rvPerformanceField(sbiRegister(5, width: 64)),
    let maximum = rvPerformanceField(sbiRegister(7, width: 64)),
    let readOnly = rvPerformanceField(sbiRegister(11, width: 32))
  else { return 18 }
  guard desired.id == 5, maximum.id == 7, readOnly.id == 11,
    desired.limit == 0xffff_ffff, maximum.limit == 0xffff_ffff,
    readOnly.limit == 0xffff_ffff, firmwareFacts(0) == 3
  else { return 18 }
  guard rvPerformanceField(sbiRegister(9, width: 32)) == nil, firmwareFacts(0) == 4
  else { return 18 }

  // Three logical target slots exercise one good target, a desired-register
  // refusal after a successful maximum write, and a maximum-register refusal
  // that must stop the desired write. All writes are to the calling hart;
  // the slots are only the port's per-CPU table entries in this one-hart
  // machine.
  let targetAddress = blockAddress()
  guard targetAddress & 7 == 0,
    let targetMemory = unsafe UnsafeMutablePointer<RvPerformanceTarget>(
      bitPattern: UInt(targetAddress))
  else { return 19 }
  // Invariant: Boot.S reserves 640 bytes at this 64-byte-aligned address,
  // mapped writable for the whole run and used by nothing else. Three
  // RvPerformanceTarget values fit in it and are initialized before the
  // buffer is formed; the buffer never outlives this probe.
  unsafe targetMemory.initialize(to: RvPerformanceTarget(desired: desired, maximum: maximum))
  unsafe (targetMemory + 1).initialize(
    to: RvPerformanceTarget(desired: readOnly, maximum: maximum))
  unsafe (targetMemory + 2).initialize(
    to: RvPerformanceTarget(desired: desired, maximum: readOnly))
  let targets = unsafe UnsafeBufferPointer(start: targetMemory, count: 3)
  let port = RvPerformancePort(targets: targets)
  guard port.drives(cpu: 0), port.drives(cpu: 1), port.drives(cpu: 2),
    !port.drives(cpu: 3), !port.drives(cpu: -1)
  else { return 19 }

  // A valid request reaches the maximum first and the desired level second,
  // with the control value intact in both firmware writes.
  let first = journal2(writeEvent(7, 0x40), writeEvent(5, 0x40))
  guard port.request(0x40, cpu: 0), firmwareFacts(1) == 2, firmwareFacts(2) == first
  else { return 20 }

  // A value wider than the firmware-probed thirty-two bits is refused
  // before either write, as are an out-of-range CPU and an undriven target.
  guard !port.request(0x1_0000_0000, cpu: 0),
    !port.request(0x40, cpu: 3), firmwareFacts(1) == 2, firmwareFacts(2) == first
  else { return 21 }

  // When the read-only register is the desired field, the maximum write
  // succeeds first and the desired refusal is reported. Firmware sees both
  // attempts in that order.
  let afterDesiredRefusal = journal4(
    writeEvent(7, 0x40), writeEvent(5, 0x40),
    writeEvent(7, 0x20), writeEvent(11, 0x20))
  guard !port.request(0x20, cpu: 1), firmwareFacts(1) == 4,
    firmwareFacts(2) == afterDesiredRefusal
  else { return 22 }

  // When the maximum itself is refused, the desired register is never
  // written: the hart cannot be left above the cap the port failed to set.
  let afterMaximumRefusal = journal5(
    writeEvent(7, 0x40), writeEvent(5, 0x40),
    writeEvent(7, 0x20), writeEvent(11, 0x20),
    writeEvent(11, 0x20))
  guard !port.request(0x20, cpu: 2), firmwareFacts(1) == 5,
    firmwareFacts(2) == afterMaximumRefusal
  else { return 23 }

  // The refusals do not damage later use of the working target.
  guard port.request(0x30, cpu: 0), firmwareFacts(1) == 7 else { return 24 }
  return 0
}

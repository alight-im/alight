import KCore
import Tarboot
import TarwinBoot

// On-target proof of what tarboot's x64 application does between processor
// admission and the kernel's first instruction (Tarwin.md section 6.6;
// decision BO-069), on a machine whose processors Tarwin does not admit:
// no emulator here has every section 5.1 feature, so the application itself
// stops at TARWIN-B0004 there.
//
// The probe uses the application's own code (../../uefi/x64/Machine.swift
// and Entry.S) in the application's order: evidence from every processor,
// each read on that processor; ExitBootServices; INIT to the application
// processors; the switch to tarboot's identity map; the entry-state check
// TarwinBoot applies before any transfer; the jump with rdi set. What it
// leaves out is everything the QEMU boot checks of the other architectures
// already cover: admission, slots, the boot set and its measurement.

@_silgen_name("probe_serial")
func serialByte(_ byte: UInt64)
@_silgen_name("probe_control")
func controlRegister(_ which: UInt64) -> UInt64
@_silgen_name("probe_enable_global_pages")
func enableGlobalPages()
@_silgen_name("probe_five_level")
func fiveLevelRoutine(_ count: UnsafeMutablePointer<UInt64>) -> UnsafeRawPointer
@_silgen_name("probe_kernel_address")
func standInKernel() -> UnsafeRawPointer

func serial(_ text: StaticString) {
  for index in 0..<text.utf8CodeUnitCount { serialByte(UInt64(text.utf8Start[index])) }
}

func serial(hex value: UInt64) {
  for shift in stride(from: 60, through: 0, by: -4) {
    let digit = (value >> UInt64(shift)) & 15
    serialByte(digit < 10 ? 48 + digit : 87 + digit)
  }
}

func line(_ label: StaticString, _ value: UInt64) {
  serial(label)
  serial(hex: value)
  serial("\r\n")
}


/// The stand-in kernel: reports what it was entered with.
@_cdecl("probe_kernel")
func kernel(_ tbib: UInt64) {
  line("X64-PROBE kernel-rdi=", tbib)
  line("X64-PROBE kernel-cr3=", controlRegister(0))
  line("X64-PROBE kernel-cr4=", controlRegister(1))
  serial("X64-PROBE DONE\r\n")
}

func fail(_ reason: StaticString) -> Never {
  serial("X64-PROBE FAIL: ")
  serial(reason)
  serial("\r\n")
  stopProcessor()
}

@_cdecl("efi_main")
public func efiMain(_ image: UnsafeRawPointer?, _ system: UnsafeRawPointer?) -> UInt {
  guard let image, let system, let firmware = FirmwareBootServices(image: image, system: system),
    let work = firmware.reserveLoaderPages(1024)
  else { return efiUnsupported }
  arena = Arena(next: work.base, end: work.base + work.length)
  guard let map = arena.bytes(1 << 17, alignment: 4096),
    var regions = arena.array(FirmwareRegion.self, 2048),
    let words = arena.array(UInt64.self, 46)?.baseAddress,
    let seen = arena.bytes(4096),
    let inventoryScratch = arena.array(FirmwareProcessor.self, 4096),
    let block = firmware.reserveLoaderPages(1),
    let tables = firmware.locateTables(), tables.rsdp != 0,
    let regionCount = firmware.memoryMapSnapshot(map: map, into: &regions), regionCount > 0
  else { return efiUnsupported }
  let snapshot = UnsafeBufferPointer(rebasing: regions[..<regionCount])
  guard
    let processorCount = firmwareProcessors(
      tables, family: .x64, in: snapshot, into: inventoryScratch), processorCount > 0
  else { return efiUnsupported }
  let inventory = UnsafeBufferPointer(rebasing: inventoryScratch[..<processorCount])
  line("X64-PROBE processors=", UInt64(processorCount))

  // Every processor reports its own evidence. Two processors of one machine
  // may be identical in every CPUID word, so what shows that each ran the
  // probe itself is the hardware identifier it wrote, which
  // `visitProcessors` requires to be the one firmware named.
  var reported: UInt64 = 0
  let survey = visitProcessors(
    firmware: firmware, inventory: inventory, words: words, seen: seen
  ) { evidence in
    guard admitX64ProcessorEvidence(evidence) != nil, evidence[0] >= 7 else {
      return "a CPU did not report its features"
    }
    reported += 1
    return nil
  }
  if let refusal = survey.refusal {
    serial("X64-PROBE FAIL: ")
    serial(refusal)
    serial("\r\n")
    return efiUnsupported
  }
  line("X64-PROBE reported=", reported)
  line("X64-PROBE boot-processor=", survey.bootHardwareID)
  for processor in inventory where processor.hardwareID != survey.bootHardwareID {
    line("X64-PROBE application-processor=", processor.hardwareID)
  }

  guard let plan = planIdentityMap(firmware: firmware, regions: snapshot) else {
    return efiUnsupported
  }
  line("X64-PROBE map-top=", plan.top)
  #if PROBE_FIVE_LEVEL
    // Stand in for firmware that runs five-level: one more table level
    // over an identity map of the same memory.
    let fourGiB = UInt64(1) << 32
    var routineBytes: UInt64 = 0
    let routine = fiveLevelRoutine(&routineBytes)
    guard let pages = x64IdentityMapTablePages(top: plan.top), routineBytes <= 4096 - 64,
      let deep = firmware.reserveLoaderPages(UInt(pages) + 1, below: fourGiB, executable: false),
      let deepBase = UnsafeMutableRawPointer(bitPattern: UInt(deep.base)),
      let deepCode = firmware.reserveLoaderPages(1, below: fourGiB, executable: true),
      let deepCodeBase = UnsafeMutableRawPointer(bitPattern: UInt(deepCode.base))
    else { return efiUnsupported }
    deepCodeBase.copyMemory(from: routine, byteCount: Int(routineBytes))
  #endif
  line("X64-PROBE tbib=", block.base)

  guard case .exited = firmware.finish(map: map, into: &regions) else {
    fail("ExitBootServices")
  }
  serial("X64-PROBE firmware-exited\r\n")
  #if PROBE_FIVE_LEVEL
    guard
      let four = buildX64IdentityMap(
        tables: UnsafeMutableRawBufferPointer(
          start: deepBase + 4096, count: Int(deep.length) - 4096),
        physical: deep.base + 4096, top: plan.top)
    else { fail("five-level tables") }
    UnsafeMutableRawBufferPointer(start: deepBase, count: 4096)
      .initializeMemory(as: UInt8.self, repeating: 0)
    deepBase.storeBytes(of: four | 3, as: UInt64.self)
    run(deepCode.base, deep.base)
  #endif
  guard
    let hold = holdApplicationProcessors(
      inventory: inventory, bootHardwareID: survey.bootHardwareID),
    case .x64 = hold
  else { fail("application processors not held") }
  serial("X64-PROBE processors-held\r\n")
  line("X64-PROBE before-cr3=", controlRegister(0))
  line("X64-PROBE before-cr4=", controlRegister(1))
  // Firmware may run with global paging on. Engage it here whether or not
  // this firmware did, so the transfer cannot pass by leaving that state
  // and its translations behind.
  enableGlobalPages()
  line("X64-PROBE forced-cr4=", controlRegister(1))
  guard let memory = enterIdentityMap(plan) else { fail("identity map") }
  line("X64-PROBE cr3=", controlRegister(0))
  line("X64-PROBE cr4=", controlRegister(1))

  // The check TarwinBoot applies before a transfer: long mode, four-level
  // paging, interrupts off, and the images and the block mapped to
  // themselves. The images here are the probe's own code, the first page
  // and the last page of memory.
  let entry = UInt64(UInt(bitPattern: standInKernel()))
  let page = entry & ~4095
  let last = (plan.top - 1) & ~4095
  var extents = (page..<(page + 4096), UInt64(0)..<4096, last..<(last + 4096))
  let valid = withUnsafeBytes(of: &extents) {
    x64KernelEntryStateValid(
      evidence: entryEvidence(tbib: block.base),
      loadedImageExtents: $0.bindMemory(to: Range<UInt64>.self), physicalMemory: memory)
  }
  guard valid else { fail("entry state") }
  serial("X64-PROBE entry-state-valid\r\n")
  enterKernel(entry, block.base)
}

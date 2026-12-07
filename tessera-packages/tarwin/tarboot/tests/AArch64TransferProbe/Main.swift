import KCore
import Tarboot
import TarwinBoot

// On-target proof of what tarboot's aarch64 application does between its
// section 5.2 facts and the kernel's first instruction (Tarwin.md sections
// 5.1 and 6.6; decision BO-057), on firmware and processors Tarwin does not
// necessarily admit: the EDK II build QEMU ships is below the platform floor
// and QEMU's CPU models may lack mandatory architectural features.
//
// The probe uses the application's own machine code (../../uefi/aarch64/
// Machine.swift and Entry.S) in the application's order: the processor
// inventory; every CPU's identification registers, each other CPU started
// through PSCI for that read and powered off again; ExitBootServices;
// leaving firmware's translation; the hold of the other CPUs as PSCI reports
// it; the entry-state check TarwinBoot applies before any transfer; the jump
// with x0 set. What it leaves out is what the QEMU boots of the raw payload
// already cover through the same library: platform admission, slots, the
// boot set and its measurement.

@_silgen_name("probe_serial")
func serialByte(_ byte: UInt64)
@_silgen_name("probe_kernel_address")
func standInKernel() -> UInt64
@_silgen_name("probe_poweroff")
func powerOff() -> Never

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

/// The stand-in kernel: reports what it was entered with and powers the
/// machine off.
@_cdecl("probe_kernel")
func kernel(_ tbib: UInt64) -> Never {
  var state = InlineArray<3, UInt64>(repeating: 0)
  withUnsafeMutablePointer(to: &state) {
    $0.withMemoryRebound(to: UInt64.self, capacity: 3) { readEntryState($0) }
  }
  line("AARCH64-PROBE kernel-x0=", tbib)
  line("AARCH64-PROBE kernel-currentel=", state[0])
  line("AARCH64-PROBE kernel-sctlr-el2=", state[1])
  line("AARCH64-PROBE kernel-daif=", state[2])
  serial("AARCH64-PROBE DONE\r\n")
  powerOff()
}

func fail(_ reason: StaticString) -> Never {
  serial("AARCH64-PROBE FAIL: ")
  serial(reason)
  serial("\r\n")
  stopProcessor()
}

func refuse(_ reason: StaticString) -> UInt {
  serial("AARCH64-PROBE FAIL: ")
  serial(reason)
  serial("\r\n")
  return efiUnsupported
}

@_cdecl("efi_main")
public func efiMain(_ image: UnsafeRawPointer?, _ system: UnsafeRawPointer?) -> UInt {
  guard let image, let system, let firmware = FirmwareBootServices(image: image, system: system),
    let work = firmware.reserveLoaderPages(1024)
  else { return efiUnsupported }
  arena = Arena(next: work.base, end: work.base + work.length)
  guard let map = arena.bytes(1 << 17, alignment: 4096),
    var regions = arena.array(FirmwareRegion.self, 2048),
    let words = arena.array(UInt64.self, 18)?.baseAddress,
    let inventoryScratch = arena.array(FirmwareProcessor.self, 4096),
    let block = firmware.reserveLoaderPages(1)
  else { return refuse("no loader memory") }
  guard let tables = firmware.locateTables(), tables.rsdp != 0,
    let regionCount = firmware.memoryMapSnapshot(map: map, into: &regions), regionCount > 0
  else { return refuse("no ACPI tables or memory map") }
  let snapshot = UnsafeBufferPointer(rebasing: regions[..<regionCount])
  guard let rimtNodeIndex = arena.array(
    RIMTNodeIndexEntry.self,
    max(1, firmwareRIMTNodeIndexCapacity(tables, in: snapshot) ?? 0))
  else { return refuse("no IOMMU index memory") }
  guard
    let processorCount = firmwareProcessors(
      tables, family: .arm64, in: snapshot, into: inventoryScratch), processorCount > 0
  else { return refuse("no processor inventory") }
  let inventory = UnsafeBufferPointer(rebasing: inventoryScratch[..<processorCount])
  line("AARCH64-PROBE processors=", UInt64(processorCount))
  line("AARCH64-PROBE iommu-covers-all=", firmwareIOMMUCoversAllDevices(tables, in: snapshot, rimtNodeIndex: rimtNodeIndex) ? 1 : 0)
  line("AARCH64-PROBE started-currentel=", currentExceptionLevel())

  // Every CPU's evidence, and whether section 5.1 admits it. The transfer
  // proof does not require the machine to pass admission: tarboot's release
  // application is the component that must refuse it there.
  guard currentExceptionLevel() == 8 else { return refuse("not entered at EL2") }
  guard let conduit = armPSCIConduit(tables, in: snapshot), conduit == .smc
  else { return refuse("PSCI is not reachable by SMC") }
  let psciVersion = UInt32(truncatingIfNeeded: secureMonitorCall(0x8400_0000, 0, 0, 0))
  line("AARCH64-PROBE psci-version=", UInt64(psciVersion))
  guard validTarwinPSCIVersion(psciVersion) else { return refuse("PSCI is below 1.1") }
  var reported: UInt64 = 0
  var bootHardwareID: UInt64 = 0
  #if PROBE_REQUIRE_ADMISSION
    // The production admission composition itself, with the probe only
    // observing each CPU's fresh evidence.
    switch surveyProcessors(
      tables: tables, regions: snapshot, inventory: inventory, words: words,
      observe: { evidence, admitted in
        line("AARCH64-PROBE cpu=", evidence[11] & 0xff_00ff_ffff)
        line("AARCH64-PROBE cpu-mandatory=", admitted.mandatory ? 1 : 0)
        reported += 1
      }
    ) {
    case let .admitted(_, bootID, _):
      bootHardwareID = bootID
    case let .refused(reason):
      return refuse(reason)
    }
  #else
    let survey = visitProcessors(inventory: inventory, words: words) { evidence in
      guard let admitted = admitAArch64ProcessorEvidence(evidence)
      else { return "a CPU's evidence is not an admission snapshot" }
      line("AARCH64-PROBE cpu=", evidence[11] & 0xff_00ff_ffff)
      line("AARCH64-PROBE cpu-mandatory=", admitted.mandatory ? 1 : 0)
      reported += 1
      return nil
    }
    if let refusal = survey.refusal { return refuse(refusal) }
    bootHardwareID = survey.bootHardwareID
  #endif
  line("AARCH64-PROBE reported=", reported)
  line("AARCH64-PROBE boot-cpu=", bootHardwareID)
  line("AARCH64-PROBE tbib=", block.base)

  guard case .exited = firmware.finish(map: map, into: &regions) else {
    fail("ExitBootServices")
  }
  serial("AARCH64-PROBE firmware-exited\r\n")
  leaveTranslation()
  guard
    admitAArch64SecondaryCPUHold(
      inventory: inventory, bootHardwareID: bootHardwareID,
      packedPSCIVersion: psciVersion,
      powerState: {
        PSCIProcessorPowerState(rawValue: secureMonitorCall(0xc400_0004, $0, 0, 0))
      }) != nil
  else { fail("another CPU is not off") }
  serial("AARCH64-PROBE cpus-held\r\n")

  // The check TarwinBoot applies before a transfer. The loaded extent is the
  // stand-in kernel's page here; the cache-maintenance closure is the same
  // operational evidence the production transfer supplies.
  var state = InlineArray<3, UInt64>(repeating: 0)
  withUnsafeMutablePointer(to: &state) {
    $0.withMemoryRebound(to: UInt64.self, capacity: 3) { readEntryState($0) }
  }
  let entry = standInKernel()
  let page = entry & ~4095
  var extent = page..<(page + 4096)
  let valid = withUnsafePointer(to: &extent) { extents in
    aarch64KernelEntryStateValid(
      evidence: AArch64KernelEntryEvidence(
        currentEL: state[0], sctlrEL2: state[1], daif: state[2], x0: block.base,
        tbibPhysical: block.base),
      loadedImageExtents: UnsafeBufferPointer(start: extents, count: 1),
      cacheCleanToPointOfCoherency: { range in
        cleanRange(range.lowerBound, range.upperBound - range.lowerBound)
        return true
      })
  }
  guard valid else { fail("entry state") }
  serial("AARCH64-PROBE entry-state-valid\r\n")
  enterKernel(entry, block.base)
}

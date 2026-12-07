import KCore
import Tarboot
import TarwinBoot

// On-target proof of what tarboot's rv64 application does between its
// section 5.2 facts and the kernel's first instruction (Tarwin.md sections
// 5.1 and 6.6; decision BO-071), on firmware Tarwin does not admit: the
// EDK II build QEMU ships for RISC-V has no Secure Boot and no TPM driver,
// so the application itself stops at TARWIN-B0004 there.
//
// The probe uses the application's own code (../../uefi/rv64/Machine.swift
// and Entry.S) in the application's order: the hart inventory; every hart's
// evidence from firmware's tables, SBI and the hart's own vlenb, each other
// hart started for that read and stopped again; ExitBootServices; leaving
// firmware's translation; the hold of the other harts as SBI HSM reports
// it; the entry-state check TarwinBoot applies before any transfer; the
// jump with a0 and a1 set. What it leaves out is what the QEMU boots of the
// raw payload and of the other applications already cover through the same
// library: platform admission, slots, the boot set and its measurement.

@_silgen_name("probe_kernel_address")
func standInKernel() -> UInt64
@_silgen_name("probe_kernel_state")
func kernelState(_ words: UnsafeMutablePointer<UInt64>)

/// One byte through the SBI debug console, which needs no firmware driver.
func serialByte(_ byte: UInt64) { _ = sbi(0x4442_434e, 2, byte) }

func serial(_ text: StaticString) {
  for index in 0..<text.utf8CodeUnitCount { serialByte(UInt64(text.utf8Start[index])) }
}

func serial(hex value: UInt64) {
  for shift in stride(from: 60, through: 0, by: -4) {
    let digit = (value >> UInt64(shift)) & 15
    serialByte(digit < 10 ? 48 + digit : 87 + digit)
  }
}

/// 2 in force, 1 firmware will grant it, 0 unavailable.
func featureCode(_ feature: RV64SupervisorFeature) -> UInt64 {
  switch feature {
  case .inForce: return 2
  case .grantable: return 1
  case .unavailable: return 0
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
func kernel(_ hart: UInt64, _ tbib: UInt64) -> Never {
  var state = InlineArray<3, UInt64>(repeating: 0)
  withUnsafeMutablePointer(to: &state) {
    $0.withMemoryRebound(to: UInt64.self, capacity: 3) { kernelState($0) }
  }
  line("RV64-PROBE kernel-a0=", hart)
  line("RV64-PROBE kernel-a1=", tbib)
  line("RV64-PROBE kernel-satp=", state[0])
  line("RV64-PROBE kernel-interrupts=", state[1] & 2)
  line("RV64-PROBE kernel-hs-mode=", state[2])
  serial("RV64-PROBE DONE\r\n")
  _ = sbi(0x5352_5354, 0, 0, 0)  // system reset: shutdown
  stopProcessor()
}

func fail(_ reason: StaticString) -> Never {
  serial("RV64-PROBE FAIL: ")
  serial(reason)
  serial("\r\n")
  stopProcessor()
}

func refuse(_ reason: StaticString) -> UInt {
  serial("RV64-PROBE FAIL: ")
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
    let words = arena.array(UInt64.self, rv64HartProbeWords)?.baseAddress,
    let evidence = arena.array(UInt64.self, rv64DiscoverySnapshotWords),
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
      tables, family: .rv64, in: snapshot, into: inventoryScratch), processorCount > 0
  else { return refuse("no hart inventory") }
  let inventory = UnsafeBufferPointer(rebasing: inventoryScratch[..<processorCount])
  line("RV64-PROBE harts=", UInt64(processorCount))
  line("RV64-PROBE iommu-covers-all=", firmwareIOMMUCoversAllDevices(tables, in: snapshot, rimtNodeIndex: rimtNodeIndex) ? 1 : 0)
  line("RV64-PROBE started-satp=", entryEvidence(bootHardwareID: 0, tbib: 0).satp)

  // Every hart's evidence, and what section 5.1 makes of it.
  var reported: UInt64 = 0
  let survey = visitHarts(
    firmware: firmware, tables: tables, regions: snapshot, inventory: inventory, words: words,
    evidence: evidence
  ) { processor, words, interrupts, integrity in
    guard
      let admitted = admitRV64ProcessorEvidence(
        words, interrupts: interrupts, integrity: integrity)
    else {
      return "a hart's evidence is not a discovery snapshot"
    }
    line("RV64-PROBE hart=", processor.hardwareID)
    for index in 1..<words.count { line("RV64-PROBE evidence=", words[index]) }
    line("RV64-PROBE interrupt-file=", interrupts.interruptFile ? 1 : 0)
    line("RV64-PROBE wired-domain=", interrupts.wiredDomain ? 1 : 0)
    line("RV64-PROBE landing-pads=", featureCode(integrity.landingPads))
    line("RV64-PROBE shadow-stacks=", featureCode(integrity.shadowStacks))
    serial("RV64-PROBE shortfall: ")
    serial(admitted.mandatory ? "none" : rv64ProcessorShortfall(admitted))
    serial("\r\n")
    reported += 1
    return nil
  }
  if let refusal = survey.refusal { return refuse(refusal) }
  line("RV64-PROBE reported=", reported)
  line("RV64-PROBE boot-hart=", survey.bootHardwareID)
  line("RV64-PROBE tbib=", block.base)

  guard case .exited = firmware.finish(map: map, into: &regions) else {
    fail("ExitBootServices")
  }
  serial("RV64-PROBE firmware-exited\r\n")
  leaveTranslation()
  guard
    let hold = holdOtherHarts(inventory: inventory, bootHardwareID: survey.bootHardwareID),
    case .rv64 = hold
  else { fail("another hart is not stopped") }
  serial("RV64-PROBE harts-held\r\n")
  // The check TarwinBoot applies before a transfer.
  guard
    rv64KernelEntryStateValid(
      entryEvidence(bootHardwareID: survey.bootHardwareID, tbib: block.base)),
    hypervisorMode() != 0
  else { fail("entry state") }
  serial("RV64-PROBE entry-state-valid\r\n")
  enterKernel(standInKernel(), block.base, survey.bootHardwareID)
}

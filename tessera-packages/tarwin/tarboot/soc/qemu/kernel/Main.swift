import KCore
import Tarboot
import TarwinBoot

// The boot-path test kernel: a kernel-profile image whose whole job is to
// report, on the console, the state tarboot entered it in. It is what the
// QEMU runs of the production raw payload and of the UEFI application boot
// (boot.sh here and in uefi/qemu), so that the
// measurement, random placement, relocation and transfer of sections 6.4,
// 6.6 and 7.6 are exercised by tarboot itself on a machine, not only in
// host tests. It is not Tarwin and starts nothing.
//
// It checks, and prints one line each for:
//   - the section 6.6 entry state: on aarch64 EL2, MMU off, interrupts
//     masked; on rv64 HS-mode, satp = 0, interrupts disabled, a0 = hart ID;
//     on rv64 also which of landing pads and shadow stacks the hart enforces
//     in supervisor mode (printed);
//   - the block register (x0, a1): a boot information block the kernel-side reader accepts, with a
//     memory map that covers the block, the map, the boot set and the kernel;
//   - the framebuffer the block describes, if any: a linear mode outside
//     usable memory that still holds tarboot's splash when the kernel is
//     entered, and then holds what the kernel draws to it;
//   - placement: the block's physical base is where this code runs, and its
//     virtual base is what tarboot slid the image's one relocated slot by;
//   - the 512-bit entropy seed is present, the event log is present, and the
//     boot set is still where the block says;
//   - section 6.4: the event log records the SHA-256 of that boot set on
//     PCR 8, then the boot configuration on PCR 9, each once, and the TPM's
//     PCR 8 and PCR 9 hold what that log replays to;
//   - the security state (printed), and that the log holds the developer-mode
//     measurement exactly when the state reports developer mode;
//   - sections 6.6 and 28.4: the memory map names at most one panic record
//     region, and the block states a previous record exactly when that
//     region holds a committed one. Where the harness asks for it
//     (`tarboot-test,panic-reset` in /chosen, or under UEFI a file of that
//     name in QEMU's firmware configuration) the kernel then does what a
//     panicking kernel does: it writes a record into the region, commits it
//     and resets the machine warm; entered again, it requires the block to
//     name that record and the record to be intact, and clears it;
//   - every other CPU is held off by PSCI, or stopped through SBI HSM.
// then "BOOT-TEST PASS" or "BOOT-TEST FAIL", and powers the machine off.

@_silgen_name("tarboot_stop")
func stopProcessor() -> Never

#if arch(arm64)
@_silgen_name("boottest_smc")
func secureMonitorCall(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64
@_silgen_name("boottest_mpidr")
func ownHardwareID() -> UInt64

func powerOff() -> Never {
  _ = secureMonitorCall(0x8400_0008, 0, 0, 0)  // PSCI SYSTEM_OFF
  stopProcessor()
}

func warmReset() -> Never {
  _ = secureMonitorCall(0x8400_0009, 0, 0, 0)  // PSCI SYSTEM_RESET
  stopProcessor()
}

/// Section 6.6 on aarch64, one condition at a time. The words are
/// CurrentEL, SCTLR_EL2 and DAIF as they were at the first instruction.
let entryConditions = 3
func entryCondition(
  _ index: Int, _ currentEL: UInt64, _ sctlr: UInt64, _ daif: UInt64
) -> (Bool, StaticString) {
  switch index {
  case 0: return ((currentEL >> 2) & 3 == 2, "entered at EL2")
  case 1: return (sctlr & 1 == 0, "MMU off")
  default: return (daif & 0x3c0 == 0x3c0, "interrupts masked")
  }
}

/// PSCI AFFINITY_INFO: 0 on, 1 off, 2 pending; an absent CPU is an error
/// code. Section 6.6 has every CPU but this one off.
func otherProcessors(_ entryWord: UInt64) -> (held: UInt64, running: UInt64) {
  let own = ownHardwareID() & 0xff_00ff_ffff
  var held: UInt64 = 0
  var running: UInt64 = 0
  for candidate in UInt64(0)..<64 where candidate != own {
    let state = secureMonitorCall(0xc400_0004, candidate, 0, 0)
    if state == 1 { held += 1 } else if state == 0 || state == 2 { running += 1 }
  }
  return (held, running)
}
var otherProcessorsHeld: StaticString { "every other CPU held by PSCI" }
#elseif arch(riscv64)
/// One SBI call; returns the value, or all ones on an SBI error.
@_silgen_name("boottest_sbi")
func sbiCall(_ ext: UInt64, _ function: UInt64, _ a: UInt64, _ b: UInt64) -> UInt64
@_silgen_name("boottest_hypervisor_mode")
func hypervisorMode() -> UInt64
@_silgen_name("tarboot_supervisor_integrity")
func readSupervisorIntegrity(_ words: UnsafeMutablePointer<UInt64>)

/// What this hart enforces in supervisor mode as the kernel was entered:
/// bit 0 landing pads, bit 1 shadow stacks. The harness compares it with
/// what its chain switched on.
func supervisorIntegrityInForce() -> UInt64 {
  var words: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
    (0, 0, 0, 0, 0, 0, 0, 0, 0)
  withUnsafeMutableBytes(of: &words) {
    readSupervisorIntegrity($0.baseAddress!.assumingMemoryBound(to: UInt64.self))
  }
  return words.0
}

func powerOff() -> Never {
  _ = sbiCall(0x5352_5354, 0, 0, 0)  // SBI SRST: shutdown
  stopProcessor()
}

func warmReset() -> Never {
  _ = sbiCall(0x5352_5354, 0, 2, 0)  // SBI SRST: warm reboot
  stopProcessor()
}

/// Section 6.6 on rv64, one condition at a time. The words are satp,
/// sstatus and a0 as they were at the first instruction.
let entryConditions = 4
func entryCondition(
  _ index: Int, _ satp: UInt64, _ sstatus: UInt64, _ hart: UInt64
) -> (Bool, StaticString) {
  switch index {
  case 0: return (hypervisorMode() != 0, "entered in HS-mode")
  case 1: return (satp == 0, "satp = 0")
  case 2: return (sstatus & 2 == 0, "interrupts disabled")
  // HSM reports a hart started only under its own ID.
  default: return (sbiCall(0x48_534d, 2, hart, 0) == 0, "a0 is this hart's ID")
  }
}

/// SBI HSM hart_get_status: 0 started, 1 stopped, others in transit; an
/// absent hart is an error. Section 6.6 has every hart but this one stopped.
func otherProcessors(_ hart: UInt64) -> (held: UInt64, running: UInt64) {
  var held: UInt64 = 0
  var running: UInt64 = 0
  for candidate in UInt64(0)..<64 where candidate != hart {
    let state = sbiCall(0x48_534d, 2, candidate, 0)
    if state == 1 { held += 1 } else if state != .max { running += 1 }
  }
  return (held, running)
}
var otherProcessorsHeld: StaticString { "every other hart stopped through SBI HSM" }
#elseif arch(x86_64)
@_silgen_name("tarboot_in8")
func portIn8(_ port: UInt32) -> UInt32
@_silgen_name("tarboot_out8")
func portOut8(_ port: UInt32, _ value: UInt32)
@_silgen_name("tarboot_out16")
func portOut16(_ port: UInt32, _ value: UInt32)

func powerOff() -> Never {
  portOut16(0x604, 0x2000)  // q35 ACPI PM1a control: S5
  stopProcessor()
}

func warmReset() -> Never {
  // QEMU and PC hardware reset through the reset-control port: select the
  // reset type, then ask for a full warm reset.
  portOut8(0xcf9, 0x02)
  portOut8(0xcf9, 0x06)
  stopProcessor()
}

/// Section 6.6 on x64, one condition at a time. The words are CR0, CR4
/// with EFER.LME/LMA encoded in bits 32/33, and RFLAGS as they were at the
/// first instruction. tarboot's own transfer is four-level (decision
/// BO-069), so LA57 must be clear; the identity map itself is exercised by
/// every physical address this kernel reads.
let entryConditions = 4
func entryCondition(
  _ index: Int, _ cr0: UInt64, _ cr4AndEFER: UInt64, _ rflags: UInt64
) -> (Bool, StaticString) {
  switch index {
  case 0:
    return (cr4AndEFER & (UInt64(1) << 32) != 0 && cr4AndEFER & (UInt64(1) << 33) != 0,
      "entered in 64-bit long mode")
  case 1:
    return (cr0 & (UInt64(1) << 31) != 0 && cr0 & 1 != 0, "paging on in protected mode")
  case 2: return (cr4AndEFER & (1 << 12) == 0, "four-level paging active")
  default: return (rflags & (1 << 9) == 0, "interrupts disabled")
  }
}

/// The kernel cannot enumerate the application processors without taking
/// over the interrupt controller tarboot has just used. tarboot's transfer
/// composition itself refuses to enter unless INIT has left every one not
/// started; X64TransferProbe also has QEMU prove that state from outside.
func otherProcessors(_: UInt64) -> (held: UInt64, running: UInt64) { (0, 0) }
var otherProcessorsHeld: StaticString {
  "application processors not started, as tarboot verified before transfer"
}
#endif

func bytes(_ address: UInt64, _ count: UInt64) -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(
    start: UnsafeRawPointer(bitPattern: UInt(address)), count: Int(count))
}

/// The serial port a device tree names (a raw payload's handoff).
func treeConsole(_ address: UInt64) -> Console {
  let header = PhysicalBytes(base: address, count: 8)
  let treeBytes =
    UInt64(header.byteAt(4)) << 24 | UInt64(header.byteAt(5)) << 16
    | UInt64(header.byteAt(6)) << 8 | UInt64(header.byteAt(7))
  return Console(PhysicalBytes(base: address, count: treeBytes))
}

/// The serial port ACPI's SPCR names as the console (the UEFI
/// application's handoff): RSDP, XSDT, then the table with signature
/// "SPCR". In memory space a PL011 (3) or the SBSA generic UART (14) is a
/// PL011 and a 16550 (0) or 16450 (1) is byte-wide; in x86 port space a
/// 16550 or 16450 is reached with IN and OUT.
func tableConsole(rsdp: UInt64) -> Console {
  // "SPCR"
  guard let table = firmwareTable(rsdp: rsdp, signature: 0x5243_5053, least: 52) else {
    return Console(port: .none)
  }
  let interface = table.byteAt(36)
  let space = table.byteAt(40)
  let base = little(table, at: 44, bytes: 8)
  guard base != 0 else { return Console(port: .none) }
  if space == 0 {
    if interface == 3 || interface == 14 { return Console(port: .pl011(base)) }
    if interface == 0 || interface == 1 { return Console(port: .ns16550(base)) }
  }
  #if arch(x86_64)
    if space == 1, interface == 0 || interface == 1 { return Console(port: .ns16550io(base)) }
  #endif
  return Console(port: .none)
}

/// A table of the firmware's XSDT by its signature, with at least `least`
/// bytes.
func firmwareTable(rsdp: UInt64, signature: UInt64, least: UInt64) -> PhysicalBytes? {
  guard rsdp != 0 else { return nil }
  let root = PhysicalBytes(base: rsdp, count: 36)
  let xsdt = little(root, at: 24, bytes: 8)
  guard root.byteAt(15) >= 2, xsdt != 0 else { return nil }
  let length = little(PhysicalBytes(base: xsdt, count: 8), at: 4, bytes: 4)
  guard length >= 36, length < 1 << 16 else { return nil }
  let entries = PhysicalBytes(base: xsdt, count: length)
  var offset: UInt64 = 36
  while offset + 8 <= length {
    let address = little(entries, at: offset, bytes: 8)
    offset += 8
    guard address != 0 else { continue }
    let header = PhysicalBytes(base: address, count: 8)
    let bytes = little(header, at: 4, bytes: 4)
    guard little(header, at: 0, bytes: 4) == signature, bytes >= least, bytes < 1 << 24
    else { continue }
    return PhysicalBytes(base: address, count: bytes)
  }
  return nil
}

/// The TIS register window of the machine's TPM. A device tree names it at
/// its root (the raw payload's handoff). Under ACPI the TPM2 table of a
/// memory-mapped TIS device carries no address; the window is the first
/// fixed 32-bit memory range of the device whose hardware ID is "MSFT0101"
/// in the DSDT. The DSDT is searched for those bytes rather than interpreted:
/// this is the test kernel of one machine, whose firmware describes the
/// device with exactly that pair.
func tpmWindowBase(deviceTree: UInt64, rsdp: UInt64) -> UInt64? {
  if deviceTree != 0 {
    let header = PhysicalBytes(base: deviceTree, count: 8)
    let treeBytes =
      UInt64(header.byteAt(4)) << 24 | UInt64(header.byteAt(5)) << 16
      | UInt64(header.byteAt(6)) << 8 | UInt64(header.byteAt(7))
    return socDeviceWindow(
      PhysicalBytes(base: deviceTree, count: treeBytes), compatible: "tcg,tpm-tis-mmio")?.base
  }
  return tableDeviceWindow(rsdp: rsdp, hardwareID: "MSFT0101")
}

/// The first fixed 32-bit memory range of the DSDT's device with this
/// eight-character hardware ID.
func tableDeviceWindow(rsdp: UInt64, hardwareID name: StaticString) -> UInt64? {
  // "FACP": the fixed table, whose 64-bit field names the DSDT.
  guard let fixed = firmwareTable(rsdp: rsdp, signature: 0x5043_4146, least: 148) else {
    return nil
  }
  let address = little(fixed, at: 140, bytes: 8)
  guard address != 0 else { return nil }
  let length = little(PhysicalBytes(base: address, count: 8), at: 4, bytes: 4)
  guard length >= 36, length < 1 << 24 else { return nil }
  let code = PhysicalBytes(base: address, count: length)
  var at: UInt64 = 36
  while at + 8 <= length {
    var named = true
    for index in 0..<8 where code.byteAt(at + UInt64(index)) != name.utf8Start[index] {
      named = false
      break
    }
    if named {
      // Memory32Fixed: tag 0x86, length 9, read-write flag, base, size.
      var resource = at + 8
      while resource + 12 <= length, resource < at + 256 {
        if code.byteAt(resource) == 0x86, code.byteAt(resource + 1) == 9,
          code.byteAt(resource + 2) == 0
        {
          let base = little(code, at: resource + 4, bytes: 4)
          return base == 0 ? nil : base
        }
        resource += 1
      }
      return nil
    }
    at += 1
  }
  return nil
}

@_silgen_name("boottest_write16") func mmioWrite16(_ address: UInt64, _ value: UInt16)

/// Whether the harness asks this boot for a panic and a reset. A raw
/// payload's chain says so in the tree (`tarboot-test,panic-reset` in
/// /chosen). A UEFI machine may now hand over a supplemental tree too; when
/// that tree does not carry the harness property, the harness names the file
/// `opt/tarboot-test/panic-reset` in QEMU's firmware configuration device,
/// which the DSDT describes as "QEMU0002": a selector register
/// (16 bits, big-endian, at offset 8) and a data register read a byte at a
/// time (offset 0). Item 0x19 is the directory: a big-endian count, then
/// 64-byte entries whose last 56 bytes are the file's name.
func panicResetAsked(deviceTree: UInt64, rsdp: UInt64) -> Bool {
  if deviceTree != 0 {
    let header = PhysicalBytes(base: deviceTree, count: 8)
    let treeBytes =
      UInt64(header.byteAt(4)) << 24 | UInt64(header.byteAt(5)) << 16
      | UInt64(header.byteAt(6)) << 8 | UInt64(header.byteAt(7))
    if deviceTreeProperty(
      bytes(deviceTree, treeBytes), path: "/chosen", name: "tarboot-test,panic-reset") != nil
    { return true }
    // A UEFI machine may publish a supplemental device tree while the harness's
    // reset control still travels through QEMU's firmware-configuration device.
  }
  #if arch(x86_64)
    // On x64 QEMU's firmware-configuration device is the architectural pair
    // of I/O ports; its selector is little-endian there.
    func select(_ selector: UInt16) { portOut16(0x510, UInt32(selector)) }
    func next() -> UInt8 { UInt8(truncatingIfNeeded: portIn8(0x511)) }
  #else
    guard let base = tableDeviceWindow(rsdp: rsdp, hardwareID: "QEMU0002") else { return false }
    func next() -> UInt8 { mmioRead8(base) }
    func select(_ selector: UInt16) {
      // The memory-mapped selector takes one 16-bit write and nothing narrower.
      mmioWrite16(base + 8, selector.bigEndian)
    }
  #endif
  select(0x19)
  var files: UInt32 = 0
  for _ in 0..<4 { files = files << 8 | UInt32(next()) }
  guard files <= 4096 else { return false }
  let wanted: StaticString = "opt/tarboot-test/panic-reset"
  var found = false
  for _ in 0..<files {
    for _ in 0..<8 { _ = next() }
    var same = true
    for index in 0..<56 {
      let expected = index < wanted.utf8CodeUnitCount ? wanted.utf8Start[index] : 0
      if next() != expected { same = false }
    }
    if same { found = true }
  }
  return found
}

/// Section 6.4 on the machine: whether the TPM's SHA-256 PCR 8 and PCR 9
/// hold exactly what the handed-off event log replays to from their reset
/// value. The log alone says what tarboot meant to measure; this says the
/// registers an attestation would quote agree with it.
func registersHoldTheLog(_ log: UnsafeRawBufferPointer, tpm base: UInt64) -> Bool {
  let reset = InlineArray<32, UInt8>(repeating: 0)
  guard let archive = replayMeasuredPCR(log, index: 8, initial: reset),
    let configuration = replayMeasuredPCR(log, index: 9, initial: reset)
  else { return false }
  var scratch = InlineArray<128, UInt8>(repeating: 0)
  return withUnsafeMutableBytes(of: &scratch) { bytes in
    guard
      var port = TPMFIFO(
        registers: TISWindow(base: base), scratch: bytes, pollLimit: 20_000_000)
    else { return false }
    return matchesFirmwarePCRs(&port, archive: archive, configuration: configuration)
  }
}

/// Whether the framebuffer still holds the splash tarboot drew before
/// boot-set verification. The checker is the same procedural-description
/// code that drew it, so the machine check follows the splash rather than
/// restating its tunable pixels here; the kernel writes to the display only
/// after this check.
func bootTestSplashHolds(base: UInt64, mode: DisplayMode) -> Bool {
  guard let address = UnsafeRawPointer(bitPattern: UInt(base)) else { return false }
  return bootSplashIsDrawn(
    mapped: UnsafeRawBufferPointer(start: address, count: mode.byteCount), mode: mode)
}

@_cdecl("boottest_main")
public func bootTestMain(
  _ tbib: UInt64, _ entry0: UInt64, _ entry1: UInt64, _ entry2: UInt64,
  _ physicalBase: UInt64, _ slidBase: UInt64
) -> Never {
  // Without a block there is no firmware description and so no console to
  // report on: the run then ends silent, which the harness counts as a
  // failure.
  guard tbib != 0, tbib & 4095 == 0 else { stopProcessor() }
  var decoder = beginBootInfo(tbib, capacity: 4096)
  let block = bytes(tbib, 4096)
  for index in 0..<4096 { _ = acceptBootByte(&decoder, byte: block[index]) }
  guard let claimed = decoder.decoded else { stopProcessor() }
  let console =
    claimed.deviceTree != 0
    ? treeConsole(claimed.deviceTree) : tableConsole(rsdp: claimed.rsdp)
  console.line("boot-test kernel: entered")

  var failures = 0
  var panicRegion: UInt64 = 0
  var panicRegionBytes: UInt64 = 0
  var previousRecord: UInt64 = 0
  func check(_ holds: Bool, _ what: StaticString) {
    console.text(holds ? "  ok   " : "  FAIL ")
    console.line(what)
    if !holds { failures += 1 }
  }
  func value(_ name: StaticString, _ word: UInt64) {
    console.text("  ")
    console.text(name)
    console.text("=")
    console.hex(word)
    console.line("")
  }

  for index in 0..<entryConditions {
    let condition = entryCondition(index, entry0, entry1, entry2)
    check(condition.0, condition.1)
  }
  #if arch(riscv64)
    value("supervisor-integrity", supervisorIntegrityInForce())
  #endif

  let info = readHandoff(
    block: block, at: tbib, map: bytes(claimed.mapAddress, claimed.mapCount * 32),
    at: claimed.mapAddress)
  check(info != nil, "the entry register names a boot information block the kernel reader accepts")
  if info == nil {
    // What the reader refused, for whoever has to find out why.
    value("block", tbib)
    value("map", claimed.mapAddress)
    value("boot-set", claimed.bootSet)
    value("boot-set-size", claimed.bootSetSize)
    value("log", claimed.logAddress)
    value("log-size", claimed.logSize)
    value("kernel-physical", claimed.kernelPhysical)
    let map = bytes(claimed.mapAddress, claimed.mapCount * 32)
    for index in 0..<Int(claimed.mapCount) {
      console.text("  region ")
      for field in 0..<4 {
        console.hex(
          UInt64(littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + field * 8, as: UInt64.self)))
        console.put(0x20)
      }
      console.line("")
    }
  }
  if let info {
    value("kernel-physical", info.kernelPhysical)
    value("kernel-virtual", info.kernelVirtual)
    check(info.kernelPhysical == physicalBase, "runs at the physical base in the block")
    check(info.kernelVirtual == slidBase, "relocated to the virtual base in the block")
    check(
      info.entropy0 | info.entropy1 | info.entropy2 | info.entropy3 | info.entropy4
        | info.entropy5 | info.entropy6 | info.entropy7 != 0, "entropy seed present")
    check(info.logAddress != 0 && info.logSize != 0, "measured-boot event log present")
    let set = bytes(info.bootSet, 4)
    check(
      info.bootSetSize >= 24 && set[0] == 0x54 && set[1] == 0x49 && set[2] == 0x52
        && set[3] == 0x41, "boot set present")
    // Section 6.4: the log names, on PCR 8, the digest of the very boot set
    // this kernel was handed, and the configuration on PCR 9 after it.
    check(
      eventLogRecordsBootSet(
        bytes(info.logAddress, info.logSize), bootSet: bytes(info.bootSet, info.bootSetSize)),
      "the event log records this boot set on PCR 8 and the configuration on PCR 9")
    let tpm = tpmWindowBase(deviceTree: claimed.deviceTree, rsdp: claimed.rsdp)
    check(
      tpm.map { registersHoldTheLog(bytes(info.logAddress, info.logSize), tpm: $0) } ?? false,
      "the TPM's PCR 8 and PCR 9 hold what the event log replays to")
    // Section 6.6 and 25.5 rule 3: the security state says developer mode
    // exactly when the log holds its measurement (decision BO-077).
    value("security", UInt64(info.security))
    check(
      eventLogDeveloperMode(bytes(info.logAddress, info.logSize)) == (info.security & 4 != 0),
      "the event log measures developer mode exactly when the security state reports it")
    // Sections 6.6 and 28.4 (decision BO-081).
    let map = bytes(info.mapAddress, info.mapCount * 32)
    var regions = 0
    for index in 0..<Int(info.mapCount)
    where UInt32(littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + 16, as: UInt32.self))
      == 9
    {
      regions += 1
      panicRegion = UInt64(
        littleEndian: map.loadUnaligned(fromByteOffset: index * 32, as: UInt64.self))
      panicRegionBytes = UInt64(
        littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + 8, as: UInt64.self))
    }
    value("panic-region", panicRegion)
    value("panic-record", info.panicRecord)
    previousRecord = info.panicRecord
    check(regions <= 1, "the memory map names at most one panic record region")
    if regions == 1 {
      let committed = bytes(panicRegion, 1)[0] == 0xa5
      check(
        info.panicRecord == (committed ? panicRegion : 0),
        "the block states a previous panic record exactly when the region holds a committed one")
    } else {
      check(info.panicRecord == 0, "no previous panic record is stated without a region")
    }
    // Section 6.6 (decision BO-082): a framebuffer the block describes is
    // one a kernel can draw to, and no usable memory.
    value("framebuffer", info.framebuffer)
    if info.framebuffer != 0 {
      value("framebuffer-width", UInt64(info.width))
      value("framebuffer-height", UInt64(info.height))
      value("framebuffer-stride", UInt64(info.stride))
      value("framebuffer-format", UInt64(info.format))
      if let display = describedFramebuffer(info) {
        var usable = false
        for index in 0..<Int(info.mapCount)
        where UInt32(
          littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + 16, as: UInt32.self)) == 0
        {
          let base = UInt64(
            littleEndian: map.loadUnaligned(fromByteOffset: index * 32, as: UInt64.self))
          let length = UInt64(
            littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + 8, as: UInt64.self))
          if base < display.base + UInt64(display.mode.byteCount), display.base < base + length {
            usable = true
          }
        }
        check(!usable, "the framebuffer is no usable memory of the map")
        check(
          bootTestSplashHolds(base: display.base, mode: display.mode),
          "the framebuffer holds tarboot's splash at kernel entry")
        // The last visible pixel holds what is drawn to it.
        let last = UnsafeMutablePointer<UInt32>(
          bitPattern: UInt(
            display.base
              + UInt64(((display.mode.height - 1) * display.mode.stride + display.mode.width - 1) * 4)))
        if let last {
          let colour: UInt32 = display.mode.format == 0 ? 0x0000_80ff : 0x00ff_8000
          last.pointee = colour
          check(last.pointee == colour, "the framebuffer's last pixel holds what is drawn to it")
        }
      } else {
        check(false, "the block's framebuffer fields describe a linear mode")
      }
    }
    console.text("  slot=")
    console.put(info.slot == 0 ? 0x41 : info.slot == 1 ? 0x42 : info.slot == 2 ? 0x52 : 0x3f)
    console.line("")
  }

  // Section 6.3: a platform described by a device tree receives it with the
  // boot set's overlays merged; the QEMU sets carry one that adds this node.
  if claimed.deviceTree != 0 {
    let header = PhysicalBytes(base: claimed.deviceTree, count: 8)
    let treeBytes =
      UInt64(header.byteAt(4)) << 24 | UInt64(header.byteAt(5)) << 16
      | UInt64(header.byteAt(6)) << 8 | UInt64(header.byteAt(7))
    let expected: StaticString = "tessera,overlay-test"
    var merged = false
    if let found = deviceTreeProperty(
      bytes(claimed.deviceTree, treeBytes), path: "/tarboot-overlay-test", name: "compatible"),
      found.count == expected.utf8CodeUnitCount + 1
    {
      merged = true
      for index in 0..<expected.utf8CodeUnitCount
      where found[index] != expected.utf8Start[index] { merged = false }
    }
    check(merged, "the device tree carries the boot set's overlay")
  }

  let others = otherProcessors(entry2)
  value("held-cpus", others.held)
  check(others.running == 0, otherProcessorsHeld)

  // A panic and the boot after it, when the chain asks for one.
  if panicRegion != 0, panicRegionBytes >= 4096, failures == 0,
    let region = UnsafeMutableRawPointer(bitPattern: UInt(panicRegion))
  {
    let asked = panicResetAsked(deviceTree: claimed.deviceTree, rsdp: claimed.rsdp)
    if asked, previousRecord == 0 {
      // The record's body first, the commit byte last, as section 28.4's
      // writer does.
      for index in 1..<4096 {
        region.storeBytes(
          of: UInt8(truncatingIfNeeded: index &* 31 &+ 7), toByteOffset: index, as: UInt8.self)
      }
      region.storeBytes(of: 0xa5, as: UInt8.self)
      console.line("boot-test kernel: panic record committed, resetting")
      warmReset()
    }
    if asked {
      var intact = true
      for index in 1..<4096
      where region.load(fromByteOffset: index, as: UInt8.self)
        != UInt8(truncatingIfNeeded: index &* 31 &+ 7)
      { intact = false }
      check(intact, "the previous kernel's panic record survived the reset")
      region.storeBytes(of: 0, as: UInt8.self)
      console.line("boot-test kernel: previous panic record collected")
    }
  }

  console.line(failures == 0 ? "BOOT-TEST PASS" : "BOOT-TEST FAIL")
  powerOff()
}

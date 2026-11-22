import KCore
import Tarboot
import TarwinBoot

// The boot-path test kernel: a kernel-profile image whose whole job is to
// report, on the console, the state tarboot entered it in. It is what the
// QEMU run of the production raw payload boots (boot.sh), so that the
// measurement, random placement, relocation and transfer of sections 6.4,
// 6.6 and 7.6 are exercised by tarboot itself on a machine, not only in
// host tests. It is not Tarwin and starts nothing.
//
// It checks, and prints one line each for:
//   - the section 6.6 entry state: EL2, MMU off, interrupts masked;
//   - x0: a boot information block the kernel-side reader accepts, with a
//     memory map that covers the block, the map, the boot set and the kernel;
//   - placement: the block's physical base is where this code runs, and its
//     virtual base is what tarboot slid the image's one relocated slot by;
//   - the 512-bit entropy seed is present, the event log is present, and the
//     boot set is still where the block says;
//   - every other CPU is held off by PSCI.
// then "BOOT-TEST PASS" or "BOOT-TEST FAIL", and powers the machine off.

@_silgen_name("boottest_smc")
func secureMonitorCall(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64
@_silgen_name("boottest_mpidr")
func ownHardwareID() -> UInt64
@_silgen_name("tarboot_stop")
func stopProcessor() -> Never

func powerOff() -> Never {
  _ = secureMonitorCall(0x8400_0008, 0, 0, 0)  // PSCI SYSTEM_OFF
  stopProcessor()
}

func bytes(_ address: UInt64, _ count: UInt64) -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(
    start: UnsafeRawPointer(bitPattern: UInt(address)), count: Int(count))
}

@_cdecl("boottest_main")
public func bootTestMain(
  _ tbib: UInt64, _ currentEL: UInt64, _ sctlr: UInt64, _ daif: UInt64,
  _ physicalBase: UInt64, _ slidBase: UInt64
) -> Never {
  // Without a block there is no device tree and so no console to report on:
  // the run then ends silent, which the harness counts as a failure.
  guard tbib != 0, tbib & 4095 == 0 else { stopProcessor() }
  var decoder = beginBootInfo(tbib, capacity: 4096)
  let block = bytes(tbib, 4096)
  for index in 0..<4096 { _ = acceptBootByte(&decoder, byte: block[index]) }
  guard let claimed = decoder.decoded, claimed.deviceTree != 0 else { stopProcessor() }
  let header = PhysicalBytes(base: claimed.deviceTree, count: 8)
  let treeBytes =
    UInt64(header.byteAt(4)) << 24 | UInt64(header.byteAt(5)) << 16
    | UInt64(header.byteAt(6)) << 8 | UInt64(header.byteAt(7))
  let tree = PhysicalBytes(base: claimed.deviceTree, count: treeBytes)
  let console = Console(base: socDeviceWindow(tree, compatible: "arm,pl011")?.base)
  console.line("boot-test kernel: entered")

  var failures = 0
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

  check((currentEL >> 2) & 3 == 2, "entered at EL2")
  check(sctlr & 1 == 0, "MMU off")
  check(daif & 0x3c0 == 0x3c0, "interrupts masked")

  let info = readHandoff(
    block: block, at: tbib, map: bytes(claimed.mapAddress, claimed.mapCount * 32),
    at: claimed.mapAddress)
  check(info != nil, "x0 is a boot information block the kernel reader accepts")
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
    console.text("  slot=")
    console.put(info.slot == 0 ? 0x41 : info.slot == 1 ? 0x42 : info.slot == 2 ? 0x52 : 0x3f)
    console.line("")
  }

  // PSCI AFFINITY_INFO: 0 on, 1 off, 2 pending; an absent CPU is an error
  // code. Section 6.6 has every CPU but this one off.
  let own = ownHardwareID() & 0xff_00ff_ffff
  var held: UInt64 = 0
  var running: UInt64 = 0
  for candidate in UInt64(0)..<64 where candidate != own {
    let state = secureMonitorCall(0xc400_0004, candidate, 0, 0)
    if state == 1 { held += 1 } else if state == 0 || state == 2 { running += 1 }
  }
  value("held-cpus", held)
  check(running == 0, "every other CPU held by PSCI")

  console.line(failures == 0 ? "BOOT-TEST PASS" : "BOOT-TEST FAIL")
  powerOff()
}

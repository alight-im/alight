#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Testing

@testable import TVMM
@testable import TVMMLinux

// tvmm over Tarwin's own Intel run path on a VMX processor: the VMX machine
// monitor of tarwin-hv answers the calls. These run where the host offers
// KVM with nested VMX and a QEMU, given the monitor image
// (`tarwin-hv/tests/VMXMachine/build.sh`) in TVMM_VMX_MONITOR.

private let monitorImage = ProcessInfo.processInfo.environment["TVMM_VMX_MONITOR"]
private let guestMemory: UInt64 = 256 << 20

/// Boots Linux to user space on `VMXGuestCpu`: the same guest, devices and
/// expectations as over KVM, with every VM exit handled by Tarwin's code.
@Test(
  .enabled(if: monitorImage != nil && linuxKernel != nil && linuxInitrd != nil),
  arguments: [1, 4])
func linuxGuestBootsOnTheVmxRunPath(cpus: Int) throws {
  let image = try #require(monitorImage)
  let gate = try #require(VmxMonitorGate(monitor: image, memoryBytes: guestMemory))
  try expectLinuxGuestBoots(cpus: cpus) { LinuxGuest.run($0, gate: gate) }
}

/// The cost of one exit on the VMX run path: handled in the kernel (CPUID),
/// and out to the VMM and back (a port write). The second includes this
/// gate's shared-memory hop to the machine monitor, which a system call
/// replaces on Tarwin.
@Test(.enabled(if: monitorImage != nil))
func vmxRunPathExitBenchmark() throws {
  let image = try #require(monitorImage)
  // A monitor holds one machine: each guest gets its own.
  func machine(_ code: [UInt8]) throws -> GateGuest<VmxMonitorGate> {
    try GateGuest(
      gate: try #require(VmxMonitorGate(monitor: image, memoryBytes: guestMemory)), code: code)
  }
  func nanoseconds(_ time: Duration) -> Int64 {
    time.components.seconds * 1_000_000_000 + time.components.attoseconds / 1_000_000_000
  }
  func loop(_ count: Int, _ body: [UInt8]) -> [UInt8] {
    // mov edi, count; body; dec edi; jnz body; out 0x80, al; ud2
    var code: [UInt8] = [0xbf] + (0..<4).map { UInt8(truncatingIfNeeded: count >> (8 * $0)) }
    code += body + [0xff, 0xcf, 0x75, UInt8(truncatingIfNeeded: -(body.count + 4))]
    return code + [0xe6, 0x80, 0x0f, 0x0b]
  }
  // In the kernel: the same loop with and without the exiting instruction.
  let inKernel = 20_000
  var timed: [Int64] = []
  for body: [UInt8] in [[0x31, 0xc0, 0x0f, 0xa2], [0x31, 0xc0, 0x90, 0x90]] {  // xor eax, eax; cpuid
    let guest = try machine(loop(inKernel, body))
    let start = ContinuousClock.now
    let exit = try #require(guest.cpu.run())
    timed.append(nanoseconds(ContinuousClock.now - start))
    #expect(exit.reason == .portIo)
  }
  // To the VMM and back.
  let exits = 2_000
  let guest = try machine(loop(exits, [0xe6, 0x80]))
  let start = ContinuousClock.now
  var seen = 0
  while let exit = guest.cpu.run(), exit.reason == .portIo, seen <= exits {
    seen += 1
    guard guest.cpu.completePortOutput(port: 0x80, width: 1, data: exit.data) else { break }
  }
  let elapsed = nanoseconds(ContinuousClock.now - start)
  #expect(seen == exits + 1)
  print(
    "vmx run path: \((timed[0] - timed[1]) / Int64(inKernel)) ns per in-kernel exit; "
      + "\(elapsed / Int64(exits)) ns per round trip to the VMM")
}
#endif

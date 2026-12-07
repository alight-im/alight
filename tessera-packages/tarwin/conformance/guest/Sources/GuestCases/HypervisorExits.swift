import GuestSuite
import TarwinHV
import TarwinMM
import TarwinSyscall

// On-target §34.1 Hypervisor exit-decoding, register-access and
// interrupt-routing mechanism cases. Like the lifecycle cases in
// Hypervisor.swift these do not emulate a virtual machine: they execute the
// production decoders, register-transfer algebra, exit wire encoding and
// interrupt-file state machines in the freestanding image, so a plan that
// names them receives frames with real pass/fail behavior rather than no
// frame at all.

private func hypervisorRegisterSets(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "register-sets"
  ) { checks in
    // AArch64: X0...X30 spill in order and X31 names the SP shadow, never a
    // thirty-second spill slot that does not exist.
    let armSpill = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 31)
    let armSP = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    armSpill.initialize(repeating: 0)
    armSP.initialize(to: 0)
    defer {
      armSpill.deallocate()
      armSP.deallocate()
    }
    guard let arm = GuestIntegerRegisters.arm64(x0Through30: armSpill, spEL1: armSP) else {
      checks.fail("the exact thirty-one-slot aarch64 bank is valid")
      return
    }
    checks.expect(arm.count == 32, "aarch64 publishes thirty-two integer slots")
    checks.expect(
      GuestIntegerRegisters.arm64(
        x0Through30: UnsafeMutableBufferPointer(
          start: armSpill.baseAddress, count: 30),
        spEL1: armSP) == nil,
      "a short aarch64 spill bank is refused")
    let cpu = VirtualCpuState(creator: 7)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 32)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    var index = 0
    while index < 32 {
      words[index] = 0x1000 &+ UInt64(index)
      index &+= 1
    }
    checks.expect(
      arm.transfer(TarwinCall.virtualCpuSetRegisters, cpu: cpu, words: words) == .ok,
      "a full-width aarch64 write is accepted on a stopped vCPU")
    checks.expect(
      armSpill[0] == 0x1000 && armSpill[30] == 0x101e && armSP.pointee == 0x101f,
      "writes land in spill order with slot thirty-one in the SP shadow")
    var other = VirtualCpuState(creator: 3)
    checks.expect(other.begin(3) == .enter, "the register case runs one vCPU")
    checks.expect(
      arm.transfer(TarwinCall.virtualCpuSetRegisters, cpu: other, words: words) == .busy,
      "a running vCPU refuses register mutation")
    checks.expect(
      arm.transfer(TarwinCall.virtualCpuGetRegisters, cpu: other, words: words) == .busy,
      "a running vCPU refuses register reads")
    _ = other.finish(.hypercall)
    var index2 = 0
    while index2 < 32 {
      words[index2] = 0
      index2 &+= 1
    }
    checks.expect(
      arm.transfer(TarwinCall.virtualCpuGetRegisters, cpu: cpu, words: words) == .ok,
      "a full-width aarch64 read is accepted on a stopped vCPU")
    checks.expect(
      words[0] == 0x1000 && words[30] == 0x101e && words[31] == 0x101f,
      "reads return spill order with the SP shadow last")
    checks.expect(
      arm.transfer(0, cpu: cpu, words: words) == .invalid,
      "another call number is not a register transfer")
    let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 31)
    short.initialize(repeating: 0)
    defer { short.deallocate() }
    checks.expect(
      arm.transfer(TarwinCall.virtualCpuGetRegisters, cpu: cpu, words: short) == .invalid,
      "a short word bank is not a register transfer")

    // x64: RAX and RSP live in their shadow slots while the fourteen spills
    // follow the entry stub's order; the architectural ModRM numbering is
    // the caller-facing order.
    let xSpill = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 14)
    let xrax = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    let xrsp = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    xSpill.initialize(repeating: 0)
    xrax.initialize(to: 0)
    xrsp.initialize(to: 0)
    defer {
      xSpill.deallocate()
      xrax.deallocate()
      xrsp.deallocate()
    }
    guard let x64 = GuestIntegerRegisters.x64(spills: xSpill, rax: xrax, rsp: xrsp) else {
      checks.fail("the exact fourteen-slot x64 bank is valid")
      return
    }
    checks.expect(x64.count == 16, "x64 publishes sixteen integer slots")
    let xwords = UnsafeMutableBufferPointer(rebasing: words[0..<16])
    var xi = 0
    while xi < 16 {
      xwords[xi] = 0x2000 &+ UInt64(xi)
      xi &+= 1
    }
    checks.expect(
      x64.transfer(TarwinCall.virtualCpuSetRegisters, cpu: cpu, words: words) == .invalid,
      "a bank wider than the x64 slot count is not a register transfer")
    checks.expect(
      x64.transfer(TarwinCall.virtualCpuSetRegisters, cpu: cpu, words: xwords) == .ok,
      "a full-width x64 write is accepted")
    checks.expect(xrax.pointee == 0x2000, "slot zero is the RAX shadow")
    checks.expect(xrsp.pointee == 0x2004, "slot four is the RSP shadow")
    checks.expect(
      xSpill[0] == 0x2003 && xSpill[1] == 0x2001 && xSpill[2] == 0x2002,
      "RBX, RCX and RDX spill in entry-stub order under ModRM slots three, one and two")
    checks.expect(
      xSpill[13] == 0x200f,
      "R15 is the last spill slot")
    // rv64: x0 is hardwired; a nonzero write to it invalidates the transfer
    // and leaves every architectural bit untouched.
    let rvSpill = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 32)
    rvSpill.initialize(repeating: 0)
    defer { rvSpill.deallocate() }
    guard let rv = GuestIntegerRegisters.rv64(x0Through31: rvSpill) else {
      checks.fail("the exact thirty-two-slot rv64 bank is valid")
      return
    }
    var ri = 0
    while ri < 32 {
      words[ri] = 0x3000 &+ UInt64(ri)
      ri &+= 1
    }
    checks.expect(
      rv.transfer(TarwinCall.virtualCpuSetRegisters, cpu: cpu, words: words) == .invalid,
      "a nonzero x0 write invalidates the whole rv64 transfer")
    checks.expect(rvSpill[5] == 0, "the invalid rv64 transfer writes nothing")
    words[0] = 0
    checks.expect(
      rv.transfer(TarwinCall.virtualCpuSetRegisters, cpu: cpu, words: words) == .ok,
      "a zero x0 write is accepted")
    checks.expect(
      rvSpill[0] == 0 && rvSpill[5] == 0x3005,
      "x0 stays zero while the writable slots land")
    rvSpill[0] = 99
    var ri2 = 0
    while ri2 < 32 {
      words[ri2] = 0
      ri2 &+= 1
    }
    checks.expect(
      rv.transfer(TarwinCall.virtualCpuGetRegisters, cpu: cpu, words: words) == .ok,
      "the rv64 read succeeds")
    checks.expect(
      words[0] == 0,
      "x0 reads as zero even when the shadow storage is corrupted")
    checks.completeSegment(0)
  }
}

private func hypervisorInterruptRouting(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "interrupt-routing"
  ) { checks in
    // The GIC list-register injection never programs an occupied register,
    // never claims a special or reserved INTID and always carries the HW and
    // Group 1 bits of a virtual interrupt.
    guard let irq = ArmVirtualIRQ(interrupt: 33, priority: 0x20) else {
      checks.fail("a group-one SPI is a valid virtual interrupt")
      return
    }
    checks.expect(
      irq.listValue & (UInt64(1) << 62) != 0 && irq.listValue & (UInt64(1) << 60) != 0,
      "the list value carries the pending and hardware bits")
    checks.expect(
      irq.listValue & 0xffff_ffff == 33 && (irq.listValue >> 48) & 0xff == 0x20,
      "the list value carries the exact INTID and priority")
    checks.expect(
      ArmVirtualIRQ(interrupt: 1020, priority: 0) == nil,
      "a special INTID is refused")
    checks.expect(
      ArmVirtualIRQ(interrupt: 2000, priority: 0) == nil,
      "the reserved INTID namespace is refused")
    checks.expect(
      ArmVirtualIRQ(interrupt: 8192, priority: 0) != nil,
      "the LPI namespace is representable")
    var writtenIndex = -1
    var writtenValue: UInt64 = 0
    checks.expect(
      irq.inject(count: 4, empty: 0b0010) { index, value in
        writtenIndex = index
        writtenValue = value
        return true
      }, "injection into a bank with an empty register succeeds")
    checks.expect(
      writtenIndex == 1 && writtenValue == irq.listValue,
      "the lowest empty list register receives the interrupt")
    checks.expect(
      !irq.inject(count: 4, empty: 0) { _, _ in true },
      "a full list-register bank refuses injection")
    checks.expect(
      !irq.inject(count: 0, empty: 0xffff) { _, _ in true },
      "a zero-width bank is not a list-register bank")
    checks.expect(
      !irq.inject(count: 17, empty: 0xffff) { _, _ in true },
      "a bank wider than sixteen registers is not a list-register bank")

    // The IMSIC guest file implements the architectural pending/enable/
    // threshold priority scan and the exact indirect-register discipline.
    guard var file = GuestInterruptFile(lastID: 255) else {
      checks.fail("a whole four-bank interrupt file is valid")
      return
    }
    checks.expect(GuestInterruptFile(lastID: 62) == nil, "a partial bitmap bank is invalid")
    checks.expect(GuestInterruptFile(lastID: 2048) == nil, "beyond the architectural maximum is invalid")
    checks.expect(file.post(0) == false, "identity zero cannot be posted")
    checks.expect(file.post(256) == false, "an identity past the file cannot be posted")
    checks.expect(file.post(64) && file.post(3), "in-range identities post")
    checks.expect(file.top() == 0, "pending but disabled identities are not selected")
    checks.expect(file.setEnabled(3, true) && file.setEnabled(64, true), "identities enable")
    checks.expect(file.top() == 3, "the lowest pending enabled identity is selected first")
    file.threshold = 3
    checks.expect(
      file.top() == 0,
      "a threshold at the lowest eligible identity selects none below it")
    file.threshold = 4
    checks.expect(file.top() == 3, "an identity below the threshold is still selected")
    file.threshold = 0
    checks.expect(!file.lineAsserted, "delivery gates the external line")
    file.delivery = true
    checks.expect(file.lineAsserted, "delivery with an eligible identity asserts the line")
    checks.expect(file.topEI() == (3 << 16) | 3, "topei mirrors the identity into both fields")
    checks.expect(file.claim() == 3, "the claim returns the selected identity")
    checks.expect(file.top() == 64, "the claim clears exactly the claimed identity")
    checks.expect(
      file.readIndirect(IMSICIndirectRegister.eidelivery) == 1,
      "eidelivery reads back the delivery bit")
    checks.expect(
      file.readIndirect(IMSICIndirectRegister.eip0 + 1) == nil,
      "an odd bitmap selector is not an aligned pair access")
    checks.expect(
      file.readIndirect(IMSICIndirectRegister.eip0) != nil,
      "an even in-range bitmap selector reads the pending pair")
    checks.expect(
      file.writeIndirect(IMSICIndirectRegister.eie0, value: 1, mask: 1) == true,
      "an eie write reports success")
    checks.expect(
      file.readIndirect(IMSICIndirectRegister.eie0) == 8,
      "the eie0 pair holds the enabled identity three while identity zero stays read-only zero")
    file.reset()
    checks.expect(
      !file.delivery && file.threshold == 0 && file.top() == 0,
      "reset clears delivery, threshold and enables")
    checks.expect(
      file.setEnabled(64, true) && file.top() == 64,
      "reset retains the posted pending edge")
    checks.completeSegment(0)
  }
}

private func hypervisorExitSystemRegister(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "exit-system-register"
  ) { checks in
    // AArch64 MSR: op0=2 op1=3 CRn=4 CRm=5 op2=1, write Rt=9. The kernel
    // decodes the selector in architectural bit order, asks the delegation
    // policy first and captures the write datum from the stopped vCPU.
    let msr: UInt64 =
      (1 << 25) | (0x18 << 26) | (2 << 20) | (1 << 17) | (3 << 14) | (4 << 10) | (9 << 5) | (5 << 1)
    let expectedSelector: UInt64 = (2 << 14) | (3 << 11) | (4 << 7) | (5 << 3) | 1
    guard let writeExit = armSystemExit(
      esr: msr, interruptPending: false,
      allow: { selector, write in
        selector == expectedSelector && write
      },
      readGPR: { number in number == 9 ? 0xabcd : 0 })
    else {
      checks.fail("a delegated aarch64 MSR decodes")
      return
    }
    checks.expect(
      writeExit.reason == .systemRegister && writeExit.address == expectedSelector,
      "the exit names the system-register selector in architectural order")
    checks.expect(
      writeExit.write && writeExit.data == 0xabcd && writeExit.registerIndex == 9,
      "the exit carries the write direction, datum and target register")
    checks.expect(
      armSystemExit(
        esr: msr, interruptPending: false,
        allow: { _, _ in false }, readGPR: { _ in 0 }) == nil,
      "an undelegated system register stays in the kernel")
    checks.expect(
      armSystemExit(
        esr: msr | (1 << 22), interruptPending: false,
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "a nonzero RES0 syndrome bit is not a system-register exit")
    checks.expect(
      armSystemExit(
        esr: msr | (UInt64(1) << 40), interruptPending: false,
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "a syndrome with high bits set is not a system-register exit")
    // MRS is the read direction: the write datum is not consulted and the
    // target register is still the architectural Rt.
    let mrs = msr | 1
    guard let readExit = armSystemExit(
      esr: mrs, interruptPending: false,
      allow: { _, write in !write }, readGPR: { _ in 0xffff })
    else {
      checks.fail("a delegated aarch64 MRS decodes")
      return
    }
    checks.expect(
      !readExit.write && readExit.data == 0 && readExit.registerIndex == 9,
      "a read exit carries no datum")

    // RISC-V CSRRW with x0 as destination is a pure write of the source
    // register; CSRRS with a zero source is a pure read. Anything with two
    // ordered effects stays in the architecture exception path.
    let csrrw: UInt64 = (0x304 << 20) | (5 << 15) | (1 << 12) | (0 << 7) | 0x73
    guard let csrWrite = rvSystemExit(
      cause: 22, hstatus: 0x180, pc: 0x1000, stval: csrrw,
      interruptPending: false, fetch: { _ in nil },
      allow: { csr, write in csr == 0x304 && write },
      readGPR: { number in number == 5 ? 77 : 0 })
    else {
      checks.fail("a pure rv64 CSR write decodes")
      return
    }
    checks.expect(
      csrWrite.reason == .systemRegister && csrWrite.address == 0x304
        && csrWrite.write && csrWrite.data == 77 && csrWrite.registerIndex == 5,
      "the CSR write exit carries the csr, source datum and source register")
    let csrrs: UInt64 = (0x304 << 20) | (0 << 15) | (2 << 12) | (7 << 7) | 0x73
    guard let csrRead = rvSystemExit(
      cause: 22, hstatus: 0x180, pc: 0x1000, stval: csrrs,
      interruptPending: false, fetch: { _ in nil },
      allow: { _, write in !write },
      readGPR: { _ in 0xffff })
    else {
      checks.fail("a pure rv64 CSR read decodes")
      return
    }
    checks.expect(
      !csrRead.write && csrRead.registerIndex == 7 && csrRead.data == 0,
      "the CSR read exit names its destination and no datum")
    let rmw: UInt64 = (0x304 << 20) | (5 << 15) | (2 << 12) | (7 << 7) | 0x73
    checks.expect(
      rvSystemExit(
        cause: 22, hstatus: 0x180, pc: 0x1000, stval: rmw,
        interruptPending: false, fetch: { _ in nil },
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "a read-modify-write CSR operation is not one exit record")
    checks.expect(
      rvSystemExit(
        cause: 22, hstatus: 0x180, pc: 0x1000, stval: csrrw,
        interruptPending: false, fetch: { _ in nil },
        allow: { _, _ in false }, readGPR: { _ in 0 }) == nil,
      "an undelegated CSR stays in the kernel")
    checks.expect(
      rvSystemExit(
        cause: 21, hstatus: 0x180, pc: 0x1000, stval: csrrw,
        interruptPending: false, fetch: { _ in nil },
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "a load fault cause is not a virtual-instruction decode")
    checks.completeSegment(0)
  }
}

private func hypervisorExitWait(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "exit-wait"
  ) { checks in
    // AArch64 WFI traps through the WFx exception class with a zero
    // instruction-specific syndrome; WFE sets bit zero and stays in the
    // kernel, and a pending interrupt makes the wait already satisfied.
    let wfi: UInt64 = (1 << 25) | (1 << 26)
    guard let idle = armSystemExit(
      esr: wfi, interruptPending: false,
      allow: { _, _ in true }, readGPR: { _ in 0 })
    else {
      checks.fail("an aarch64 WFI with no pending interrupt is a wait exit")
      return
    }
    checks.expect(idle.reason == .wait, "the WFI exit is the idle wait")
    checks.expect(
      armSystemExit(
        esr: wfi, interruptPending: true,
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "a deliverable interrupt means the wait never blocks")
    checks.expect(
      armSystemExit(
        esr: wfi | 1, interruptPending: false,
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "WFE is not a wait-for-interrupt exit")
    checks.expect(
      armSystemExit(
        esr: wfi & ~(1 << 25), interruptPending: false,
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "a trap without the valid-instruction-length bit is not decoded")

    // RISC-V WFI is the uncompressed SYSTEM encoding 0x10500073 decoded only
    // under the virtual-instruction cause with both effective-privilege bits.
    checks.expect(
      rvSystemExit(
        cause: 22, hstatus: 0x180, pc: 0x2000, stval: 0x1050_0073,
        interruptPending: false, fetch: { _ in nil },
        allow: { _, _ in true }, readGPR: { _ in 0 })?.reason == .wait,
      "an rv64 WFI with no pending interrupt is a wait exit")
    checks.expect(
      rvSystemExit(
        cause: 22, hstatus: 0x180, pc: 0x2000, stval: 0x1050_0073,
        interruptPending: true, fetch: { _ in nil },
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "a pending interrupt satisfies the rv64 wait before decode")
    checks.expect(
      rvSystemExit(
        cause: 22, hstatus: 0x100, pc: 0x2000, stval: 0x1050_0073,
        interruptPending: false, fetch: { _ in nil },
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "a trap without both hstatus privilege bits is not guest WFI evidence")
    checks.expect(
      rvSystemExit(
        cause: 22, hstatus: 0x180, pc: 0x2001, stval: 0x1050_0073,
        interruptPending: false, fetch: { _ in nil },
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "a misaligned program counter is not decodable guest text")
    checks.completeSegment(0)
  }
}

private func hypervisorExitHypercall(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "exit-hypercall"
  ) { checks in
    // Every architecture's hypercall trigger is distinct in kind so the VMM
    // never applies one architecture's register convention to another's.
    let hvc64: UInt64 = (1 << 25) | (0x16 << 26) | 7
    guard let arm64 = armHypercallExit(esr: hvc64) else {
      checks.fail("a valid HVC64 syndrome decodes")
      return
    }
    checks.expect(
      arm64.reason == .hypercall && arm64.hypercall?.kind == .hvc
        && arm64.hypercall?.immediate == 7 && arm64.hypercall?.aarch32 == false,
      "HVC64 carries its immediate and sixty-four-bit trigger")
    let hvc32: UInt64 = (1 << 25) | (0x12 << 26) | 3
    checks.expect(
      armHypercallExit(esr: hvc32)?.hypercall?.aarch32 == true,
      "HVC32 is the AArch32 trigger")
    checks.expect(
      armHypercallExit(esr: hvc64 | (UInt64(1) << 40)) == nil,
      "a syndrome with high bits set is not hypercall evidence")
    checks.expect(
      armHypercallExit(esr: hvc64 | (1 << 16)) == nil,
      "a nonzero RES0 syndrome field is not hypercall evidence")
    checks.expect(
      vmxHypercallExit(basicReason: 18)?.hypercall?.kind == .vmcall,
      "VMX basic reason eighteen is VMCALL")
    checks.expect(
      vmxHypercallExit(basicReason: 19) == nil,
      "another VMX basic reason is not a hypercall")
    checks.expect(
      svmHypercallExit(exitCode: 0x81)?.hypercall?.kind == .vmmcall,
      "SVM exit code eighty-one is VMMCALL")
    checks.expect(
      rvHypercallExit(cause: 10)?.hypercall?.kind == .sbiEcall,
      "rv64 cause ten is the VS environment call")
    checks.expect(
      rvHypercallExit(cause: 10 | (1 << 63)) == nil,
      "an interrupt cause is not the environment call")

    // The fixed twelve-word exit record encodes a hypercall with kind in
    // word eleven and zeroed port fields; metadata of another exit kind can
    // never smuggle itself through the wire shape.
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 12)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    checks.expect(
      encodeExit(arm64, into: words),
      "the valid hypercall record encodes")
    checks.expect(
      words[0] == 3 && words[11] & 0xff == 1 && (words[11] >> 8) & 0xffff == 7,
      "the wire carries the hypercall reason, kind and immediate")
    checks.expect(
      words[6] == 0 && words[7] == 0 && words[8] == 0,
      "a hypercall record carries no port fields")
    let mismatched = ExitRecord(
      reason: .hypercall, address: 0, width: 0, write: false, data: 0,
      registerIndex: 0,
      portIO: X64PortIOInfo(
        port: 0x3f8, width: 1, input: false, string: false, repeated: false,
        immediatePort: false, count: 1, memoryAddress: 0, data: 0))
    checks.expect(
      !encodeExit(mismatched, into: words),
      "port metadata on a hypercall record cannot encode")
    let wrongLength = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 11)
    wrongLength.initialize(repeating: 0)
    defer { wrongLength.deallocate() }
    checks.expect(
      !encodeExit(arm64, into: wrongLength),
      "the fixed record does not encode into eleven words")
    checks.completeSegment(0)
  }
}

private func hypervisorExitShutdownReset(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "exit-shutdown-reset"
  ) { checks in
    // PSCI power-state calls are machine-lifecycle exits decoded out of the
    // hypercall path before any vendor hypercall rediscovery; the same holds
    // for the SBI system-reset extension. Every other function remains the
    // monitor's ordinary hypercall input.
    let hvc: UInt64 = (1 << 25) | (0x16 << 26)
    let psciOff = armSystemExit(
      esr: hvc, interruptPending: false,
      allow: { _, _ in true },
      readGPR: { number in number == 0 ? 0x8400_0008 : 0 })
    checks.expect(
      psciOff?.reason == .shutdown && psciOff?.address == 0 && psciOff?.data == 0,
      "PSCI SYSTEM_OFF is the shutdown lifecycle exit")
    let psciReset = armSystemExit(
      esr: hvc, interruptPending: false,
      allow: { _, _ in true },
      readGPR: { number in number == 0 ? 0x8400_0009 : 0 })
    checks.expect(
      psciReset?.reason == .reset,
      "PSCI SYSTEM_RESET is the reset lifecycle exit")
    let psciReset2 = armSystemExit(
      esr: hvc, interruptPending: false,
      allow: { _, _ in true },
      readGPR: { number in number == 0 ? 0x8400_0012 : 0 })
    checks.expect(
      psciReset2?.reason == .reset,
      "PSCI SYSTEM_RESET2 is the same reset lifecycle exit")
    let psciCpuOn = armSystemExit(
      esr: hvc, interruptPending: false,
      allow: { _, _ in true },
      readGPR: { number in number == 0 ? 0x8400_0003 : 0 })
    checks.expect(
      psciCpuOn?.reason == .hypercall,
      "a CPU power-management PSCI call remains a hypercall exit")
    checks.expect(
      psciOff?.hypercall == nil,
      "a lifecycle exit carries no hypercall metadata")

    // SBI: the legacy shutdown extension and SRST function zero classify by
    // reset type; reserved types stay monitor input rather than lifecycle.
    let sbiLegacy = rvSystemExit(
      cause: 10, hstatus: 0, pc: 0, stval: 0,
      interruptPending: false, fetch: { _ in nil },
      allow: { _, _ in true },
      readGPR: { number in number == 17 ? 8 : 0 })
    checks.expect(
      sbiLegacy?.reason == .shutdown,
      "the legacy SBI shutdown extension is the shutdown exit")
    let sbiCold = rvSystemExit(
      cause: 10, hstatus: 0, pc: 0, stval: 0,
      interruptPending: false, fetch: { _ in nil },
      allow: { _, _ in true },
      readGPR: { number in
        switch number {
        case 17: return 0x5352_5354
        case 16: return 0
        case 10: return 1
        default: return 0
        }
      })
    checks.expect(
      sbiCold?.reason == .reset,
      "SRST cold reboot is the reset exit")
    let sbiReserved = rvSystemExit(
      cause: 10, hstatus: 0, pc: 0, stval: 0,
      interruptPending: false, fetch: { _ in nil },
      allow: { _, _ in true },
      readGPR: { number in
        switch number {
        case 17: return 0x5352_5354
        case 16: return 0
        case 10: return 9
        default: return 0
        }
      })
    checks.expect(
      sbiReserved?.reason == .hypercall,
      "a reserved SRST reset type remains monitor hypercall input")
    let sbiOtherFunction = rvSystemExit(
      cause: 10, hstatus: 0, pc: 0, stval: 0,
      interruptPending: false, fetch: { _ in nil },
      allow: { _, _ in true },
      readGPR: { number in
        switch number {
        case 17: return 0x5352_5354
        case 16: return 1
        case 10: return 0
        default: return 0
        }
      })
    checks.expect(
      sbiOtherFunction?.reason == .hypercall,
      "another SRST function remains monitor hypercall input")
    checks.completeSegment(0)
  }
}

private func hypervisorExitMMIO(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "exit-mmio"
  ) { checks in
    // AArch64 stage-two data-abort decode: valid only with the ISV/IL bits,
    // an exact access-size field, an aligned faulting address inside the IPA
    // limit and a registered device extent. The exit carries the stored
    // datum masked to the access width, never wider register residue.
    // SAS=word at bits 23...22, SSE bit 21, WnR bit 6, Rt at bits 20...16.
    let esrWrite: UInt64 =
      (0x24 << 26) | (3 << 24) | (0b10 << 22) | (1 << 6) | (9 << 16) | 6
    guard let store = ArmMMIOAccess(
      esr: esrWrite, far: 0x4000, hpfar: 0x40,
      registered: { address, width in address == 0x4000 && width == 4 })
    else {
      checks.fail("a valid stage-two MMIO store decodes")
      return
    }
    checks.expect(
      store.width == 4 && store.write && store.register == 9,
      "the store decodes width, direction and target register")
    let storeExit = store.exit { number in number == 9 ? 0xdead_beef_1234 : 0 }
    checks.expect(
      storeExit.reason == .mmio && storeExit.address == 0x4000
        && storeExit.data == 0xbeef_1234,
      "the store datum is masked to the access width")
    checks.expect(
      ArmMMIOAccess(
        esr: esrWrite, far: 0x4002, hpfar: 0x40,
        registered: { _, _ in true }) == nil,
      "a misaligned faulting address is not MMIO evidence")
    checks.expect(
      ArmMMIOAccess(
        esr: esrWrite & ~(UInt64(1) << 24), far: 0x4000, hpfar: 0x40,
        registered: { _, _ in true }) == nil,
      "a syndrome without the valid bit is not MMIO evidence")
    checks.expect(
      ArmMMIOAccess(
        esr: esrWrite, far: 0x4000, hpfar: 0x40,
        registered: { _, _ in false }) == nil,
      "an unregistered extent is not device MMIO")
    checks.expect(
      ArmMMIOAccess(
        esr: esrWrite | (1 << 21), far: 0x4000, hpfar: 0x40,
        registered: { _, _ in true }) == nil,
      "a sign-extending store is architecturally impossible")
    // A sign-extended byte load reaches the stopped vCPU's register with the
    // sign replicated through the whole lane.
    let esrLoad: UInt64 =
      (0x24 << 26) | (3 << 24) | (0b00 << 22) | (1 << 21) | (1 << 15) | (5 << 16) | 6
    guard let load = ArmMMIOAccess(
      esr: esrLoad, far: 0x8000, hpfar: 0x80,
      registered: { _, _ in true })
    else {
      checks.fail("a valid sign-extending byte load decodes")
      return
    }
    checks.expect(
      !load.write && load.width == 1,
      "the load decodes direction and width")
    var written: UInt64 = 0
    var writtenRegister: UInt64 = 99
    load.completeLoad(0x80) { register, value in
      writtenRegister = register
      written = value
    }
    checks.expect(
      writtenRegister == 5 && written == UInt64.max &- 0x7f,
      "the load completion sign-extends the byte into the target register")
    checks.completeSegment(0)
  }
}

private func hypervisorRemoteShootdown(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "remote-shootdown"
  ) { checks in
    // The shootdown coordinator is caller-pinned storage over per-CPU
    // mailboxes, exactly as a kernel composition pins it. The case drives the
    // portable ordering contract: targets are published before signalling,
    // the broadcast form completes without per-CPU interruption, the IPI form
    // completes only after every resident CPU acknowledges, a second
    // generation is busy while the first is in flight, and a guest extent is
    // unpinned only after exact completion evidence.
    let mailboxes = UnsafeMutablePointer<TranslationShootdownCpuState>.allocate(capacity: 2)
    mailboxes.initialize(to: TranslationShootdownCpuState())
    mailboxes.advanced(by: 1).initialize(to: TranslationShootdownCpuState())
    let references = UnsafeMutableBufferPointer<TranslationShootdownCpuReference>.allocate(
      capacity: 2)
    references.initialize(repeating: TranslationShootdownCpuReference(mailboxes))
    references[1] = TranslationShootdownCpuReference(mailboxes.advanced(by: 1))
    let coordinatorStorage = UnsafeMutablePointer<TranslationShootdown>.allocate(capacity: 1)
    var ready = false
    if let coordinator = TranslationShootdown(cpus: UnsafeBufferPointer(references)) {
      coordinatorStorage.initialize(to: coordinator)
      ready = true
    }
    guard ready,
      let revocation = GuestTranslationRevocation(
        coordinator: UnsafePointer(coordinatorStorage), contextID: 7, pageSize: 4096)
    else {
      checks.fail("a two-CPU coordinator over distinct mailboxes is valid")
      references.deallocate()
      mailboxes.deallocate()
      coordinatorStorage.deallocate()
      return
    }
    defer {
      coordinatorStorage.deallocate()
      references.deallocate()
      mailboxes.deallocate()
    }
    checks.expect(
      GuestTranslationRevocation(
        coordinator: UnsafePointer(coordinatorStorage), contextID: 7, pageSize: 3000) == nil,
      "a non-power-of-two stage-two granularity is refused")
    checks.expect(revocation.contextID == 7, "the composition keeps its exact context identity")

    // Broadcast form: one architecture operation completes the whole context
    // without interrupting any CPU.
    var broadcastTicket: UInt64 = 0
    var broadcastCount = 0
    let broadcasted = revocation.invalidateContext(
      initiatingCpu: 0, broadcastAvailable: true,
      residentContext: { cpu in cpu < 2 ? 7 : nil },
      broadcastInvalidate: { ticket in
        broadcastTicket = ticket
        broadcastCount &+= 1
        return true
      },
      localInvalidate: { _ in false },
      sendIpi: { _, _ in false })
    if case .complete(let ticket) = broadcasted {
      checks.expect(ticket == broadcastTicket, "the broadcast completion carries its own ticket")
    } else {
      checks.fail("the broadcast form completes without per-CPU invalidation")
    }
    checks.expect(broadcastCount == 1, "the broadcast invalidation ran exactly once")
    checks.expect(
      revocation.completion() == .idle,
      "the coordinator is idle after a completed broadcast")

    // IPI form: the initiating CPU invalidates locally, the remote resident
    // is signalled, and completion waits for its acknowledgment rather than
    // for delivery.
    var localTicket: UInt64 = 0
    var ipiCpu = -1
    var ipiTicket: UInt64 = 0
    let started = revocation.invalidateContext(
      initiatingCpu: 0, broadcastAvailable: false,
      residentContext: { cpu in cpu < 2 ? 7 : nil },
      broadcastInvalidate: { _ in false },
      localInvalidate: { ticket in
        localTicket = ticket
        return true
      },
      sendIpi: { cpu, ticket in
        ipiCpu = cpu
        ipiTicket = ticket
        return true
      })
    guard case .pending(let pendingTicket) = started else {
      checks.fail("a remote resident makes the shootdown pending")
      return
    }
    checks.expect(localTicket == pendingTicket, "the initiating CPU invalidates the same ticket")
    checks.expect(
      ipiCpu == 1 && ipiTicket == pendingTicket,
      "exactly the remote resident CPU is signalled with the ticket")
    checks.expect(
      revocation.completion() == .pending(pendingTicket),
      "delivery alone is not completion")
    // While the first generation is in flight the shared coordinator admits
    // no second one; the extent backing stays quarantined either way.
    let second = revocation.invalidateContext(
      initiatingCpu: 0, broadcastAvailable: true,
      residentContext: { _ in 7 },
      broadcastInvalidate: { _ in true },
      localInvalidate: { _ in true },
      sendIpi: { _, _ in true })
    checks.expect(second == .busy, "a second generation cannot start during the first")
    // The remote CPU's handler invalidates and only then acknowledges; a
    // stale or future ticket can never satisfy the generation.
    checks.expect(
      !mailboxes.advanced(by: 1).pointee.acknowledge(pendingTicket &+ 2),
      "a future ticket is not acknowledgment evidence")
    checks.expect(
      mailboxes.advanced(by: 1).pointee.acknowledge(pendingTicket),
      "the exact requested ticket acknowledges")
    checks.expect(
      revocation.completion() == .complete(pendingTicket),
      "every resident acknowledgment completes the generation")

    // A retired guest extent detaches before the first invalidation and its
    // backing pin is released only after the shootdown completes. Here the
    // initiator is the only resident, so completion is immediate.
    var extent = GuestExtent()
    var sequence: UInt64 = 0
    var operations: UInt64 = 0
    func operation(_ code: UInt64) {
      sequence |= code << (operations * 8)
      operations &+= 1
    }
    let pin: (UInt64, UInt64) -> UInt64 = { _, _ in 55 }
    let install: (UInt64, UInt64, UInt64, UInt64) -> Bool = { _, _, _, _ in true }
    let unpin: (UInt64) -> Void = { token in
      if token == 55 { operation(4) }
    }
    checks.expect(
      extent.map(
        0x8000, 0, 0x2000, 1 << 40, 1 << 30, 4096, 3, 3, pin, install, unpin),
      "the shootdown case maps one extent")
    operations = 0
    sequence = 0
    var detachedBeforeInvalidate = false
    var detachCompleted = false
    let progress = revocation.retirePages(
      &extent, initiatingCpu: 0, broadcastAvailable: false,
      residentContext: { cpu in cpu == 0 ? 7 : nil },
      detach: { start, size in
        operation(1)
        detachCompleted = start == 0x8000 && size == 0x2000
        return detachCompleted
      },
      broadcastInvalidate: { _, _, _ in false },
      localInvalidate: { _, _, _ in
        operation(2)
        detachedBeforeInvalidate = detachCompleted
        return true
      },
      sendIpi: { _, _, _, _ in false },
      unpin: unpin)
    checks.expect(
      progress == .complete && extent.phase == .empty,
      "a locally resident retirement completes and empties the extent")
    checks.expect(
      detachedBeforeInvalidate,
      "the extent is detached before any invalidation operation")
    checks.expect(
      operations == 3 && sequence == 0x040201,
      "retirement detaches, invalidates and only then releases the backing pin")
    checks.expect(extent.pin == 0, "the retired extent holds no pin")
    checks.completeSegment(0)
  }
}

/// Exit-decoding, register-access, interrupt-routing and translation
/// revocation cases, registered beside the lifecycle cases of Hypervisor.swift.
func hypervisorExitCases() -> [GuestCase] {
  [
    GuestCase("hv.register-sets", hypervisorRegisterSets),
    GuestCase("hv.interrupt-routing", hypervisorInterruptRouting),
    GuestCase("hv.remote-shootdown", hypervisorRemoteShootdown),
    GuestCase("hv.exit.mmio", hypervisorExitMMIO),
    GuestCase("hv.exit.hypercall", hypervisorExitHypercall),
    GuestCase("hv.exit.system-register", hypervisorExitSystemRegister),
    GuestCase("hv.exit.wait", hypervisorExitWait),
    GuestCase("hv.exit.shutdown-reset", hypervisorExitShutdownReset),
  ]
}

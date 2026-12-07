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

private func hypervisorGuestDetect(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "guest-detect"
  ) { checks in
    // The guest detector consumes exactly the architectural answers the host
    // side publishes. Bare metal and a foreign hypervisor never become a
    // Tarwin detection merely because a paravirtual interface exists.
    let presence = HypervisorPresence.x64 { leaf in
      if leaf == 1 { return (0, 0, 1 << 31, 0) }
      return X64HypervisorLeaves.cpuid(leaf: leaf) ?? (0, 0, 0, 0)
    }
    checks.expect(
      presence?.tarwin == true && presence?.clock == true && presence?.stealTime == true
        && presence?.kick == true && presence?.yield == true
        && presence?.featureBase == X64HypervisorLeaves.compatibleBase,
      "an x64 guest detects Tarwin through the host's published leaves")
    checks.expect(
      HypervisorPresence.x64(cpuid: { _ in (0x4000_0001, 1, 2, 3) }) == nil,
      "the hypervisor-present bit is mandatory")
    let foreign = HypervisorPresence.x64 { leaf in
      switch leaf {
      case 1: return (0, 0, 1 << 31, 0)
      case 0x4000_0000: return (0x4000_0001, 0x4b4d_564b, 0x564b_4d56, 0x4d)
      case 0x4000_0001: return (1 << 5, 0, 0, 0)
      default: return (0, 0, 0, 0)
      }
    }
    checks.expect(
      foreign?.tarwin == false && foreign?.stealTime == true && foreign?.kick == false,
      "a foreign KVM-compatible interface is not Tarwin identity")

    let arm = HypervisorPresence.arm { x0, x1 in
      if let id = armVendorIdentity(x0: x0) {
        return [UInt64(id[0]), UInt64(id[1]), UInt64(id[2]), UInt64(id[3])]
      }
      if case .complete(let r0, let r1) = armParavirtualCall(x0: x0, x1: x1, cpuCount: 1) {
        return [r0, r1, 0, 0]
      }
      return [ParavirtualABI.smcccNotSupported, 0, 0, 0]
    }
    checks.expect(
      arm?.tarwin == true && arm?.stealTime == true && arm?.kick == true
        && arm?.yield == true,
      "an aarch64 guest detects Tarwin through SMCCC identity and PV-time answers")
    let rv = HypervisorPresence.rv { $0 == ParavirtualABI.sbiStealTime }
    checks.expect(
      !rv.tarwin && rv.stealTime && !rv.kick,
      "an rv64 STA probe alone is not Tarwin identity")
    checks.completeSegment(0)
  }
}

private func hypervisorGuestSpinYield(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "guest-spin-yield"
  ) { checks in
    // A kick before the halt decision is counted, not lost at the edge. The
    // first halt consumes it, and only the next decision may block.
    var kick = ParavirtualKick()
    let idle = kick.shouldHalt()
    let first = kick.kick()
    let duplicate = kick.kick()
    let consumed = kick.shouldHalt()
    let blocksAgain = kick.shouldHalt()
    checks.expect(
      idle && first && !duplicate && !consumed && blocksAgain,
      "a paravirtual kick is remembered until its target consumes it")

    // Kernel-handled hint calls stay out of the VMM on every architecture;
    // invalid vCPU operands complete architecturally rather than becoming a
    // foreign hypercall exit.
    checks.expect(
      x64ParavirtualCall(rax: 5, rbx: 0, rcx: 3, cpuCount: 4) == .kick(cpu: 3)
        && x64ParavirtualCall(rax: 11, rbx: 2, rcx: 0, cpuCount: 4) == .yield(cpu: 2)
        && armParavirtualCall(x0: 0xc600_0010, x1: 1, cpuCount: 2) == .kick(cpu: 1)
        && armParavirtualCall(x0: 0xc600_0011, x1: 0, cpuCount: 2) == .yield(cpu: 0)
        && rvParavirtualCall(
          a7: ParavirtualABI.sbiTarwin, a6: 1, a0: 1, a1: 0, a2: 0,
          cpuCount: 2, physicalBits: 41) == .yield(cpu: 1),
      "kick and yield calls decode to their exact vCPU actions")
    checks.expect(
      x64ParavirtualCall(rax: 0x1234, rbx: 0, rcx: 0, cpuCount: 4) == .forward
        && armParavirtualCall(x0: 0x8400_0003, x1: 0, cpuCount: 2) == .forward
        && rvParavirtualCall(
          a7: 0x10, a6: 0, a0: 0, a1: 0, a2: 0, cpuCount: 2, physicalBits: 41) == .forward,
      "non-hint hypercalls remain VMM exits")

    let host = HypervisorPresence.rv { $0 == ParavirtualABI.sbiTarwin }
    checks.expect(
      paravirtualSpinStep(
        spins: 1_000_000, budget: 10, holder: 1, holderPreempted: true, presence: nil) == .spin
        && paravirtualSpinStep(
          spins: 0, budget: 10, holder: 1, holderPreempted: false, presence: host) == .spin
        && paravirtualSpinStep(
          spins: 0, budget: 10, holder: 1, holderPreempted: true, presence: host) == .yield(cpu: 1)
        && paravirtualSpinStep(
          spins: 10, budget: 10, holder: nil, holderPreempted: false, presence: host) == .halt,
      "guest spinning yields only to a preempted holder and halts only after budget")
    checks.completeSegment(0)
  }
}

private func hypervisorGuestPvClock(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "guest-pv-clock"
  ) { checks in
    let record = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    record.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    defer { record.deallocate() }

    checks.expect(
      ParavirtualClock.read(record, barrier: {}) == nil,
      "an unpublished clock record has no valid time")
    guard let first = ParavirtualClock(
      guestTscHz: 2_400_000_000, tscTimestamp: 5, systemTime: 9, stable: true)
    else {
      checks.fail("a representable pvclock frequency is admitted")
      return
    }
    first.publish(to: record, barrier: {})
    checks.expect(
      ParavirtualClock.read(record, barrier: {}) == first,
      "the guest reads exactly the published clock scale and anchor")
    checks.expect(
      first.nanoseconds(atGuestTsc: 5) == 9,
      "the clock anchor reads as exactly its system-time offset")

    guard let second = ParavirtualClock(
      guestTscHz: 3_000_000_000, tscTimestamp: 50, systemTime: 90, stable: false)
    else {
      checks.fail("a second representable pvclock frequency is admitted")
      return
    }
    var sawStableMidUpdate = false
    second.publish(
      to: record,
      barrier: {
        if ParavirtualClock.read(record, barrier: {}) != nil { sawStableMidUpdate = true }
      })
    checks.expect(
      !sawStableMidUpdate && ParavirtualClock.read(record, barrier: {}) == second,
      "a guest never reads a stable clock record mid-update")
    checks.expect(
      ParavirtualClock(guestTscHz: 0, tscTimestamp: 0, systemTime: 0, stable: true) == nil,
      "a zero-frequency paravirtual clock is refused")
    checks.completeSegment(0)
  }
}

private func hypervisorGuestStealTime(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "guest-steal-time"
  ) { checks in
    var account = StealTimeAccount()
    account.scheduled(at: 100)
    account.descheduled(at: 200, runnable: true)
    account.scheduled(at: 260)
    checks.expect(
      account.stolen == 60 && !account.preempted,
      "only runnable time spent off the processor is stolen")
    account.descheduled(at: 300, runnable: false)
    account.becameRunnable(at: 500)
    account.becameRunnable(at: 520)
    account.scheduled(at: 530)
    checks.expect(
      account.stolen == 90,
      "idle time is not stolen and a repeated wake does not restart the wait")

    let record = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    record.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    defer { record.deallocate() }
    for format in [StealTimeFormat.x64, .arm, .sbi] {
      record.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
      checks.expect(
        account.publish(to: record, format: format, barrier: {}),
        "a well-formed steal-time record accepts its publication")
      let read = StealTimeAccount.read(record, format: format, barrier: {})
      checks.expect(
        read?.stolen == 90 && read?.preempted == false,
        "the guest reads the same steal total the host published")
    }

    var resumed = StealTimeAccount()
    resumed.resume(from: 90)
    resumed.descheduled(at: 600, runnable: true)
    resumed.scheduled(at: 650)
    checks.expect(
      resumed.stolen == 140,
      "restored steal time resumes from the guest-visible total rather than reversing")
    record.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    record.storeBytes(of: 1, toByteOffset: 4, as: UInt32.self)
    checks.expect(
      !resumed.publish(to: record, format: .sbi, barrier: {})
        && !resumed.publish(to: record, format: .arm, barrier: {})
        && record.load(fromByteOffset: 8, as: UInt64.self) == 0,
      "guest-corrupted reserved fields disable publication rather than being overwritten")
    checks.completeSegment(0)
  }
}

private func hypervisorTimerOffset(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "timer-offset"
  ) { checks in
    // The guest clock begins at its host origin, scales exactly through the
    // rational ratio and never rounds a comparator deadline early.
    guard let clock = GuestClock(host: 1_000, guest: 5_000, numerator: 2, denominator: 3)
    else {
      checks.fail("a representable guest clock ratio is admitted")
      return
    }
    checks.expect(
      clock.ticks(at: 999) == nil && clock.ticks(at: 1_000) == 5_000
        && clock.ticks(at: 1_150) == 5_100,
      "guest ticks start at the origin and scale exactly")
    checks.expect(
      clock.hostDeadline(for: 4_999) == 1_000
        && clock.hostDeadline(for: 5_001) == 1_002
        && clock.hostDeadline(for: 5_002) == 1_003,
      "host comparator deadlines round up rather than firing early")
    checks.expect(
      GuestClock(host: 0, guest: 0, numerator: 0, denominator: 1) == nil
        && GuestClock(host: 0, guest: 0, numerator: 1, denominator: 0) == nil,
      "zero rates and zero-ratio clock shapes are refused")

    // A virtual timer interrupt is level-triggered: masking withdraws the
    // line without erasing the level, a failed edge transition is retried and
    // no duplicate edge is minted while the level is unchanged.
    var comparator = GuestComparator(compare: 10, enabled: true, masked: false)
    var line = false
    var attempted = false
    checks.expect(
      comparator.update(at: 9) { value in attempted = true; line = value; return true }
        && !attempted,
      "a timer below its compare value raises no edge")
    checks.expect(
      comparator.update(at: 10) { value in line = value; return true } && line,
      "reaching the compare value raises the timer line")
    comparator.masked = true
    checks.expect(
      !comparator.update(at: 10) { _ in false },
      "a failed mask transition is not acknowledged")
    checks.expect(
      comparator.update(at: 10) { value in line = value; return true } && !line,
      "the pending mask transition is retried and withdraws the level")
    checks.completeSegment(0)
  }
}

private func hypervisorTscOffsetScale(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "tsc-offset-scale"
  ) { checks in
    // Both architectural fixed-point forms scale from the host counter, wrap
    // at 64 bits and carry the architectural additive offset separately from
    // the ratio.
    guard var svm = X64TscScaling(hostHz: 1_000_000_000, guestHz: 2_000_000_000, encoding: .svm),
      var vmx = X64TscScaling(hostHz: 1_000_000_000, guestHz: 2_000_000_000, encoding: .vmx)
    else {
      checks.fail("representable SVM and VMX TSC ratios are admitted")
      return
    }
    checks.expect(
      svm.guestTsc(atHost: 100) == 200 && vmx.guestTsc(atHost: 100) == 200,
      "a two-to-one ratio doubles host ticks in both architectural encodings")
    svm.setGuestTsc(1_000, atHost: 100)
    vmx.setGuestTsc(1_000, atHost: 100)
    checks.expect(
      svm.guestTsc(atHost: 101) == 1_002 && vmx.guestTsc(atHost: 101) == 1_002,
      "setting the guest clock chooses the offset at that host instant")
    checks.expect(
      svm.hostDeadline(forGuest: 1_003, now: 101) == 102
        && vmx.hostDeadline(forGuest: 1_003, now: 101) == 102,
      "a fractional guest deadline rounds up to the first host tick not before it")
    checks.expect(
      svm.hostDeadline(forGuest: 1_002, now: 101) == 101
        && vmx.hostDeadline(forGuest: 1_002, now: 101) == 101,
      "an already exact guest deadline needs no extra host tick")

    // Zero frequencies are invalid. SVM additionally rejects ratios outside
    // its MSR's reserved width while VMX's wider multiplier can represent
    // them.
    checks.expect(
      X64TscScaling(hostHz: 0, guestHz: 1, encoding: .svm) == nil
        && X64TscScaling(hostHz: 1, guestHz: 0, encoding: .vmx) == nil,
      "zero host or guest frequency has no TSC scaling ratio")
    let wide = X64TscScaling(hostHz: 1_000_000, guestHz: 512_000_000, encoding: .vmx)
    checks.expect(
      wide != nil && X64TscScaling(hostHz: 1_000_000, guestHz: 512_000_000, encoding: .svm) == nil,
      "SVM reserved ratio bits are enforced without narrowing VMX")
    checks.completeSegment(0)
  }
}

private func hypervisorExitPortIO(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "exit-port-io"
  ) { checks in
    // VMX scalar OUT: the width is the access width, the data is masked out
    // of RAX rather than carrying upper-lane residue, and an immediate port
    // remains architectural metadata rather than a memory access.
    let outQualification: UInt64 = 1 | 64 | (0x3f8 << 16)
    guard let scalarOut = x64PortIOExit(
      qualification: outQualification, rax: 0xffff_ffff_ffff_1234,
      rcx: 0, memoryAddress: 0)
    else {
      checks.fail("a valid VMX scalar OUT decodes")
      return
    }
    checks.expect(
      scalarOut.reason == .portIo && scalarOut.write && scalarOut.width == 2
        && scalarOut.data == 0x1234 && scalarOut.registerIndex == 0,
      "scalar OUT carries the masked store datum without register authority")
    checks.expect(
      scalarOut.portIO?.port == 0x3f8 && scalarOut.portIO?.immediatePort == true
        && scalarOut.portIO?.count == 1 && scalarOut.portIO?.memoryAddress == 0,
      "scalar OUT carries its exact immediate port metadata")

    // VMX repeated INS: the architectural count comes from RCX, input has no
    // store datum, and the linear memory address travels only in the port
    // metadata for the VMM's iteration.
    let insQualification: UInt64 = 3 | 8 | 16 | 32 | (0x60 << 16)
    guard let repeatedIns = x64PortIOExit(
      qualification: insQualification, rax: 0, rcx: 0x1_0000_0003,
      memoryAddress: 0x9000)
    else {
      checks.fail("a valid VMX repeated INS decodes")
      return
    }
    checks.expect(
      !repeatedIns.write && repeatedIns.width == 4 && repeatedIns.data == 0
        && repeatedIns.portIO?.input == true && repeatedIns.portIO?.string == true
        && repeatedIns.portIO?.repeated == true
        && repeatedIns.portIO?.count == 0x1_0000_0003
        && repeatedIns.portIO?.memoryAddress == 0x9000,
      "repeated INS carries its exact count and memory operand")
    checks.expect(
      x64PortIOExit(
        qualification: insQualification | 0x80, rax: 0, rcx: 1, memoryAddress: 0) == nil,
      "reserved qualification bits are not port-I/O evidence")
    checks.expect(
      x64PortIOExit(
        qualification: 16 | 64 | (1 << 16), rax: 0, rcx: 1, memoryAddress: 0) == nil,
      "a string access cannot also be an immediate-port access")
    checks.expect(
      x64PortIOExit(
        qualification: insQualification, rax: 0, rcx: 0, memoryAddress: 0x9000) == nil,
      "a zero repeat count is not an architectural I/O exit")

    // SVM reports the same architectural transaction through EXITINFO1. The
    // one-hot size and address-size forms are validated exactly; malformed
    // shapes quarantine the VMCB rather than becoming partial evidence.
    let svmOut = svmPortIOExit(
      info1: 0x03f8_0000 | (1 << 5) | (1 << 9), rax: 0x1234_5678, rcx: 0,
      memoryAddress: 0)
    checks.expect(
      svmOut?.reason == .portIo && svmOut?.write == true && svmOut?.width == 2
        && svmOut?.data == 0x5678 && svmOut?.portIO?.port == 0x3f8,
      "SVM scalar OUT carries the same masked transaction")
    checks.expect(
      svmPortIOExit(
        info1: (1 << 4) | (1 << 5) | (1 << 9), rax: 0, rcx: 0, memoryAddress: 0) == nil,
      "a two-width SVM I/O encoding is refused")

    // The fixed wire carries port metadata only in the port fields. It does
    // not reuse the target-register word and it rejects metadata attached to
    // another exit reason.
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: exitRecordWordCount)
    words.initialize(repeating: 0xffff)
    defer { words.deallocate() }
    checks.expect(encodeExit(scalarOut, into: words), "a well-formed port exit encodes")
    checks.expect(
      words[0] == 2 && words[1] == 0x3f8 && words[2] == 2 && words[3] == 1
        && words[4] == 0x1234 && words[5] == 0 && words[6] == 0x3f8
        && words[7] == (2 | (1 << 11)) && words[8] == 1 && words[9] == 0
        && words[10] == 0x1234,
      "the port wire carries reason, transaction and port metadata exactly")
    let wrongReason = ExitRecord(
      reason: .mmio, address: 0x3f8, width: 2, write: true, data: 0x1234,
      registerIndex: 0, portIO: scalarOut.portIO)
    checks.expect(
      !encodeExit(wrongReason, into: words),
      "port metadata cannot attach to another exit kind")
    checks.completeSegment(0)
  }
}

private func hypervisorExitException(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "exit-exception"
  ) { checks in
    // The portable decoders deliberately return nil for synchronous traps
    // they cannot classify as one of the §23.3 exits. Those traps stay in
    // the architecture exception path rather than being guessed as MMIO,
    // system-register, wait or hypercall evidence.
    let unknownArm: UInt64 = (0x3f << 26) | (1 << 25)
    checks.expect(
      armSystemExit(
        esr: unknownArm, interruptPending: false,
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "an unclassifiable aarch64 synchronous trap stays in the exception path")
    checks.expect(
      rvSystemExit(
        cause: 22, hstatus: 0x180, pc: 0x2000, stval: 0x73,
        interruptPending: false, fetch: { _ in nil },
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "an unknown rv64 SYSTEM operation stays in the exception path")

    // SVM's public classifier is the production architectural boundary for
    // intercepted x64 exceptions. #DE carries its vector and EXITINFO1 error
    // data, while #PF carries the faulting linear address from EXITINFO2.
    guard case .exit(let divide) = svmExit(
      SVMExitState(code: SVMExitCode.exceptionBase, info1: 0x1234, info2: 0),
      kernelHandles: { _, _ in false })
    else {
      checks.fail("an intercepted SVM #DE is an exception exit")
      return
    }
    checks.expect(
      divide.reason == .exception && divide.address == 0 && divide.data == 0x1234
        && divide.registerIndex == 0,
      "#DE carries its vector and error data without register authority")
    guard case .exit(let pageFault) = svmExit(
      SVMExitState(
        code: SVMExitCode.exceptionBase + 14, info1: 2, info2: 0xdead_0000),
      kernelHandles: { _, _ in false })
    else {
      checks.fail("an intercepted SVM #PF is an exception exit")
      return
    }
    checks.expect(
      pageFault.reason == .exception && pageFault.address == 14
        && pageFault.data == 0xdead_0000 && pageFault.registerIndex == 0,
      "#PF carries the faulting linear address as its exception data")
    guard case .hostEvent = svmExit(
      SVMExitState(code: SVMExitCode.exceptionBase + 18, info1: 0, info2: 0),
      kernelHandles: { _, _ in false })
    else {
      checks.fail("machine check remains a host event")
      return
    }
    guard case .failed = svmExit(
      SVMExitState(code: SVMExitCode.exceptionBase + 32, info1: 0, info2: 0),
      kernelHandles: { _, _ in false })
    else {
      checks.fail("a vector outside the architectural exception range is invalid")
      return
    }

    // The fixed exit wire gives an exception no width, direction, register,
    // port or hypercall metadata. A malformed record that tries to publish a
    // target register is rejected rather than encoded ambiguously.
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: exitRecordWordCount)
    words.initialize(repeating: 0xffff)
    defer { words.deallocate() }
    checks.expect(
      encodeExit(pageFault, into: words),
      "a well-formed exception exit encodes")
    checks.expect(
      words[0] == 6 && words[1] == 14 && words[2] == 0 && words[3] == 0
        && words[4] == 0xdead_0000 && words[5] == 0 && words[6] == 0 && words[11] == 0,
      "the exception wire carries only reason, vector and exception data")
    let bad = ExitRecord(
      reason: .exception, address: 14, width: 0, write: false, data: 0,
      registerIndex: 9)
    checks.expect(
      !encodeExit(bad, into: words),
      "an exception cannot publish a target register")
    checks.completeSegment(0)
  }
}

private func hypervisorExitDebug(_ context: inout CaseContext) {
  measuredBehavior(
    &context, rowKind: "hypervisor-behavior", health: "tarwin-hypervisor-health",
    behavior: "exit-debug"
  ) { checks in
    // On SVM only #DB and #BP are debug exits. Other intercepted vectors are
    // ordinary exceptions and #MC never becomes VMM debug evidence.
    for vector: UInt64 in [1, 3] {
      guard case .exit(let debug) = svmExit(
        SVMExitState(code: SVMExitCode.exceptionBase + vector, info1: 0, info2: 0),
        kernelHandles: { _, _ in false })
      else {
        checks.fail("an intercepted SVM debug vector reaches the VMM")
        return
      }
      checks.expect(
        debug.reason == .debug && debug.address == vector && debug.data == 0
          && debug.registerIndex == 0,
        "a debug exit carries its vector without exception data or register authority")
    }
    guard case .exit(let breakpoint) = svmExit(
      SVMExitState(code: SVMExitCode.exceptionBase + 2, info1: 0, info2: 0),
      kernelHandles: { _, _ in false })
    else {
      checks.fail("vector two remains an exception interception")
      return
    }
    checks.expect(
      breakpoint.reason == .exception,
      "vector two is not reclassified as a debug exit")

    // AArch64's BRK/debug exception class is not a system-register, WFI or
    // hypercall decode; the production architecture run loop owns its debug
    // classification rather than this decoder guessing one.
    let armDebug: UInt64 = (0x3c << 26) | (1 << 25)
    checks.expect(
      armSystemExit(
        esr: armDebug, interruptPending: false,
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil,
      "the aarch64 debug exception class stays out of system-exit decode")

    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: exitRecordWordCount)
    words.initialize(repeating: 0xffff)
    defer { words.deallocate() }
    let record = ExitRecord(
      reason: .debug, address: 3, width: 0, write: false, data: 0, registerIndex: 0)
    checks.expect(encodeExit(record, into: words), "a well-formed debug exit encodes")
    checks.expect(
      words[0] == 7 && words[1] == 3 && words[2] == 0 && words[3] == 0
        && words[4] == 0 && words[5] == 0 && words[6] == 0 && words[11] == 0,
      "the debug wire carries only its reason and vector")
    let bad = ExitRecord(
      reason: .debug, address: 1, width: 0, write: false, data: 0, registerIndex: 4)
    checks.expect(
      !encodeExit(bad, into: words),
      "a debug exit cannot publish a target register")
    checks.completeSegment(0)
  }
}

/// Exit-decoding, register-access, interrupt-routing and translation
/// revocation cases, registered beside the lifecycle cases of Hypervisor.swift.
func hypervisorExitCases() -> [GuestCase] {
  [
    GuestCase("hv.register-sets", hypervisorRegisterSets),
    GuestCase("hv.interrupt-routing", hypervisorInterruptRouting),
    GuestCase("hv.timer-offset", hypervisorTimerOffset),
    GuestCase("hv.guest.detect", hypervisorGuestDetect),
    GuestCase("hv.guest.pv-clock", hypervisorGuestPvClock),
    GuestCase("hv.guest.steal-time", hypervisorGuestStealTime),
    GuestCase("hv.guest.spin-yield", hypervisorGuestSpinYield),
    GuestCase("hv.remote-shootdown", hypervisorRemoteShootdown),
    GuestCase("hv.exit.mmio", hypervisorExitMMIO),
    GuestCase("hv.exit.hypercall", hypervisorExitHypercall),
    GuestCase("hv.exit.system-register", hypervisorExitSystemRegister),
    GuestCase("hv.exit.wait", hypervisorExitWait),
    GuestCase("hv.exit.port-io", hypervisorExitPortIO),
    GuestCase("hv.tsc-offset-scale", hypervisorTscOffsetScale),
    GuestCase("hv.exit.exception", hypervisorExitException),
    GuestCase("hv.exit.debug", hypervisorExitDebug),
    GuestCase("hv.exit.shutdown-reset", hypervisorExitShutdownReset),
  ]
}

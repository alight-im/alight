import DocKit

@DocPage(title: "Kernel entry admission", path: "tarwin/boot/kernel-entry")
enum KernelEntryAdmissionDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Section 6.6 defines what the machine must look like at the kernel's
    first instruction, but a state inspected later is not entry evidence:
    the kernel itself may have changed every register by then. The boot
    package therefore treats the entry state as one composition artifact
    sampled atomically at the entry instruction, validated architecturally
    and bound to the independently admitted handoff before any later phase
    may depend on it.
    """#)

    DocText("Atomic sampling at the entry instruction").docHeading(1).tocID("sampling")
    DocText(#"""
    Architecture entry code samples `AArch64KernelEntryEvidence`,
    `X64KernelEntryEvidence` or `RV64KernelEntryEvidence` at the entry
    instruction itself. Cached or later reads are not entry evidence,
    because the handoff instant cannot be sampled again: success is
    exact-once, while validation failure and wrong-handoff substitution
    consume no authority. The artifact remains evidence only after entry
    code has consumed the architectural handoff, it grants no register,
    page-table, cache or CPU authority to later composition phases.
    """#)

    DocText("Architectural validation").docHeading(1).tocID("validation")
    DocText(#"""
    The checked validators `checkAArch64KernelEntryState`,
    `checkX64KernelEntryState` and `checkRV64KernelEntryState` preserve the
    exact control-register or mapping refusal rather than collapsing every
    wrong entry into bad boot. On aarch64 the evidence is EL2, the EL2
    stage-1 MMU off, IRQ and FIQ masked, `x0` equal to the aligned boot
    information block address, and explicit cache-maintenance completion
    evidence for every caller-established loaded-image extent, because
    cache cleaning is operational rather than later-observable state. On
    rv64 the hart identity carried in `a0` is part of the artifact and the
    composition compares it with the inventory's boot processor. x64
    validation does not reject CR4 bit 12: architecturally that bit is
    FSGSBASE rather than SMAP, and neither feature state belongs to the
    firmware-to-kernel entry contract because kernel entry code owns later
    feature enabling. AArch64 and x64 carry no architectural boot-processor
    hardware identity in their entry registers, so their artifacts bind the
    handoff address and family but no invented CPU identity.
    """#)

    DocText("Composition binding").docHeading(1).tocID("binding")
    DocText(#"""
    Composition admission binds the sample's boot-information-block address
    to the physical block address independently admitted with the handoff,
    so the entry artifact can never describe a different machine than the
    memory map and boot set the composition owns. Heap establishment
    requires the artifact after all ordinary ordering checks, so missing
    phases retain their more exact refusal evidence, and compares it with
    the published processor family. The boot processor is published as the
    boot CPU only because architectural entry code enables its mandatory
    security features before the first kernel call; this artifact is the
    evidence that such an entry happened at all.
    """#)
  }
}

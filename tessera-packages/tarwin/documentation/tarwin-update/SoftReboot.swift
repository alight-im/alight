import DocKit

/// Conceptual architecture of Tarwin soft reboot, the reserved trampoline
/// and the entry trust boundary for specification section 29.3.
@DocPage(title: "Tarwin soft reboot and trampoline", path: "tarwin/update/soft-reboot")
enum SoftRebootGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Soft reboot replaces the running kernel without firmware re-entering `tarboot`. It is therefore a measured kernel-to-kernel handoff, not a faster form of process restart. The old kernel authenticates exactly the boot set and kernel image that a firmware boot would admit, measures that boot set into PCR 12, consumes one try of the armed slot, stops the machine in the specification's order, installs the next kernel at fresh physical and virtual bases, writes a boot information block equivalent to `tarboot`'s and jumps through a reserved trampoline.
        """#)

        DocText("Ordering").docHeading(1).tocID("ordering")

        DocText(#"""
        Eligibility and the armed target slot are checked before applications are told to terminate. Applications receive the lifecycle termination event and its deadline. The new boot set is loaded into reserved memory and authenticated in that exact copy: archive signature, anti-rollback floor, slot, system root, kernel digest and train window. The kernel image is admitted as `tarboot` admits one, including ELF profile, architecture, CPU requirements, train note, expiry and signature class. Only then is PCR 12 extended; software that cannot boot is never measured as software about to run.
        """#)

        DocText(#"""
        After measurement the sequence consumes one slot try, quiesces devices through the DeviceKit restart transition, stops user execution by freezing the root job, masks interrupts and parks secondary processors. Devices stop before processes because the DeviceKit manager itself is a process; secondary parking is late enough that user code cannot remain in motion on another CPU. If step 3 fails before the jump, the sequence unwinds in reverse: processors, interrupt state, processes, devices and reserved memory. If process or device execution cannot be restored, an orderly firmware shutdown is impossible and the outcome is machine reset rather than a pretend clean reboot.
        """#)

        DocText("Reserved memory and handoff").docHeading(1).tocID("handoff")

        DocText(#"""
        One contiguous reserved range is laid out without allocation: trampoline page, boot-information block and memory map, translation tables where needed, boot set, then the space into which the next kernel is placed. The next memory map is derived from the old map in one ordered pass. The old kernel's boot information, boot set and image become usable memory; the new block and map are boot information, the new boot set is boot-set memory and the placed kernel is reserved. Adjacent usable entries merge, so repeated soft reboots do not leak the old image's pages.
        """#)

        DocText(#"""
        The handoff carries fresh entropy, the new slot, kernel bases and options from the new boot set rather than inherited debug or kernel-option authority from the old one. The panic record is clear and the soft-reboot security bit is set. The block must pass the same structural validation as a `tarboot` handoff before the jump.
        """#)

        DocText("Trampoline").docHeading(1).tocID("trampoline")

        DocText(#"""
        The reserved trampoline is position-independent, stackless assembly copied into its own page. It cannot remain in the old kernel image because those pages are released to the next kernel. aarch64 masks DAIF, cleans the handoff and image bytes to the point of coherency, clears PAN, user branch-target enforcement, enhanced privileged-access-never, memory-tag-check controls and the old PAC key bank, disables stage-one translation and caching, writes Tarwin's exact EL2&0 host regime and baseline vector trap controls, invalidates instruction and translation state and enters with `x0` naming the block. x64 masks interrupts, closes the supervisor user-copy aperture, disables CET, FRED event delivery, linear-address-space separation, supervisor and user protection keys, SMEP, SMAP, UMIP, VMX, SMX, SVM, kernel write enforcement, PCIDE and global translations, reverses five-level paging through a self-contained compatibility-mode transition when the replaced kernel left LA57 active, switches to a freshly written four-level identity root and enters with `rdi` naming the block. rv64 disables supervisor interrupts, closes supervisor access to user memory, disables user pointer masking and control-flow enforcement, writes the exact hypervisor baseline of `hstatus` VSXL = 2 with every trap, access, endianness and prior-virtualisation control clear, invalidates guest virtual and second-stage translation and turns it off, clears hypervisor delegation, interrupt, counter, environment, time-delta and trap-vector controls, enters bare translation and enters with the hart identifier in `a0` and the block in `a1`.
        """#)

        DocText(#"""
        Control-flow integrity is part of the neutrality of that jump. The old kernel's GCS, Zicfiss or CET state must not remain active while the entered shim makes its first calls: those calls would push return state into shadow-stack memory owned by the kernel being replaced. The trampoline therefore clears aarch64 GCSCR/GCSCRE0 when FEAT_GCS is implemented, clears rv64 `senvcfg.LPE` and `senvcfg.SSE`, and clears x64 CR4.CET. BTI or landing pads remain in force only for the branch into the trampoline's own padded entry; the entered kernel enables and proves its own control-flow state as section 6.7 requires. `SoftRebootTrampolineEntryControl` is the shared allocation-free predicate by which entered code tests exactly that neutral state rather than repeating architecture-specific masks.

        The rest of section 6.7's ownership boundary follows the same rule. aarch64 clears PSTATE.PAN, BT0, EPAN, the MTE checking/access controls and every PAC key register, then writes exact host state rather than merely clearing unknown residue: HCR_EL2 is E2H/RW/TGE with no optional virtualisation or routing controls, while CPTR_EL2 and CPACR_EL1 admit exactly ordinary floating-point/vector access with FPEN 0b11 and keep SVE, SME and other vector traps closed. x64 closes RFLAGS.AC before dropping SMAP, clears SMEP, SMAP, UMIP, FRED and both protection-key enables with CET, clears CR0.WP after CET because CET architecturally requires WP, clears EFER.SVME and CR4.VMXE/SMXE, uses an upper-half pre-jump helper to clear LASS before the first low-half trampoline fetch, and treats LA57 as mode residue rather than an ordinary control bit: the copied page, installed through a writable linear mapping distinct from the low physical address it executes at, far-branches through its own flat compatibility descriptor, disables paging, clears LA57, installs the four-level root, re-enters long mode and only then branches to the kernel. The trampoline and root pages are below 4 GiB because compatibility-mode control and far-pointer writes carry 32 bits; VMX/SMX operation itself must already have been ended by hypervisor quiesce because the memory-free trampoline cannot perform that stateful teardown or soundly execute VMXOFF. rv64 clears `sstatus.SUM`, writes the architecturally always valid disabled value to the WARL `senvcfg.PMM` field, and rewrites the H-extension controls to their exact no-machine baseline because the mandatory hypervisor extension has no VMXON-like enable: `hstatus` carries only the 64-bit virtual-supervisor encoding, `hgatp` is off after all guest virtual and second-stage translation is fenced, and delegation, interrupt, counter, environment, time-delta and trap-vector residue is zero. These controls do not corrupt the first call the way an inherited shadow stack can, but they are still the replaced kernel's access, host or address-interpretation policy. Leaving them enabled would mean the entered kernel begins under security state it did not install and cannot distinguish from a correct bring-up already performed. Clearing or writing exact baselines makes the soft-reboot handoff equivalent to the architectural entry contract, after which each CPU enables and proves the controls in the architecture's required order.

        Integer registers follow the same information boundary. Every non-argument register that can be cleared is zero before the final branch. The architectural arguments survive, as does only the register indispensable to that branch: x16 on aarch64, `rax` on x64 and t2 on rv64. `SoftRebootTrampolineEntryControl.integerRegisterResidueNeutral` is the entered-side predicate for the zeroed residue. The reference probe enters the trampoline through a no-memory wrapper whose nonzero inputs and poisoned temporaries prove there is residue to clear, then records the result before using ordinary temporaries; on aarch64 and rv64 the branch residue itself becomes the evidence base, while x64's rip-relative stores need no scratch register, so the act of measurement does not destroy the register being measured.
        """#)

        DocText(#"""
        The x64 identity root covers the 48-bit identity half of four-level paging. It uses one PDPT page per 512 GiB and either 1 GiB leaves or one page directory per GiB. A limit above 2^48 is refused rather than silently aliased into low memory. Tables, pages and leaves are written completely before CR3 changes.
        """#)

        DocText("Arrival authentication").docHeading(1).tocID("arrival")

        DocText(#"""
        Memory is the only thing carried across the jump, so the entered kernel cannot trust it merely because the old kernel once authenticated it. `acceptSoftReboot` validates the boot-information block with the normal handoff rules and the entered kernel's own 52-train window, requires the soft-reboot bit, binds the resident boot set to the final PCR 12 event and replays the event log against the TPM's live register. The kernel image at the entered physical address must then match the boot set's kernel member; for a relocated image, every executable segment is compared while writable relocated data is not mistaken for corruption.
        """#)

        DocText(#"""
        Only the leading unwritten image bytes may be compared after the kernel begins executing, because legitimate writable data changes immediately. A zero-length comparison is refused: accepting it would make the image check vacuous. This arrival validation is allocation-free so both a hosted kernel and a freestanding reference-ISA kernel can run it before trusting the handoff.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests prove ordering, rollback and byte-level handoff construction. The hosted machine proves machine-wide parking, interrupt masking, jump and arrival composition. The QEMU probe executes the copied trampolines on aarch64, x64 and rv64, including kernel admission, placement, measurement replay, slot-try consumption and secondary-processor holding. At entry it records and validates the trampoline's control-flow and integer-register neutrality through the shared predicates: aarch64 PAN, TCO, BT0, EPAN and the MTE controls, exact HCR_EL2/CPTR_EL2/CPACR_EL1 host state, all ten PAC-key words and both GCS controls where the features exist; x64 CR4 CET/FRED/LASS/PKS/PKE/SMEP/SMAP/UMIP/VMXE/SMXE/PCIDE/PGE with EFER.SVME, CR0.WP and RFLAGS.AC; `senvcfg` PMM/LPE/SSE, `sstatus.SUM` and the eleven exact rv64 hypervisor-control words; and every clearable non-argument integer register on all three architectures. The old kernel first enables every supported x64 protection and control-flow control it can arm in low-half execution, opens x64 AC immediately before the jump and enables VMX or SVM state without entering virtual-machine operation where the machine permits it; it poisons aarch64 host routing and vector baselines, installs nonzero aarch64 key material and opens rv64 SUM with the sixteen-bit PMM encoding requested while poisoning all eleven rv64 hypervisor controls, so entry is proving those clears or exact rewrites rather than observing a machine that never had the state. LA57 is entered in the old kernel where the machine implements it so the reverse transition is exercised rather than assumed, LASS follows the upper-half helper because arming it there would fault the probe itself, while an unimplemented WARL PMM field correctly reads back as disabled. Those are strong mechanism evidence but not yet production evidence with real devices, real services, hardware TPMs and the three-second services-running budget on reference hardware.
        """#)
    }
}

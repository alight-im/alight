import DocKit

/// DocKit conversion of `BO-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-068 — The raw payload exists for rv64 (tarboot/soc/rv64), entered by the chain's SBI firmware…", path: "tarwin/decisions/bo/bo-068-the-raw-payload-exists-for-rv64-tarboot-soc-44db3c2d")
enum DecisionBO068TheRawPayloadExistsForRv6444DB3C2D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The raw payload exists for rv64 (`tarboot/soc/rv64`), entered by the chain's SBI firmware in HS-mode with a0 = hart ID and a1 = device tree, behind the RISC-V boot image header. The boot sequence is one file for every architecture (`soc/Boot.swift`); an architecture supplies processor admission, the hold on the other processors, the restart and the kernel entry. The section 5.1 evidence of a hart is its `/cpus` node (`treeRV64ProcessorEvidence`, `tarwin-boot`): the names in `riscv,isa-extensions`, with `b` and `sha` standing for the extensions they are defined as; Sv39 and Svbare follow from an `mmu-type` of Sv39 or wider; a hart without `riscv,isa-extensions`, disabled, or described twice gives no evidence. The SBI version comes from the base extension and `vlenb` is read on the hart itself: each other hart is started through SBI HSM at a probe that reads it and stops again, and a hart whose `vlenb` differs from the boot hart's is refused. HS-mode is established by reading `hstatus`, which traps anywhere else. A refused boot set restarts through SBI system reset (cold reboot). The console is PL011 or a 16550 with byte-wide registers (`ns16550a`, `reg-shift` 0, `reg-io-width` 1) at the tree's root. On QEMU the harness (`soc/qemu`, `TARBOOT_ARCH=rv64`) runs `virt` with AIA and the RISC-V IOMMU and `-cpu max` with Svade; `soc_chain.py` moves the 16550 to the root and adds the name `ss1p13` to each hart, which QEMU 10.1 never emits. `boot.sh` and `slots.sh` pass there.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.2 gives SoC chains a raw payload and 6.6 the rv64 entry state, but a supervisor cannot ask a RISC-V hart what it implements: there is no identification register below machine mode, and SBI 2.0 probes only SBI extensions. The device tree is the one description the chain hands over, and its extension names are the ratified binding. `vlenb` and the hypervisor CSRs are the exceptions that can be observed, so they are, and a mixed vector length would break the kernel's single context layout. Naming `ss1p13` in the harness is a declaration, not an observation: QEMU's `max` hart implements the 1.13 privileged architecture, but neither its tree nor any supervisor-visible register says so, and dropping the requirement from tarboot instead would weaken section 5.1 on real machines. Sharing the sequence keeps both payloads on the same verified path instead of two copies drifting apart.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1755, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

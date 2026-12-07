import DocKit

/// DocKit conversion of `BO-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-055 — The raw tarboot payload for aarch64 SoC chains (tarboot/soc) is one flat…", path: "tarwin/decisions/bo/bo-055-the-raw-tarboot-payload-for-aarch64-soc-chains-19537e1b")
enum DecisionBO055TheRawTarbootPayloadForAarch6419537E1B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The raw `tarboot` payload for aarch64 SoC chains (`tarboot/soc`) is one flat position-independent image carrying the arm64 boot image header. The chain loads it at any 4 KiB-aligned address and enters its first byte at EL2 with the MMU off and `x0` holding the device tree address; the image size in the header covers its zeroed working memory and stack, which the chain must leave free. The payload keeps no heap: all working memory is a fixed arena inside the image. It admits each secondary CPU by starting it with PSCI CPU_ON at a stackless probe that records the CPU's identification registers and powers itself off with CPU_OFF, then proves every secondary off through AFFINITY_INFO. The only boot driver it requires in the boot set is the one for the storage kind the chain declared (`drivers/nvme` or `drivers/ufs`); it accepts no boot configuration flag or kernel option that the kernel image does not grant, and at present none is granted. Entropy for section 7.6 and the TBIB seed is TPM2_GetRandom. The diagnostic console is the PL011 named at the root of the device tree, when there is one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 requires a SoC chain to load `tarboot` as a signed payload and supply a device tree but defines no payload format. The arm64 boot image header is what existing SoC chains and QEMU already load and enter in exactly this state, so no chain needs a Tarwin-specific loader. An image-internal arena makes memory use independent of a memory map that has not been validated yet. Section 5.1 requires every CPU to meet the baseline and section 6.6 requires the others held by PSCI; a CPU can only be inspected by running on it, so each is started once and returned to the off state before the hold is proven.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1742, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

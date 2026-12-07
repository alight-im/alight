import DocKit

/// DocKit conversion of `BO-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-078 — On a SoC boot chain the recovery key combination of section 6.2 rule 3 is the chain's…", path: "tarwin/decisions/bo/bo-078-on-a-soc-boot-chain-the-recovery-key-62bf82b9")
enum DecisionBO078OnASocBootChainThe62BF82B9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On a SoC boot chain the recovery key combination of section 6.2 rule 3 is the chain's declaration `tarwin,recovery-key` in `/chosen` (a flag, like the other declarations of BO-053; repeated or carrying a value, the chain is refused). The raw payload passes it to slot selection as the UEFI application passes Ctrl-R: recovery boots, the slot object is neither read for the choice nor written, no try is spent, and no `TARWIN-B0003` fallback is reported. Which keys, and for how long, is the device's chain's business.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The raw payload has a serial console and a TPM window and nothing else: keys on a SoC board are GPIO lines, a PMIC or an embedded controller, different on every device and described only by the tree the chain hands over, and reading them takes a driver per device that the stage before `tarboot` already has (it is how such chains select their own download and recovery modes). BO-053 already makes the chain the source of what the payload cannot observe. The payload passed a constant "not requested", so on these devices only the failed-boot counter and the stored request reached recovery. The declaration is trusted as far as the chain is: a chain that lies about it can only boot the signed recovery set.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1765, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `BO-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-076 — Section 5.1's rv64 row \"Zicfiss and Zicfilp in supervisor mode\" is two facts for each…", path: "tarwin/decisions/bo/bo-076-section-5-1-s-rv64-row-zicfiss-and-13d5e6af")
enum DecisionBO076Section51SRv64Row13D5E6AF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 5.1's rv64 row "Zicfiss and Zicfilp in supervisor mode" is two facts for each hart, and tarboot admits a hart only with both: the hart implements the extension (the discovery snapshot, as before), and supervisor mode can have it. The second is `RV64SupervisorIntegrityEvidence` (`tarboot/Sources/Tarboot/RV64ProcessorAdmission.swift`), one of three states for each feature. *In force*: the hart enforces it now, observed on the hart: for landing pads an indirect jump through a register that is neither a link register nor x7, to an instruction that is not a landing pad, ends in the software-check exception (cause 18, stval 2); for shadow stacks senvcfg.SSE keeps a one, which it does only under menvcfg.SSE. *Grantable*: it is off, the hart's firmware has the SBI firmware-features extension (base `probe_extension`), `get` of the feature (LANDING_PAD or SHADOW_STACK) succeeds with zero, and `set(feature, 0, no flags)`, which changes nothing, succeeds, so the feature is not locked off. *Unavailable*: anything else, including firmware that reports a feature on which the hart does not enforce. `tarboot_supervisor_integrity` (`tarboot/soc/rv64/Integrity.S`, one routine for the raw payload and the UEFI application) records the observations and the raw SBI answers in nine words and `rv64SupervisorIntegrityEvidence` reduces them; the boot hart runs it itself and every other hart runs it in the probe it is already started for through SBI HSM (BO-068, BO-071), since menvcfg and the firmware-features state are per hart. tarboot switches nothing on: enabling is each hart's first act in the kernel (section 6.7, AR-057), which accepts the same two cases. SBI 2.0 stays the required version; the firmware-features extension is required only of firmware that enters the supervisor with a feature off. On QEMU the rv64 runs name SBI firmware with both features (`TARBOOT_SBI`, OpenSBI 1.7 or later); under the OpenSBI QEMU 10.1 ships tarboot refuses the machine with TARWIN-B0004.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        menvcfg.LPE and menvcfg.SSE belong to machine mode and SBI 2.0 has no call for them (AR-057), so a hart with both extensions under firmware that neither enables them nor offers the firmware-features extension can never run the kernel with control-flow integrity: the composed rv64 kernel entered through tarboot took an illegal instruction on its first shadow-stack store, on a machine tarboot had admitted. Section 5.1 names the mode, so the machine is to be refused at admission with the code for unmet hardware requirements, not to fail in the kernel. Accepting a hart the chain already configured is for firmware that predates SBI 3.0 but sets menvcfg itself; shadow stacks in force do not disturb tarboot, but tarboot's own code carries no landing pads yet, so a chain that enters it with pads enforced stops in tarboot's trap vector before admission, which is open work in the audit; asking `set` for the value the feature already has is the only way SBI offers to tell an unlocked feature from one locked off, and it has no effect. Observation, not the firmware's `get`, decides "in force", for the reason AR-057 gives: the kernel will refuse a hart on what it observes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1763, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

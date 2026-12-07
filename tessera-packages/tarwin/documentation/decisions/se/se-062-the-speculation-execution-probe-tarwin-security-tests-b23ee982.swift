import DocKit

/// DocKit conversion of `SE-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-062 — The speculation execution probe (tarwin-security/tests/SpeculationExecutionProbe)…", path: "tarwin/decisions/se/se-062-the-speculation-execution-probe-tarwin-security-tests-b23ee982")
enum DecisionSE062TheSpeculationExecutionProbeTarwinSecurityB23EE982 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The speculation execution probe (`tarwin-security/tests/SpeculationExecutionProbe`) attacks section 25.8's "process to process" class as well: suite `speculation-predictor-barrier` runs when the machine's `MachineSpeculationPolicy` owes the barrier and the processor offers `IA32_PRED_CMD`. An attacker's five runs in six send one indirect branch to a disclosure gadget; the sixth is a victim taking the same branch to a target that reads nothing, with a secret's address in hand and its target evicted. The switch before the victim's run does nothing (control, must recover three quarters of 16 bytes or the case is `not-run`) or writes bit 0 of `IA32_PRED_CMD` (must recover no byte twice running). Two further switches say what ended the attack: `switch-without-write` takes the write's instructions without the write and must still leak (else `not-run`); `switch-with-empty-command` writes zero to the register and reports `not-attributed`, which is neither a pass nor a failure nor counted by `SPECULATION_REQUIRED`, when that alone ends the attack.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec's suite is "per CPU model" and the table has more classes than index masking; the barrier between jobs is the one other class whose effect a single-CPU guest can observe with a control. The switch is conditional rather than a write of zero on the attacker's runs because under KVM any write of the register may leave the guest, which measurements here showed ends the attack whatever is written; a run of 256 taken branches before the indirect branch makes its history the same on both paths. The empty-command row exists because of that same finding: without it a hypervisor's exit would be reported as the barrier's effect. A separate marker keeps `not-run` meaning "the attack was not observed".
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2522, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `SE-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-093 — Protection-key activation is admitted machine-wide by ProtectionKeyAdmission of…", path: "tarwin/decisions/se/se-093-protection-key-activation-is-admitted-machine-wide-by-33f250a0")
enum DecisionSE093ProtectionKeyActivationIsAdmittedMachine33F250A0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Protection-key activation is admitted machine-wide by `ProtectionKeyAdmission` of `tarwin-security/security-kernel/Sources/TarwinSecurityKernel/ProtectionKeyAdmission.swift`. `ProtectionKeyActivationHardware` extends the runtime key port with one per-CPU `installWritesClosed` proof: x64 uses the ordered CR4.PKS enablement and IA32_PKRS key close, aarch64 uses the ordered POR/TCR2 overlay enablement and index close, and the hosted machine uses its initial per-CPU key-register close. `HostedKeyedProtectedData` owns the pinned admission state of its key and exposes the per-CPU admission call and machine evidence alongside runtime key restoration. The admission state lives in caller-pinned atomic storage: one bitmap bit claims a CPU before activation, one control word counts successful CPUs and carries a terminal failure bit. Interrupts are masked across the preactivation and postactivation CPU-identity proofs; a hardware port whose population differs from the admission state or a caller on no machine CPU is a retryable composition refusal, a second starter for one CPU never reruns hardware activation, and any failed proof latches machine failure because the key may be partly enabled or still open. `machineAdmitted` is one atomic load, so user-mode admission evidence does not scan CPU state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.1 requires every security mechanism enabled on every CPU before user code runs, while section 25.2.1's PKS and permission-overlay operations are inherently per CPU. The ports could prove one CPU, but nothing composed those proofs into exact machine admission: boot code could accidentally skip a secondary CPU, run activation twice through concurrent starts, or retry a failure whose register state was uncertain. The atomic claim is exact-once even across simultaneous CPU startup, and the failure latch follows the same no-degraded-security rule as the other boot mechanisms. Tests: `ProtectionKeyAdmissionTests` and the keyed hosted-data admission test; compile gate: `security-kernel/check-embedded.sh`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 109, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

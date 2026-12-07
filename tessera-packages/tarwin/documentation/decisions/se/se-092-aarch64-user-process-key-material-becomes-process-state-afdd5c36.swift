import DocKit

/// DocKit conversion of `SE-092` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-092 — AArch64 user-process key material becomes process state only as one nonzero ten-word…", path: "tarwin/decisions/se/se-092-aarch64-user-process-key-material-becomes-process-state-afdd5c36")
enum DecisionSE092Aarch64UserProcessKeyMaterialBecomesAFDD5C36 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AArch64 user-process key material becomes process state only as one nonzero ten-word bank, and its first-entry use is the canonical `ArmProcessKeys.bindUserFrame` operation of `tarwin-security/random/Sources/TarwinProcessKeys/ArmProcessKeys.swift`. Generation writes the five pairs into the caller-pinned bank and proves at least one word nonzero before `issueArmKeys` may claim the child; an all-zero result is refusal evidence rather than an unusable issued process. Binding repeats the bank's exact ownership, pinned root, runnable-thread, dispatch-gate and live-generation proofs and invokes the architecture's frame binding primitive with the whole bank, so the frame receives only the pinned kernel address at `ArmTrapLayout.userPACKeyBank` and never key material. A wrong owner or root, invalid frame geometry, retired bank or missing generation writes nothing; missing or changed restore evidence retires the bank under the existing exact-once freshness rule.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 25.2 makes pointer authentication part of user-mode control-flow integrity, while section 7.6 separates process keys from the kernel's keys. The architecture's entry mechanism can consume a frame-bound bank reference, but without this composition every loader or scheduler would re-decide which thread and machine epoch may bind it, or could claim a process whose generated all-zero bank the architecture later refuses as missing. Keeping the authority check in the process-key owner preserves one secret-bank lifecycle and one failure behavior for import signing, thread installation and first user entry. Tests: `ProcessKeyTests.testUserFrameBindingPublishesOnlyTheLiveBankAddress`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 102, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

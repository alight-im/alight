import DocKit

/// DocKit conversion of `BO-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-062 — A boot set refused after selection ends that attempt and the machine restarts so selection runs again.", path: "tarwin/decisions/bo/bo-062-a-boot-set-refused-after-selection-ends-that-7636e4e8")
enum DecisionBO062ABootSetRefusedAfterSelection7636E4E8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A boot set refused after selection ends that attempt and the machine restarts so selection runs again. Refused means: the selected slot has no readable set, the archive signature or a member is invalid, the set is below the anti-rollback counter or signed for another slot, or an image or the kernel geometry is inadmissible. `chargeRefusedBootSet` (tarwin-boot) charges the slot first: an unconfirmed slot already spent its try at selection (BO-022) and nothing more is written; a confirmed slot, which selection never charges, loses its success flag and is left with two tries, the state of a new slot after one failed attempt, proven by readback. tarboot then restarts the machine (PSCI `SYSTEM_RESET` in the raw payload, a cold `ResetSystem` in the UEFI application). When the refused selection was recovery, or the charge cannot be proven, tarboot stops instead. Machine faults (TPM, memory, missing platform declarations) stop without charging any slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.5 says a slot at zero tries is abandoned and the other is booted, and TARWIN-B0003 says tarboot falls back, but neither says what happens between a refusal and the next selection. The payload stopped for good on a refusal, so a damaged update needed a person to power-cycle the device three times before the good slot ran; and because a confirmed slot's tries are never spent, a confirmed slot whose set stopped verifying (storage damage, a revoked signer, a raised counter) was selected on every boot forever and neither the other slot nor recovery was reachable. Restarting keeps one selection per boot, so measurements and the handoff never mix two sets. Two remaining tries gives a formerly confirmed slot exactly the three attempts a new one gets, and a transient fault is forgiven by the next successful boot's confirmation. Every restart is paid for by a strictly smaller protected state (a try or a success flag), so the sequence ends: at most three boots per slot, then recovery, then a stop. `tarboot/soc/qemu/slots.sh` runs these sequences on QEMU.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1749, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

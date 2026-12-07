import DocKit

/// DocKit conversion of `BO-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-036 — A persistent recovery request is byte 10 of the revision-1 protected slot object: zero…", path: "tarwin/decisions/bo/bo-036-a-persistent-recovery-request-is-byte-10-of-ebe037b2")
enum DecisionBO036APersistentRecoveryRequestIsByteEBE037B2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A persistent recovery request is byte 10 of the revision-1 protected slot object: zero means no request, one requests recovery, and every other value invalidates the whole object. The request is one-shot. tarboot clears it in the same atomic protected object and proves the exact fresh readback before selecting recovery; a lost acknowledgement is complete only when that exact readback exists. Consuming it never changes either slot's tries or success evidence. The transient Ctrl-R request is independent, does not mutate protected state, and still selects recovery even when protected slot state is malformed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.2 requires a recovery request but does not define its storage or power-loss semantics. Keeping the bit in the already authenticated, atomic protected object prevents an ordinary unprotected firmware variable from redirecting boot. One-shot consumption avoids a permanent recovery loop while exact readback preserves the same uncertain-write discipline as attempt and update transitions; key input remains fail-safe because a person at the keyboard can select recovery even when slot state cannot be decoded.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 287, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

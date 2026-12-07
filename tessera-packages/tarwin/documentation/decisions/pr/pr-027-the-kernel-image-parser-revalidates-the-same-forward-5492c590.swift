import DocKit

/// DocKit conversion of `PR-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-027 — The kernel image parser revalidates the same forward-edge landing-pad bytes at the ELF…", path: "tarwin/decisions/pr/pr-027-the-kernel-image-parser-revalidates-the-same-forward-5492c590")
enum DecisionPR027TheKernelImageParserRevalidatesThe5492C590 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel image parser revalidates the same forward-edge landing-pad bytes at the ELF entry while validating the signed canonical container, rather than treating that invariant as compile-service-private. This check runs before manifest facts are trusted or any verification/pinning composition is invoked; it does not replace compiler/backend proofs for instructions past the entry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 makes attachment depend on a signed probe compiled under kernel hardening. The device signature authenticates the compile service's artifact, but the kernel parser is the final consumer composing those bytes into executable hook state. Rechecking the small exact entry invariant there keeps a malformed or incorrectly paired signed container fail-closed at the kernel boundary, costs a bounded four-byte inspection once per attach, and avoids making the attach path depend on an undocumented distinction between container structure and hardening evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 358, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

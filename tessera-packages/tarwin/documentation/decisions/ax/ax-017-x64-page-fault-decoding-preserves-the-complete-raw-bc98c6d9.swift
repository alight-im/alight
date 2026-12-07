import DocKit

/// DocKit conversion of `AX-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-017 — x64 page-fault decoding preserves the complete raw error value and marks bits outside…", path: "tarwin/decisions/ax/ax-017-x64-page-fault-decoding-preserves-the-complete-raw-bc98c6d9")
enum DecisionAX017X64PageFaultDecodingPreservesTheBC98C6D9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 page-fault decoding preserves the complete raw error value and marks bits outside Tarwin's baseline fields (0...6 and SGX bit 15) as reserved-or-new rather than rejecting or reinterpreting the value. Only a non-present fault with no protection-key, shadow-stack, SGX, reserved-bit or unknown evidence is an ordinary demand-translation fault.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.4 requires exact exception dispatch but x64 condenses several memory-error causes into vector 14. Treating every non-present page fault as resolvable would turn CPU-security or future architectural evidence into an incorrect user mapping; preserving unknown bits follows the same forward-compatible evidence rule as the aarch64 syndrome decoder.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1343, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

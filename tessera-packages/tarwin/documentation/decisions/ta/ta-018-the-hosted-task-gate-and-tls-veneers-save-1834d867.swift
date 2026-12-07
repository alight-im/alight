import DocKit

/// DocKit conversion of `TA-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-018 — The hosted task gate and TLS veneers save and restore x17 in their register frames.", path: "tarwin/decisions/ta/ta-018-the-hosted-task-gate-and-tls-veneers-save-1834d867")
enum DecisionTA018TheHostedTaskGateAndTls1834D867 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted task gate and TLS veneers save and restore x17 in their register frames. Only x0 through x3 are reply outputs; x16 is the call-number input, and every other general-purpose register, x17 included, is user state preserved across the native gate bridge.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The hosted gate protocol's veneer contract replaces only x0 through x3. x17 is an intra-procedure-call scratch register rather than a callee-saved Darwin register, so the C bridge and its Mach/library calls may overwrite it even though x19 through x29 survive by the native ABI. Omitting it from the otherwise complete frame made a gate or TLS access corrupt live user state; the spare frame word at offset 136 preserves it without changing the protocol-visible first nine words. Test: `spawnedTaskTrapsWaitsInKernelAndReadsTLSAfterReply`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 114, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

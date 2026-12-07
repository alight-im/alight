import DocKit

/// DocKit conversion of `HS-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-009 — Images execute from MAP_JIT memory written once and sealed, after tarwind has verified…", path: "tarwin/decisions/hs/hs-009-images-execute-from-map-jit-memory-written-once-39513988")
enum DecisionHS009ImagesExecuteFromMapJitMemory39513988 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Images execute from `MAP_JIT` memory written once and sealed, after `tarwind` has verified the signature, train, CPU features and entitlements (Tarwin.md section 7.2). Tessera.app carries `com.apple.security.cs.allow-jit`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 557, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `EX-121` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-121 — Compose independent syscall providers with a compile-time binary router that can be…", path: "tarwin/decisions/ex/ex-121-compose-independent-syscall-providers-with-a-compile-time-bad38e90")
enum DecisionEX121ComposeIndependentSyscallProvidersWithABAD38E90 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Compose independent syscall providers with a compile-time binary router that can be nested; a number claimed by two providers is hidden as a composition error, and tail user-word copying is routed by call number to the owning provider.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.2 requires one dispatcher across the train-generated numbers but does not define how independent domain providers are combined. Type-safe nesting avoids heap allocation and type erasure in kernel composition; hiding duplicates fails closed, and number-aware copying prevents register-only providers from breaking extended arguments of later providers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 911, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

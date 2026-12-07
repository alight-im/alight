import DocKit

/// DocKit conversion of `AR-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-029 — The rv64 @KernelFloatingPoint bracket's register copies use a private 64-byte-aligned…", path: "tarwin/decisions/ar/ar-029-the-rv64-kernelfloatingpoint-bracket-s-register-copies-use-1292c9dd")
enum DecisionAR029TheRv64KernelfloatingpointBracketSRegister1292C9DD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 `@KernelFloatingPoint` bracket's register copies use a private 64-byte-aligned image independent of machine-context and trap-frame images: scalar f0...f31 and fcsr at fixed offsets, vector-control words at fixed offsets, then all four RVV eight-register groups at a machine-dependent `320+32*vlenb` byte extent carrying vlenb as evidence. Restore rejects a hart whose vlenb differs from the stored image. The assembly primitive performs only alignment, power-of-two-width and homogeneous-width checking plus the architectural copy; interrupt exclusion, nesting order, lane ownership and restoration before user visibility are scheduler composition obligations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 requires ordinary kernel floating-point use to be bracketed and isolated, and rv64.base makes RVV ordinary machine state even though VLEN is implementation-dependent. A standalone dynamic-width image avoids aliasing thread switch state and user frames while preserving every vector register without imposing a maximum-width allocation. Recording vlenb makes heterogeneous-machine misuse terminal rather than silently changing register interpretation; scheduler ownership stays in the caller because the privileged primitive cannot observe that policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1516, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

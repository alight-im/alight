import DocKit

/// DocKit conversion of `AX-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-025 — The x64 @KernelFloatingPoint bracket's register copies use a private 64-byte-aligned…", path: "tarwin/decisions/ax/ax-025-the-x64-kernelfloatingpoint-bracket-s-register-copies-use-002b3e16")
enum DecisionAX025TheX64KernelfloatingpointBracketSRegister002B3E16 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 `@KernelFloatingPoint` bracket's register copies use a private 64-byte-aligned standard XSAVE image independent of machine-context and trap-frame images. Save and restore operate only on the eager x87/SSE/AVX mask; optional XSAVE components such as AMX remain separate lazy per-thread state. The assembly primitive performs only alignment checking and the architectural copy: interrupt exclusion, nesting order, lane ownership and restoration before user visibility are scheduler composition obligations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 requires ordinary kernel floating-point use to be bracketed and isolated, while x86 already represents the ordinary vector file in XSAVE form. A standalone image prevents kernel use from corrupting either switch state or the exact user trap frame. Restricting the mask to the eager baseline avoids silently initializing optional state whose cost model and ownership are deliberately lazy; this primitive therefore exposes composition boundaries instead of inventing scheduler policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1515, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

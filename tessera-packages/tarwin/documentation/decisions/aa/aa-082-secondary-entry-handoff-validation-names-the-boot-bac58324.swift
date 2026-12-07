import DocKit

/// DocKit conversion of `AA-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-082 — Secondary-entry handoff validation names the boot descriptor format explicitly and…", path: "tarwin/decisions/aa/aa-082-secondary-entry-handoff-validation-names-the-boot-bac58324")
enum DecisionAA082SecondaryEntryHandoffValidationNamesTheBAC58324 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Secondary-entry handoff validation names the boot descriptor format explicitly and bounds the handoff and pointer-authentication key block extents by that format's physical output width. The kernel stack top is one-past-end, so it may equal that output limit but not pass it. These are ordinary pinned kernel frames, not translation-table backing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 6.7 starts secondary CPUs through PSCI with physical handoff state and section 13.1 gives FEAT_LPA2 a wider output-address regime, but the handoff validator previously had no output-width proof at all: in the 48-bit regime it would admit frames the kernel could not map, and in the 52-bit regime it had no way to admit frames the regime can use. Requiring the format at the boundary keeps the 48-bit failure mode exact instead of silently inheriting it through a default. Host tests cover the three physical fields at 2^48 and 2^52 in both regimes, the stack top's one-past-end boundary and an aligned key-block base whose extent crosses the output limit; the two SMP probes name `.bits48`, matching the translation configuration they construct.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2917, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

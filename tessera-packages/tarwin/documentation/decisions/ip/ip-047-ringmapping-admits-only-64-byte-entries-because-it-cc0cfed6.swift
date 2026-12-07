import DocKit

/// DocKit conversion of `IP-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-047 — RingMapping admits only 64-byte entries because it is specifically the port-ring initializer.", path: "tarwin/decisions/ip/ip-047-ringmapping-admits-only-64-byte-entries-because-it-cc0cfed6")
enum DecisionIP047RingmappingAdmitsOnly64ByteEntriesCC0CFED6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `RingMapping` admits only 64-byte entries because it is specifically the port-ring initializer. The 64-or-128-byte stride choice in `RingGeometry` remains available to non-port Appendix A.4 protocols (device and other kernel subsystem rings) through their own initializers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 10.5 fixes both port submission operation records and completion records at 64 bytes, while Appendix A.4 permits generic ring entries of 64 or 128 bytes. Letting the port initializer mint a 128-byte ring produced storage no port endpoint could use; rejecting it at initialization keeps the composition boundary fail-closed without narrowing the generic format used by section 19 rings.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1670, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

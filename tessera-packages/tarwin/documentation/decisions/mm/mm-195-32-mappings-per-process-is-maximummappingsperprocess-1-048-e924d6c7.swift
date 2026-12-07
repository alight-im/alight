import DocKit

/// DocKit conversion of `MM-195` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-195 — §32 \"Mappings per process\" is maximumMappingsPerProcess (1,048,576) and bounds the…", path: "tarwin/decisions/mm/mm-195-32-mappings-per-process-is-maximummappingsperprocess-1-048-e924d6c7")
enum DecisionMM19532MappingsPerProcessIsMaximummappingsperprocessE924D6C7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        §32 "Mappings per process" is `maximumMappingsPerProcess` (1,048,576) and bounds the mapping-record storage an address space is given: `UserAddressSpace.init` refuses more. Within the storage it was given, a process that has used every record is refused the next mapping as resource exhaustion, as before.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The address space took storage of any size, so nothing stated the limit. The records are the mappings (a split adds one, a merge removes one), so a bound on the storage is the bound on the process, checked once at creation and never per call. Same rule as MM-171 for object capacity.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1704, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

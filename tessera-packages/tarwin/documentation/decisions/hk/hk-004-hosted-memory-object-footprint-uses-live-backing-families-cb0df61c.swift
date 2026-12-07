import DocKit

/// DocKit conversion of `HK-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-004 — Hosted memory-object footprint uses live backing families rather than creator identity.", path: "tarwin/decisions/hk/hk-004-hosted-memory-object-footprint-uses-live-backing-families-cb0df61c")
enum DecisionHK004HostedMemoryObjectFootprintUsesLiveCB0DF61C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted memory-object footprint uses live backing families rather than creator identity. A bound or mapping-owned object's family is every live process that can reach it through a handle or live mapping; queued IPC adds a non-process external owner even when a duplicate handle remains live, and a live bound object with no process family likewise carries a non-process external owner for launch staging or another kernel-held reference. Resident frame identities and compressed block identities are unioned across every object before charging. A frame or compressed block is charged only when that union is exactly one live process, so clone/slice aliases count once in that process, backing shared by multiple live processes is not private to any one of them, external ownership prevents false private charging, and a dead creator never remains the owner. Every syscall mutation boundary and process cleanup recompute the fixed-capacity hosted families; pressure accounting adds non-hosted memory-object bytes to the live hosted-space footprint so post-reclaim victim footprint stays current.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 counts resident private memory and compressed memory but does not define memory-object ownership transfer. Charging the creator is wrong once handles move or the creator exits, while charging shared backing to every holder double-counts it. The sole-live-family rule is the narrowest reading of private memory and of memory that terminating that process can actually release. The spec is silent for handles in kernel transit, so the implementation treats them as externally owned until delivery rather than inventing a user owner.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 987, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

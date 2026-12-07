import DocKit

/// DocKit conversion of `GP-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-028 — Mosaic output ownership is a fixed compositor-local backbuffer state machine rather…", path: "tarwin/decisions/gp/gp-028-mosaic-output-ownership-is-a-fixed-compositor-local-ff1c0cd2")
enum DecisionGP028MosaicOutputOwnershipIsAFixedFF1C0CD2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Mosaic output ownership is a fixed compositor-local backbuffer state machine rather than a property inferred from frame completion. The compositor owner supplies a nonzero generation seed that must not repeat across restart. A registered backing identity belongs to one output mode generation; direct-index acquisition is refused while backing is scanned, acquired, unregistered or assigned to an older generation. Copy completion, atomic scanout latch and input-map visibility are separate transitions: the successful trusted latch makes its input map live and ends the replaced scanout use at the same instant, while mode retirement immediately kills the input map and prevents an old-generation completion from latching without discarding its drain state. Unlatched release and unregistering require positive drain evidence, terminal output removal still requires explicit scanout drain, and a per-slot acquisition number is never reset by unregister/register cycles, so a copied proof cannot survive backing reuse. The portable software compositor's managed entry point also requires the proof's compositor and exact mode dimensions before touching output bytes. The physical or paravirtual latch and drain remain platform evidence outside the state machine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay requires a compositor-owned output generation and private backbuffer pool, acquisition only of unscanned backing, retirement of the input map on mode change or removal, and distinct copy completion, compositor release and scanout states, but does not choose the ownership representation. Completion bits alone cannot express whether backing is scanned or merely copied, and a monotonic output generation alone cannot prevent reuse of an old copied proof unless its seed is non-repeating trusted composition state. A small exact state machine is sufficient because scanout replacement is atomic at the trusted latch; carrying drain evidence explicitly prevents an error path from converting uncertainty into reuse. Registration is the only pool-wide duplicate-backing check and is setup rather than frame work, while frame operations remain direct-index metadata updates independent of completed-history size.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1301, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

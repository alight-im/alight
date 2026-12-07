import DocKit

/// DocKit conversion of `UP-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-008 — Live activation mounts the new snapshot by TRFS's system mount, which finds the…", path: "tarwin/decisions/up/up-008-live-activation-mounts-the-new-snapshot-by-trfs-7e2282fb")
enum DecisionUP008LiveActivationMountsTheNewSnapshot7E2282FB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Live activation mounts the new snapshot by TRFS's system mount, which finds the snapshot, extends PCR 11 with its root and only then mounts it; the snapshot is then made current and services restart. A snapshot that is not found is refused with nothing measured. Any failure after the measurement may have happened reports "reboot required" rather than rolling back. At most 16 system snapshots are tracked at once; when every entry is pinned by running applications a further activation is refused and the train takes effect at the next boot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS measures a system root before mount and §6.4.3 requires the log to describe the running software; a PCR cannot be un-extended, and a reboot into the already armed slot always restores agreement. A fixed table keeps bind, release and activate constant-time without allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2094, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

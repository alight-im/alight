import DocKit

/// DocKit conversion of `UP-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-003 — The system image delta is a TDLT revision 2 stream: a 96-byte header (base root and…", path: "tarwin/decisions/up/up-003-the-system-image-delta-is-a-tdlt-revision-c1b53390")
enum DecisionUP003TheSystemImageDeltaIsAC1B53390 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The system image delta is a `TDLT` revision 2 stream: a 96-byte header (base root and first unused sector, target root, the sector of the target's head record and the target's first unused sector) followed by exactly the 4096-byte sectors the target volume appended after the base, in volume order. Each slot's system image is one TRFS volume; system images are built once and are identical on every device, so the sectors land at the same indices. The reader rejects a stream whose head sector does not hash to the target root before anything is written; the manifest binds the stream's digest, size and both roots. A zero base root names a formatted, empty volume, so a whole image is the same format.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.1 says only "apply the delta to a TRFS snapshot". A TRFS root is the hash of a record that contains sector references (TRFS 1 "Layout"), so the signed root can be reproduced on a device only by reproducing the sectors; a stream of namespace operations (revision 1) yields a different root whenever placement differs, for instance after an interrupted attempt, since TRFS never reuses sectors. Unchanged files stay shared by reference because the new records point backward into the base.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2089, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

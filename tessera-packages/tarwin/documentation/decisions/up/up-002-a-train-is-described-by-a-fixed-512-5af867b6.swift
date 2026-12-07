import DocKit

/// DocKit conversion of `UP-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-002 — A train is described by a fixed 512-byte little-endian manifest (TTRN, revision 3) with…", path: "tarwin/decisions/up/up-002-a-train-is-described-by-a-fixed-512-5af867b6")
enum DecisionUP002ATrainIsDescribedByA5AF867B6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A train is described by a fixed 512-byte little-endian manifest (`TTRN`, revision 3) with a detached signature: the slot it is for (UP-028), change flags (kernel or system-call table, firmware, `tarboot`), the train and the up-to-52 trains ending at it, the boot set's security version, the size and SHA-256 of its archive and of its detached signature (UP-027), the kernel image and system-call table digests, the base and target system roots, and the delta's size and SHA-256. The signature is checked before any field is read; unknown flags, nonzero reserved bytes and inconsistent fields reject the record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.2 requires the train to record whether the kernel and system-call table changed and §29.1 requires verification, but no format is given. A fixed binary record needs no parser state and no allocation, and strict decoding leaves no unsigned-meaning bits.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2088, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

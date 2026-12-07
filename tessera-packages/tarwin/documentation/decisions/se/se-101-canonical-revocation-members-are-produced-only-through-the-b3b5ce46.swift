import DocKit

/// DocKit conversion of `SE-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-101 — Canonical revocation members are produced only through the write-nothing serialization…", path: "tarwin/decisions/se/se-101-canonical-revocation-members-are-produced-only-through-the-b3b5ce46")
enum DecisionSE101CanonicalRevocationMembersAreProducedOnlyB3B5CE46 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Canonical revocation members are produced only through the write-nothing serialization boundary `writeRevocationWireList`. The writer takes the member's concatenated 32-byte build identifiers and concatenated 24-byte wire-shaped serial records already in strictly increasing canonical order, proves both inputs whole record multiples, every serial record's role, length, reserved-byte and padding shape, strict increase of both populations, exact output length and disjointness of both inputs from the whole output before writing its first byte, then copies the validated body behind the canonical header it encodes. A noncanonical, malformed, mis-sized or overlapping input is refusal with no output byte written, never silent reordering or a partial member; intervals that merely touch end to start remain valid. Bytes the writer produces always pass the installation-time validator `RevocationWireList` because both boundaries prove the same facts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The wire format's reader and the train-update superset rule existed from the installation side, but nothing owned production of those bytes: tooling assembling a revocation list by hand could emit an order the kernel's binary search would answer wrongly or leave partial bytes behind when a late input proof failed. Requiring canonical order rather than sorting inside the writer keeps the operation allocation-free and keeps a caller's ordering mistake visible as refusal. Tests: `RevocationWireWriterTests`, including parity against independent encoding and composition into `revocationWireUpdatePermitted`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 39, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `BO-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-018 — A revision-1 TBIB is bootable only with a valid nonzero YY.M.W producer train and a…", path: "tarwin/decisions/bo/bo-018-a-revision-1-tbib-is-bootable-only-with-7c2c4be2")
enum DecisionBO018ARevision1TbibIsBootable7C2C4BE2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A revision-1 TBIB is bootable only with a valid nonzero YY.M.W producer train and a nonzero upper-half kernel virtual base and a kernel physical base. Both bases must be at least 4 KiB aligned; zero remains a representable physical base because placement is random among suitable memory. Architecture-specific placement may require a larger alignment (16 KiB on aarch64).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 6.6, 7.5 and 7.6 make both randomized bases mandatory handoff state but do not define the portable byte-level minimum. Rejecting a zero, lower-half or misaligned virtual base and a misaligned physical base fails closed before the kernel consumes its entry state, without reducing x64/rv64 placement to aarch64's larger page size or excluding a legitimate physical page zero.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 280, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

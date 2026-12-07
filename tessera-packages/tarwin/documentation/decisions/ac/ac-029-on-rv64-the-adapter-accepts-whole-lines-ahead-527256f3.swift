import DocKit

/// DocKit conversion of `AC-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-029 — On rv64 the adapter accepts whole lines ahead of the transcript header, at most 64 KiB…", path: "tarwin/decisions/ac/ac-029-on-rv64-the-adapter-accepts-whole-lines-ahead-527256f3")
enum DecisionAC029OnRv64TheAdapterAcceptsWhole527256F3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On rv64 the adapter accepts whole lines ahead of the transcript header, at most 64 KiB, and ignores them; on aarch64 and x64 the header must be the first byte.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        QEMU's rv64 machine enters the image through supervisor firmware that prints its banner on the first serial port. The bound keeps a guest from hiding a transcript behind output, and everything from the header on is parsed exactly as before.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2233, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

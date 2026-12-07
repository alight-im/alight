import DocKit

/// DocKit conversion of `EX-122` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-122 — Encode private Thread.create as five register words (entry, argument, stack base, stack…", path: "tarwin/decisions/ex/ex-122-encode-private-thread-create-as-five-register-words-e9cefd1f")
enum DecisionEX122EncodePrivateThreadCreateAsFiveE9CEFD1F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Encode private Thread.create as five register words (entry, argument, stack base, stack size, thread-control-block address) and Thread.start as one thread-handle word. Creation returns a suspended thread handle with Wait, Inspect, Manage, SetProperty and Duplicate rights, never Transfer; the user shadow-stack payload is one eighth of the stack rounded up to a byte with a 16 KiB minimum before architecture-page rounding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.3 names the creation inputs, rights-related lifetime constraints and shadow-stack ratio but not the train-private syscall word order, exact handle rights, or pre-rounding size representation. Register words fit the existing ABI, and excluding Transfer keeps the creating process responsible for the suspended thread.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 912, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

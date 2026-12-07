import DocKit

/// DocKit conversion of `AX-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-037 — x64 entropy primitives expose RDSEED and RDRAND as separate one-attempt operations.", path: "tarwin/decisions/ax/ax-037-x64-entropy-primitives-expose-rdseed-and-rdrand-as-b720ec3a")
enum DecisionAX037X64EntropyPrimitivesExposeRdseedAndB720EC3A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 entropy primitives expose RDSEED and RDRAND as separate one-attempt operations. RDSEED is seed-grade entropy evidence; RDRAND is conditioned hardware DRBG output and is never substituted for reseeding. CF=0 is returned as a transient failed attempt without touching the output word; retry count, backoff, interruption state and failure policy belong to the random composition rather than a hidden loop in privileged assembly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §5.2 requires seed-grade architectural entropy and §5.1 makes x64.v3 evidence machine-wide, but does not specify the primitive boundary. A one-attempt exact instruction primitive is testable and bounded; looping inside the architecture port could make entropy collection an unbounded interrupt-disabled operation, while merging the two instructions would erase the architectural distinction that determines whether output may seed another generator.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1721, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

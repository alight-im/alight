import DocKit

/// DocKit conversion of `IP-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-046 — Train-private ring-backed Port.create reuses the existing one-word call: zero remains…", path: "tarwin/decisions/ip/ip-046-train-private-ring-backed-port-create-reuses-the-8eeb8b3e")
enum DecisionIP046TrainPrivateRingBackedPortCreate8EEB8B3E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Train-private ring-backed `Port.create` reuses the existing one-word call: zero remains the public plain-port option, while any nonzero word is the eight-byte-aligned user address of a six-word descriptor `(memory, offset, length, count, stride, flags)`. Flags are zero, stride is 64, count follows section 10.5, length is exactly the ring-pair bytes, and offset is page aligned. Composition resolves and authorizes the Memory handle after copying the descriptor, pins the exact range for the port lifetime and commits memory pinning, ring initialization and handle publication in one serialized creation operation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.5 says a port may be created with rings in a Memory object but neither LibTessera's public `PortOptions` nor the private syscall shape says how the memory and geometry are presented. A train-private descriptor keeps the public one-word zero-options contract unchanged while avoiding a new call-number assignment in generated syscall tables. Exact length and page alignment remove trailing-byte and sub-page ownership ambiguity; because port records themselves are fixed at 64 bytes, a 128-byte generic ring stride is not a valid port-ring geometry. Memory-object lifetime cannot belong to tarwin-ipc, whose ring object sees only pinned words, so the composition edge must commit all three ownership outcomes atomically rather than publishing a port whose mapping can be revoked.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1532, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

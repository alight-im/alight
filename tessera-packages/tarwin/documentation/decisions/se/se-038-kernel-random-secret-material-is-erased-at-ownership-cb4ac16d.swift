import DocKit

/// DocKit conversion of `SE-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-038 — Kernel random secret material is erased at ownership transitions with volatile byte…", path: "tarwin/decisions/se/se-038-kernel-random-secret-material-is-erased-at-ownership-cb4ac16d")
enum DecisionSE038KernelRandomSecretMaterialIsErasedCB4AC16D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel random secret material is erased at ownership transitions with volatile byte stores: boot/reseed concatenation buffers immediately after BLAKE3 derivation, the per-call Random.fill seed on every success and error path, a thread generator's replaced or discarded ratchet key before it is dropped, and the kernel generator's replaced ratchet key before reseeding publishes the new stream. Erasure applies only to memory the random composition owns; caller-owned boot/hardware entropy and active protected RNG state are not zeroed underneath their owners.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.7 requires key material to remain protected and never exported, while §5.2 makes the random generator security-critical, but neither defines Swift storage erasure. Ordinary zero assignments are dead stores the compiler may remove; volatile byte stores are the available no-allocation primitive. Erasing at ownership transitions removes stale key material without violating caller ownership or denying the live generator the state it needs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1589, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

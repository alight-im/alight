import DocKit

/// DocKit conversion of `SE-098` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-098 — Every caller-supplied byte interval of a kernel-keyring operation is isolated from the…", path: "tarwin/decisions/se/se-098-every-caller-supplied-byte-interval-of-a-kernel-e47ef41c")
enum DecisionSE098EveryCallerSuppliedByteIntervalOfE47EF41C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every caller-supplied byte interval of a kernel-keyring operation is isolated from the keyring's pinned backing before the operation enters a copying, erasing, cryptographic or scratch-writing boundary. Installation overlapping that backing is refused before caller-copy erasure; derivation contexts and wrapped forms may not overlap it; authentication, Ed25519 signing and public-key output must be disjoint from message input and backing; ML-DSA-65 message, context, randomness, signature/public-key output and work scratch are pairwise disjoint where both are written or one is written while the other is read; sealed-storage inputs carry the same backing isolation as their outputs. Composite device signing, public-key and filesystem-volume derivation operations prove output and scratch isolation before either half or failure cleanup. Intervals that merely touch end to start remain valid. Every overlap is a write-nothing refusal, and an overlapping installation source is also erase-nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SE-096 and SE-097 closed wrapping, sealing and opening outputs, but other keyring operations still accepted backing-backed caller memory. Installation would erase the source unconditionally, so a source overlapping pinned slots could destroy keys or the free list even though installation was refused; authentication and signature outputs could overwrite key material after it was read; ML-DSA work scratch could overwrite keys, inputs or the signature being produced. Raw buffers carry no aliasing proof and these are not in-place operations, so the keyring must prove isolation before use. Tests: the keyring backing-overlap, end-to-start, post-quantum scratch, device-operation erasure and volume-derivation cases of `KeyringTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 59, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

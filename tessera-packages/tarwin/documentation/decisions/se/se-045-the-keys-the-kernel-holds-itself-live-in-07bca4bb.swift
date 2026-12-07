import DocKit

/// DocKit conversion of `SE-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-045 — The keys the kernel holds itself live in KernelKeyring: a fixed array of slots in…", path: "tarwin/decisions/se/se-045-the-keys-the-kernel-holds-itself-live-in-07bca4bb")
enum DecisionSE045TheKeysTheKernelHoldsItself07BCA4BB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The keys the kernel holds itself live in `KernelKeyring`: a fixed array of slots in caller-pinned kernel memory with a free list, so every key operation costs the same however many keys exist. A reference is the slot's generation in the high 32 bits and its one-based index in the low 32; it is the opaque `reference` of `KernelKey`. Destroying a key erases the slot and advances its generation, and a slot whose generation is exhausted is never reused, so a stale reference never names a later key. Each key has one class for life: `derivation` (derives), `wrapping` (wraps, unwraps, unlocks), `authentication` (HMAC-SHA-256), `signing` (Ed25519) and `storagePair` (the two 32-byte halves of an XTS key). The only clear-key exit is `withStoragePair`, which lends the halves to the kernel's storage transform for the duration of one call so it can expand its cipher schedules.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.7 requires key objects that are never exported and operations that run in the kernel, but names no key store, reference shape or set of operations. One use per key keeps a key that protects others from being turned into a signing or tag oracle. Storage encryption runs in the kernel's own cipher (TRFS), which needs both halves to key itself; lending them in one scoped call, to kernel code only, is the narrowest boundary that keeps the per-sector cipher out of the keyring and off its slot lookup.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2366, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

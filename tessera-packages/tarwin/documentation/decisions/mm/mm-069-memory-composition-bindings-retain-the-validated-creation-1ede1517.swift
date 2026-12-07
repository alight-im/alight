import DocKit

/// DocKit conversion of `MM-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-069 — Memory composition bindings retain the validated creation MemoryOptions and the slice parent koid.", path: "tarwin/decisions/mm/mm-069-memory-composition-bindings-retain-the-validated-creation-1ede1517")
enum DecisionMM069MemoryCompositionBindingsRetainTheValidated1EDE1517 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory composition bindings retain the validated creation MemoryOptions and the slice parent koid. `MemoryInfo` topic Memory v1 is produced by MemoryComposition as 48 little-endian bytes: current byte size, resident committed bytes, public options, public cache policy, object koid, parent koid and zero reserved field. The internal device cache policy renders as public Uncached (2) because the public enum has no device value; shared slices inherit Contiguous, DeviceShareable and NoCommit; copy-on-write slices inherit only DeviceShareable and NoCommit because copied pages are ordinary backing, and neither kind inherits Resizable or Discardable. The generic Object.info provider retains Inspect rights, version negotiation and the user-memory copy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.2 fixes the MemoryInfo layout but not its producer. The memory composition is the only serialized owner that can keep size, residency, options and cache policy consistent; retaining validated options avoids reconstructing creation state from mutable mechanism state. Slice inheritance follows backing properties guaranteed for the window: copy-on-write may replace contiguous frames with ordinary copies, while resizability and discardable lock state are creation-owned handle properties.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 735, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

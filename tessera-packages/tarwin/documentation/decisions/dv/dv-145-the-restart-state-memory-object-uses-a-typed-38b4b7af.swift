import DocKit

/// DocKit conversion of `DV-145` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-145 — The restart-state Memory object uses a typed binary two-slot format: a fixed…", path: "tarwin/decisions/dv/dv-145-the-restart-state-memory-object-uses-a-typed-38b4b7af")
enum DecisionDV145TheRestartStateMemoryObjectUses38B4B7AF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The restart-state Memory object uses a typed binary two-slot format: a fixed little-endian region header, per-slot payload plus metadata, xxHash64 integrity over each, and paired identical nonzero sequence words as the commit. Metadata is bound to the same sequence as the commit words, so an interrupted overwrite cannot make new payload bytes appear under the older sequence it replaced. The newest valid slot is the handoff state; torn or corrupt slots are ignored, a corrupt region header fails closed, and committing sequence UInt64.max + 1 is impossible rather than wrapping to the uncommitted zero value.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.5.2 specifies only a memory object of at most 1 MiB, preserved across instances and zeroed on driver-version change; it does not define how a driver can write recovery state without a crash tearing it. Double-slot publication is the smallest format that preserves the newest validated state when a crash lands before the commit point. xxHash64 is tearing/accident detection, not authentication, because the writer is the driver whose own recovery state this is and the manager never interprets the payload. Sequence binding is necessary because the inactive slot may still carry an older valid commit while its payload and metadata are being replaced.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3041, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `EX-126` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-126 — Handle.info's private native syscall takes the handle plus a user output pointer to the…", path: "tarwin/decisions/ex/ex-126-handle-info-s-private-native-syscall-takes-the-af1a2eed")
enum DecisionEX126HandleInfoSPrivateNativeSyscallAF1A2EED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Handle.info's private native syscall takes the handle plus a user output pointer to the exact 32-byte HandleInfo record. The kernel writes type/reserved, rights, object KOID and zero explicitly as four little-endian words and returns only status in registers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera defines a 32-byte return structure, while the private syscall result convention returns status plus at most a few word values. Because only LibTessera may issue calls, a private output-pointer word is the smallest ABI extension; explicit serialization avoids depending on Swift or Kira aggregate layout and preserves the reserved fields of the public record.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 916, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

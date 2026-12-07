import DocKit

/// DocKit conversion of `NET-112` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-112 — Kernel-profile network files spell no string literal at all.", path: "tarwin/decisions/net/net-112-kernel-profile-network-files-spell-no-string-literal-432acc3e")
enum DecisionNET112KernelProfileNetworkFilesSpellNo432ACC3E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel-profile network files spell no string literal at all. Assertion messages are ordinary `String`s even when their owner-invariant conditions always hold, and their construction machinery can be instantiated before dead-code elimination, so every compiled or shaped kernel-profile file spells none; a failed owner invariant still traps with file and line, and `check-kernel-profile.sh` rejects string literals beside its collection and class shape check. The hosted surface keeps exactly the same observable behavior because these messages are unreachable unless the owner has already violated memory or ordering invariants.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel profile compiles with heap allocation disabled, and silent string machinery is instantiated before dead-code elimination where the `-no-allocations` diagnostic cannot distinguish it from a real allocation: it was a candidate source of the uninstantiated-array failures blocking `TcpConnection`'s admission to the compiled set. Removing the whole class rather than auditing message by message keeps the profile honest as files are converted, because a trap's file and line already name the broken invariant. Tests: `check-kernel-profile.sh` string-machinery rejection; the hosted test surface unchanged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 172, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

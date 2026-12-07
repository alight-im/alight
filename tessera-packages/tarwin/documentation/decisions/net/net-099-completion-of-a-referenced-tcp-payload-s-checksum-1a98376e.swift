import DocKit

/// DocKit conversion of `NET-099` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-099 — Completion of a referenced TCP payload's checksum is completeReferencedChecksum over…", path: "tarwin/decisions/net/net-099-completion-of-a-referenced-tcp-payload-s-checksum-1a98376e")
enum DecisionNET099CompletionOfAReferencedTcpPayload1A98376E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Completion of a referenced TCP payload's checksum is `completeReferencedChecksum` over `UnsafeMutableRawBufferPointer` in `tarwin-net/Sources/TarwinNet/TcpPath.swift` (already compiled by `check-kernel-profile.sh`): it proves the IPv4 header length or IPv6 fixed header and TCP header bounds before writing, folds the payload sum exactly once into the uncomplemented seed, and refuses a header it cannot prove without changing it. The array-local helper in `StreamZeroCopy.swift` is only the hosted adapter over that primitive.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 requires large stream sends to transmit pinned pages without copying, while NET-036 forbids allocation in the kernel profile. The checksum finish is part of the transmission fast path and therefore cannot depend on a Swift array subscript implementation or silently accept malformed header bounds. Keeping it beside `TcpPath.writeSegment` makes the partial-seed producer and consumer one contract; `TcpPathTests` verifies that completing the referenced form yields exactly the checksummed contiguous segment for IPv4 and IPv6 and that unproven headers are refused unchanged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2965, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `NET-111` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-111 — A TCP connection's slab is owner-supplied end to end.", path: "tarwin/decisions/net/net-111-a-tcp-connection-s-slab-is-owner-supplied-da02001c")
enum DecisionNET111ATcpConnectionSSlabIsDA02001C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A TCP connection's slab is owner-supplied end to end. Every slab structure (`TcpOutputSlab`, `TcpFlightSlab`, `TcpReferenceHoldSlab`, `TcpSegmentScratchSlab`, `TcpReceiveSlab`, `MpMappingSlab` and `MpSubflowEventSlab`) attaches caller memory instead of allocating; `TcpConnection`'s primitive initializers take slab words and bytes plus an ownership flag, size them against `TcpConnectionLayout` — which grows `planeWords` for the capacity-zero multipath receive plane carried inline as `MpConnectionPlane` — and deallocate only what they own. Hosted allocation lives in `TcpConnectionHosted.swift`, deliberately outside the kernel-profile list: the hosted initializers validate exactly what the primitive initializers validate, allocate the layout's memory and delegate with `ownsSlab: true`; a creation returning nil touches nothing. Variadic `min`/`max` nests and interpolated precondition messages are out of the kernel-profile file.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21's reliable stream cannot carry hidden hosted allocation into the kernel profile. Making the slab an explicit ownership boundary lets the same connection state machine speak only attached memory in kernel composition while hosted code remains the one allocating owner. The capacity-zero multipath plane is inline because it has no slab storage of its own, and ownership flags keep destruction exact rather than making every primitive owner guess whether it allocated the memory. Tests: `TcpConnectionLayout` and the targeted TCP connection suites; residual pre-DCE instantiation liveness in the `-no-allocations` compile remains documented in `tarwin-net/WORKER.md` rather than treated as a real allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 178, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

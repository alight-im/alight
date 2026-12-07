import DocKit

/// DocKit conversion of `VM-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-056 — Section 24.3 lists virtio-vsock \"Stream and seqpacket\"; VM-054 joined streams only.", path: "tarwin/decisions/vm/vm-056-section-24-3-lists-virtio-vsock-stream-and-fd13ae25")
enum DecisionVM056Section243ListsVirtioVsockFD13AE25 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 24.3 lists virtio-vsock "Stream and seqpacket"; VM-054 joined streams only. The switch now keeps connections of messages too: the KVM-hosted machine offers the seqpacket feature, a guest seqpacket socket to host port P reaches `<dir>/P` only where a Unix seqpacket socket listens (a socket of one kind is refused at a port of the other), and the host reaches a guest seqpacket port through `<dir>/guest-messages`, where the request `CONNECT <port>` and the answer are one message each. A message crosses whole or not at all: a guest message is given to the host when its last packet (SEQ_EOM) has come, a host message is read whole and cut into packets under the guest's credit with SEQ_EOM and SEQ_EOR on the last. A guest message is at most the receive limit the guest is told (256 KiB); a host message at most the smaller of that and the guest's buffer, and a longer one resets the connection. A guest message of no bytes is dropped, and the guest's own SEQ_EOR is not carried. Bytes a host stream took are released as the connection goes on.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The virtio specification makes the feature optional but the section names it, and message boundaries are what an agent protocol over the channel wants. Unix seqpacket sockets are the host object with the same meaning, so no framing of tvmm's own is needed. A guest holds a message until all of it has come, so one larger than its buffer would stall the connection for ever: resetting is the visible failure. An empty Unix seqpacket message reads as the end of the connection, so passing one on would end it for the host; a Unix seqpacket message is always a record, so there is nothing to map the guest's record mark to.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1921, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

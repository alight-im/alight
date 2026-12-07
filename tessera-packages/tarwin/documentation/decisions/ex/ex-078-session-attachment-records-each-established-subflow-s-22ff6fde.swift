import DocKit

/// DocKit conversion of `EX-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-078 — Session attachment records each established subflow's local and remote address IDs…", path: "tarwin/decisions/ex/ex-078-session-attachment-records-each-established-subflow-s-22ff6fde")
enum DecisionEX078SessionAttachmentRecordsEachEstablishedSubflow22FF6FDE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Session attachment records each established subflow's local and remote address IDs, using implicit zero for the first subflow. Each peer ID retains its observed source addresses after subflows detach, and one ID may have multiple observed addresses. JOIN response IDs reach this state only after handshake validation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.2 requires the host to retain both address-ID mappings and the IDs associated with established subflows. NAT can rewrite a peer address differently on separate paths, so observations cannot safely be collapsed to one wire address or discarded when a path closes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 770, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

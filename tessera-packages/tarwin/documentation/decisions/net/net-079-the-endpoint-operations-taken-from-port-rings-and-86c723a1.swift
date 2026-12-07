import DocKit

/// DocKit conversion of `NET-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-079 — The endpoint operations taken from port rings and not yet completed are…", path: "tarwin/decisions/net/net-079-the-endpoint-operations-taken-from-port-rings-and-86c723a1")
enum DecisionNET079TheEndpointOperationsTakenFromPort86C723A1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The endpoint operations taken from port rings and not yet completed are `EndpointRingTable` (`tarwin-net/Sources/TarwinNet/EndpointRingTable.swift`, compiled by `check-kernel-profile.sh`) in words the owner supplies, sized by `storageWords(capacity:)`. Each operation is one inline record (the port, the port's reservation, the call, its operands and whether the worker accepted it), named by its entry number. A ticket finds it through an open-addressed index at most half full and closed by backward-shift deletion; tickets are the worker's monotonic numbers and ports are kernel object identifiers, so the indexes mix the key rather than keyed-hash it. Operations of one port form a doubly linked chain whose head is in a second index, so a port's close walks only its own operations. Admission of a full table fails without changing it; `move(into:)` carries every operation, name and chain into larger owner storage. `EndpointRingOperations` remains the hosted owner that starts at sixteen operations and doubles the storage when admission does not fit; a kernel composition sizes the table once and uses it directly. `tests/TarwinNetTests/EndpointRingTable.swift` checks the table against a model through growth, port chains and reattachment, and `EndpointRingScaleTests` measures the ring operation path among 64 and 32768 outstanding operations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 requires endpoint operations through port rings, and the kernel profile (AC-008, NET-036) allows no dictionary or array. The operations map was two hosted dictionaries, so taking, completing or closing cost dictionary storage and a port close depended on keys no peer chose. Constant ticket lookup is required because cancellation and completion name exactly one operation; per-port chains are required because closing a port must not scan operations of every other port.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the dictionaries behind a growing wrapper (not expressible in the profile and allocation on every operation). Scan all outstanding operations for a port close (cost grows with unrelated traffic). Keep one table per port (the number of ports is not fixed and tickets would no longer have one owner-wide ordering). Copy operations out to a separate close list (duplicates mutable state and invites divergence under cancellation).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1982, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}

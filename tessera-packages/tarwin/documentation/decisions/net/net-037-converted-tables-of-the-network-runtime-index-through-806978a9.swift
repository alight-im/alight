import DocKit

/// DocKit conversion of `NET-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-037 — Converted tables of the network runtime index through one map, WordMap: a 64-bit key to…", path: "tarwin/decisions/net/net-037-converted-tables-of-the-network-runtime-index-through-806978a9")
enum DecisionNET037ConvertedTablesOfTheNetworkRuntime806978A9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Converted tables of the network runtime index through one map, `WordMap`: a 64-bit key to a fixed number of 64-bit value words, in owner-supplied words sized by `storageWords(capacity:valueWords:)`, open-addressed, at most half full, closed by backward-shift deletion; a full map refuses a new key and `move(into:)` empties it into larger storage. `MultipathTokenCounts` is one map; `AcceptList` is one block of owner words holding its entries (named by index, free ones chained) and two maps, by stream and by listener, and its `move(into:)` keeps arrival order. State whose owner already holds it by value keeps value semantics and is handed its storage on every call instead of holding a pointer: `LiaCoupling` takes the owner's `LiaPath` buffer, `UdpGroTrain` the writer its payload accumulates in. UDP software segmentation writes one segment per call (`udpSegmentCount`, `writeUdpSegment`), as TCP's does. The growing forms the allocating pump, worker and scheduler still use (`MultipathTokenRegistry`, `AcceptQueue`, `LiaControl`, `udpSegmentedOutput`) live in `LegacyArrayForms.swift`, own an array of the same words and double it through `move(into:)`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-036 fixes the discipline (owner-supplied storage, half-full open addressing, refusal when full) but each table restating its own probing would multiply the code that must be proved in bounds; one map with word values serves counts, entry names and list ends alike and needs no generics over storage, which the standalone profile compile (no other module importable) rules out borrowing from KCore. Entry names rather than pointers let the whole list move by copying or re-appending. Passing storage per call keeps `LiaCoupling` copyable inside the scheduler that embeds it, with no lifetime to track.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1940, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `ST-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-079 — Server-originated watch routing has one exact-object exception to ST-078's recursive…", path: "tarwin/decisions/st/st-079-server-originated-watch-routing-has-one-exact-object-d1323719")
enum DecisionST079ServerOriginatedWatchRoutingHasOneD1323719 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Server-originated watch routing has one exact-object exception to ST-078's recursive rescan: a recursive watch of the very `object` a server event names already receives that exact event, so only recursive watches of other objects are overflown for lack of ancestry evidence. A server overflow is different: because events were actually lost, every direct and recursive Watch of the mount rescans. That exceptional volume-wide overflow scans the fixed object slots, never event history.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ST-078 requires recursive watches to rescan when the wire cannot prove ancestry, but does not define the boundary case in which the watched directory is itself the event's object. Treating that exact fact as delivered avoids a false overrun without guessing ancestry; a true overflow cannot use the exception because the lost events' objects are unknown. `ServerVolumeCallTests.testServerOriginatedEventsReachTheirWatches` covers both cases through `Watch.read`, and `testAServerWatchOverflowMakesEveryWatchOfTheVolumeRescan` covers direct and recursive overflow.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1357, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `UP-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-070 — A post-manifest artifact refused as damaged, short or faulted is not fetched again…", path: "tarwin/decisions/up/up-070-a-post-manifest-artifact-refused-as-damaged-short-dabcaad5")
enum DecisionUP070APostManifestArtifactRefusedAsDABCAAD5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A post-manifest artifact refused as damaged, short or faulted is not fetched again blind: the next step first asks for the manifest and its signature again (at most the record and `trainSignatureCapacity` bytes, never the payload). The damage a republication of the source causes is indistinguishable from damage to the train itself, and the objects of a train replaced under a download never hash to the manifest the download holds, so a blind refetch would cost the whole artifact for every one of the round's refetches and never succeed. When the revalidated record is the one already held (digest equality), the artifacts verified before the refused one are still bound by it and the transfer continues at the refused artifact alone; when it is another, the download takes up the train the source serves now, judged as any other manifest. A manifest or signature the revalidation cannot authenticate restarts the download as the initial authentication's refusal does. A checkpoint taken before the revalidation has overwritten the staged manifest records the refused artifact with the high bit of its artifact field set: the bytes before it are whole and verified, the record's manifest digest still matches what is staged, and the continuation revalidates the train before fetching the artifact again, so a service restart or power loss inside the window costs only the bounded revalidation. One taken later in it, with the record or its signature torn in staging, no continuation takes up, and the transfer starts again; correctness never depends on which.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.1's download is of "a train"; the spec does not say what a device does when the publication changes under it. Revalidating on the small signed objects first is what keeps the guarantee of UP-023 — an attacker's source cannot make a device download arbitrary amounts — true of a republication as well: without it, every train release would cost every mid-download device up to `refetches` full payload transfers of bytes that cannot ever verify, fleet-wide, and the damage window of a mirrored store serving torn objects is paid the same way. Keeping the verified prefix artifacts when the record is unchanged keeps the genuine-corruption cost what it was; comparing digests rather than bytes needs no copy of the record, which staging has no room for. Tests: `UpdateServiceTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 133, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

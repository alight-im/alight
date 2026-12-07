import DocKit

/// DocKit conversion of `UP-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-074 — The previous train's kernel and system-call-table facts are release-signing authority…", path: "tarwin/decisions/up/up-074-the-previous-train-s-kernel-and-system-call-e7e52875")
enum DecisionUP074ThePreviousTrainSKernelAndE7E52875 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The previous train's kernel and system-call-table facts are release-signing authority, not unsigned release input: `TrainRelease` carries the previous train's manifest together with the detached signature it was published with, and `publishTrain` authenticates that pair exactly as a device does, within the same `trainSignatureCapacity` bound, before decoding or using any fact of it. The check is made against the publisher's enrolled root at the publication instant; a missing, oversized, malformed, substituted or differently signed pair refuses as `previousTrain` before any output object is withdrawn or written. `tarwin-train-publish` takes the pair explicitly as `--previous` and `--previous-signature`. Test: `TrainPublishTests.anUnauthenticatedPreviousManifestCannotDecideALiveUpdate`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-052 correctly derived §29.2's live-update record from the previous manifest, but accepted that manifest as bare bytes even though those bytes decide whether a kernel-changing train may activate without reboot. A corrupted or substituted release input could therefore mark a kernel change as unchanged and make devices take the unsafe live path. The publication format already authenticates every manifest with a detached signature; requiring the pair closes the gap without inventing another trust channel. The current signer root is the correct enrollment pin for this hosted publisher, whose signing identity is the platform root installations enrolled; rotation across trains remains release-enrollment policy rather than something unsigned input may bypass.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 74, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

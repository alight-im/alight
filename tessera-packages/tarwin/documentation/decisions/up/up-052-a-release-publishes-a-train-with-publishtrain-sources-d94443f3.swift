import DocKit

/// DocKit conversion of `UP-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-052 — A release publishes a train with publishTrain (Sources/TarwinTrainPublish, hosted; the…", path: "tarwin/decisions/up/up-052-a-release-publishes-a-train-with-publishtrain-sources-d94443f3")
enum DecisionUP052AReleasePublishesATrainWithD94443F3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A release publishes a train with `publishTrain` (`Sources/TarwinTrainPublish`, hosted; the command is `tarwin-train-publish`), which writes exactly the objects a device asks for (§29.1; UP-036, UP-040, UP-043): `BOOT-A.TIR`, `BOOT-B.TIR` and their detached signatures, the whole system image with a manifest and manifest signature for each slot, and for each earlier system volume given the delta from it under `FROM-<root>/`. It takes the release's system volume, the volumes earlier trains published, the two boot sets, the change log, the system-call table digest and a manifest the previous train was published with. Before it writes anything it holds the train to what a device verifies, with `PlatformTrainAuthority` over the signer's own root: each boot set authenticates for its slot under the train's boot-driver policy and names the system volume's published root, its kernel image is signed by the same signer, the two sets carry one kernel image and one security version, and every manifest's signature verifies. A base must be a volume the image extends: its published snapshot older than the image's and every sector after its anchors equal to the image's, compared sector by sector, since a TRFS root does not cover a volume's every sector; a base that is empty, already holds the train or was given twice makes no edition. `kernelChanged` is computed, never passed: the kernel image digest and system-call table against the previous train's manifest, which is required whenever the change log records a train before this one. The image of an edition is the same sectors for both slots, written once and aliased for the other slot. Objects become visible in the order boot sets, then per edition image, manifest signatures, manifests, the whole-image edition first; a failed write stops the publication, so a manifest a device can read names objects that are all there. Images are streamed and hashed a sector at a time. A publication that stops inside an object (the image stops being readable, the sink refuses bytes) abandons it through the sink, so nothing of the object stays under its name or beside it. The signing key is given to the command as a file of the three 32-byte seeds.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.1 says a train "is published with a boot set for each of the slots A and B" and that the service asks by the root it holds and takes the whole image when no delta from it is published, and §33.6 requires the change log for each train, but nothing in the tree produced those objects: only test fixtures and the soft-reboot probe signed a train. A publisher that only signs would let a release ship a train every device refuses (a boot set for the wrong slot, a root that is not the image's, a kernel under another key), found only when devices fail to update; running the device's verification at publication moves that to the release. Trusting a caller's `kernelChanged` flag would let a kernel change be activated live against §29.2. Writing manifests last is what makes a publication safe to serve while it is being written without a second staging protocol.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2138, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

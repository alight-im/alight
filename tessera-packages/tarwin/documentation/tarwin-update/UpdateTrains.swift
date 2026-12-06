import DocKit

/// Conceptual architecture of Tarwin train publication, download,
/// installation and recovery for specification section 29.1.
@DocPage(title: "Tarwin update trains", path: "tarwin/update/trains")
enum UpdateTrainsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A Tarwin update train is a signed family of artifacts, never a loose collection of files. The fixed `TTRN` manifest is authenticated before any field is interpreted and then binds the train and slot, the 52-train history window, kernel and system-call-table digests, the target system root, the exact base the system image extends, and the size and digest of every payload object. The boot-set archive and its detached signature are separate artifacts because boot authentication consumes them separately. The system image is a `TDLT` byte stream of sectors that reproduce the signed TRFS root exactly.
        """#)

        DocText("Publication").docHeading(1).tocID("publication")

        DocText(#"""
        `publishTrain` is the release-side producer. It authenticates the two slot boot sets, their kernel images, the change log and the previous train's signed manifest before output becomes visible. Slot A and slot B are distinct signed editions because a release boot set names its slot and `tarboot` correctly refuses it anywhere else. The whole-system image is always published; deltas are published only for base volumes inside the train's signed 52-train window. Each delta is validated as a real extension of its base volume rather than as a named patch format.
        """#)

        DocText(#"""
        Objects are streamed through temporary names and become visible in dependency order: boot sets, image bytes, manifest signatures and finally manifests. Replacing a publication first withdraws every stale manifest and exact `FROM-<root>` edition, because a signed manifest must never survive beside replacement objects it does not name. Hosted directories and writable FAT recovery media use the same publication sink contract; both forms take exclusive tenancy so two release tools cannot interleave allocation and visibility ordering.
        """#)

        DocText("Download").docHeading(1).tocID("download")

        DocText(#"""
        The device asks for the edition named by the root published in its inactive slot. If no delta from that root exists, it takes the whole image. The manifest and its detached signature are fetched and authenticated first; every later size and digest is therefore signed evidence. A train that is not newer, is for the wrong slot, extends a base the slot does not hold, is blocked by a required driver, or exceeds staging is refused before payload bytes are requested.
        """#)

        DocText(#"""
        Transfer is resumable at byte granularity. An interruption preserves the running digest and the artifact offset; a damaged artifact is discarded alone. It is not refetched blind: the small signed manifest and signature are revalidated first, so a source replaced during publication cannot make the device download payload bytes repeatedly against a stale manifest. A checkpoint is meaningful only after the staged bytes it covers are durable.
        """#)

        DocText(#"""
        `JournaledTrainDownloadStore` is the power-cut boundary. Staged bytes are written and flushed before the checkpoint, while the checkpoint alternates between generationed, digested journal slots. Restart restores only the authenticated prefix the checkpoint covers: first enough bytes to authenticate the manifest, then the contiguous artifact prefix bounded by that manifest and the record. The cost of recovery is independent of the size of the train and never scans the whole staging file.
        """#)

        DocText("Installation").docHeading(1).tocID("installation")

        DocText(#"""
        Installation verifies the complete staged train again before changing the device. The inactive slot is the only target. If a whole image replaces an older snapshot or a new train supersedes one waiting unbooted, the slot is first taken out of the boot order; at no instant does slot selection point at a half-written train. Delta sectors are appended past the published TRFS tail, the head is read back and hashed, and publication happens through the anchor last. A power cut therefore leaves either the old published snapshot or the complete new one, and retrying the same operation converges.
        """#)

        DocText(#"""
        Only after the system volume publishes the signed target root does installation write the slot's two ESP objects and read them back. The slot is armed last through the protected slot store. Driver admission is checked on the authenticated manifest before the boot set and image payload are fetched, not as a surprise after a multi-gigabyte download.
        """#)

        DocText("Round and switch").docHeading(1).tocID("round-and-switch")

        DocText(#"""
        A round and the lifecycle switch are one ordering boundary, but they are not the same operation. `continueTrainUpdate` may finish by activating a userspace-only train in place; it may also end by waiting, refusing a train or reporting a device failure. None of those outcomes may terminate applications. Only a train left installed for entry or reboot proceeds, and `continueTrainUpdateAndSwitch` makes that composition explicit.
        """#)

        DocText(#"""
        The evidence passed across the boundary is the manifest the download authenticated, preserved as `completedManifest` even after installation erases the completed transfer. The switch therefore consumes signed train facts rather than a second unsigned copy supplied by the service around it. A device that powers down between installation and the switch does not depend on that memory: `tarboot` authenticates the armed slot at the next boot.
        """#)

        DocText("Recovery").docHeading(1).tocID("recovery")

        DocText(#"""
        Recovery uses the same verifier rather than a second trust path. A FAT train source carries the manifest, manifest signature, boot-set archive, boot-set signature and whole image for each slot below `\EFI\TARWIN\TRAIN`. Reinstall formats the target slot only after withdrawing it from boot order, writes every image sector even if the root already matches, publishes, writes the boot set and arms the slot. Repair first compares the existing volume and boot-set objects byte for byte and rewrites only the half that fails, so intact installation evidence is not needlessly destroyed.
        """#)

        DocText("Scale rules").docHeading(1).tocID("scale-rules")

        DocText(#"""
        No operation scans history or a whole image to answer a fixed question. Manifest and signature revalidation is bounded; HTTP range reads go directly into staging; journal recovery reads exactly the covered prefix; publication streams sectors; and delta bases are capped by the signed 52-train window. These are semantic constraints of the update design, not tuning constants measured after the fact.
        """#)
    }
}

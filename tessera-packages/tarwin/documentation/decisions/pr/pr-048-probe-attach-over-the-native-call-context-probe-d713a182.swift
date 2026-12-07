import DocKit

/// DocKit conversion of `PR-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-048 — Probe.attach over the native call context (probe-kernel, TarwinProbeKernel) takes the…", path: "tarwin/decisions/pr/pr-048-probe-attach-over-the-native-call-context-probe-d713a182")
enum DecisionPR048ProbeAttachOverTheNativeCallD713A182 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Probe.attach` over the native call context (`probe-kernel`, `TarwinProbeKernel`) takes the seven words LibTessera sends: the `Probe` resource handle, the hook family, the hook point, the address and length of the image, and the address and count of the map handle names. The image buffer is the canonical ELF image immediately followed by its 3,373-byte detached signature (PR-018). The kernel copies the buffer once into the probe's own image slot and decides the signature over that copy before parsing a byte of it; what it later enters is that same copy. The resource handle is checked type first, then for `Inspect`, then against the registered `Probe` resource. Refusals: `invalidArgument` for an unknown family, point, or family/point pair, more than 64 maps, one map named twice, unreadable caller memory, or an image that is not a canonical probe of this kernel, train and point with exactly these maps; `accessDenied` for a handle that is not the `Probe` resource or an image the device key did not sign; `alreadyExists` when the point has a probe, attached or still draining; `busy` when the signature workspace is in use; `limit` when no probe object or handle slot is free or the image is larger than a slot. The new handle carries `Duplicate`, `Transfer` and `Inspect`, the Probe object's maximum rights.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 names the requirements but not the wire. One buffer keeps the image and its signature inseparable across the copy, so there is no window in which user space can change the bytes between the check and the use. Type before rights is section 9.3.2.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 381, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

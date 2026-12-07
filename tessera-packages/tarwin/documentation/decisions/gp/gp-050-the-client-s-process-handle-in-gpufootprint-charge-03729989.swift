import DocKit

/// DocKit conversion of `GP-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-050 — The client's Process handle in GpuFootprint.charge…", path: "tarwin/decisions/gp/gp-050-the-client-s-process-handle-in-gpufootprint-charge-03729989")
enum DecisionGP050TheClientSProcessHandleIn03729989 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The client's `Process` handle in `GpuFootprint.charge` (`tarwin-gpu/Sources/TarwinGPU/Memory.swift`) and in `DoorbellMappings.grant` (`tarwin-device/Sources/TarwinDevice/DoorbellMappings.swift`, reached from `MmioRange.grantDoorbell`) is resolved with no required right. TW-037 excludes `Manage` and `Inspect` and names no other right, and any right asked for would be one DeviceKit must then hand every GPU driver over its clients. What the kernel checks instead is identity: the name is a live handle of the calling driver, the object is a `Process`, for a charge it is the process whose ledger is charged and which is not exiting, and for a doorbell the caller is the driver that holds the slot and presents the range with `Map` and `Manage`. A handle with no rights at all therefore charges and receives a doorbell; a handle to another process, a closed name or a handle of another kind does not.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 22.1 rule 2 and 22.3 with TW-037 say the handle "names the client and gives the driver no authority over it" and that the kernel requires neither `Manage` nor `Inspect`; open question 17 of `spec-audit.md` asked which right, if any, replaces `Manage`. Both paths had asked for `Manage`, which a handle passed by DeviceKit never carries, so no real driver could have charged or granted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2531, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

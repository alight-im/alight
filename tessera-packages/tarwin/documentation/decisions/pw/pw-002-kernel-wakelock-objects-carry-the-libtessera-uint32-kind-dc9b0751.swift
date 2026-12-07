import DocKit

/// DocKit conversion of `PW-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-002 — Kernel WakeLock objects carry the LibTessera UInt32 kind, resolved process…", path: "tarwin/decisions/pw/pw-002-kernel-wakelock-objects-carry-the-libtessera-uint32-kind-dc9b0751")
enum DecisionPW002KernelWakelockObjectsCarryTheLibtesseraDC9B0751 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel WakeLock objects carry the LibTessera UInt32 kind, resolved process, system/device scope, an inline copy of the bounded audit reason and an absolute Boot-time deadline. The power service converts the API's relative timeout and zero-means-default policy before creation; a CPU kind without a finite deadline is invalid. Expiry and policy revocation end the power assertion immediately and transition the object to `.expired` or `.revoked`, but the object remains until its last handle closes so PEER_CLOSED and Object.info have a live object to describe; final close recycles the fixed slot. The attributed process is acquisition/audit evidence, not close authority: WakeLock handles follow the ordinary transferable capability object lifetime, and the object layer calls final close after the last handle in every process. Device scope is exact: it gates that subsystem's slot transition, while only system scope gates system admission.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §18.2 requires timeout caps, an audit reason, policy revocation with PEER_CLOSED/Object.info evidence and process attribution but does not specify the kernel representation or when service policy is resolved. Absolute Boot time keeps expiry independent of UTC adjustment and Monotonic suspension, resolving defaults in the power service keeps the kernel mechanism free of tunable policy, and separating assertion lifetime from object lifetime is required by Tarwin's rule that objects are destroyed only when their last reference goes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1096, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

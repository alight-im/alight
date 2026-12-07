import DocKit

/// DocKit conversion of `PD-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-056 — drivers/scmi speaks SCMI over the shared memory transport with one agent-to-platform…", path: "tarwin/decisions/pd/pd-056-drivers-scmi-speaks-scmi-over-the-shared-memory-ec3e3b89")
enum DecisionPD056DriversScmiSpeaksScmiOverTheEC3E3B89 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `drivers/scmi` speaks SCMI over the shared memory transport with one agent-to-platform channel and synchronous commands only. The doorbell is the environment's (`SCMIDoorbell`): a mailbox register or a call into firmware through `DeviceSlot.firmwareCall`, whose scalar arguments fit it (DV-016). The platform is given 100 ms to answer unless firmware says otherwise (`arm,max-rx-timeout-ms`), a busy platform is asked again three times, and after a command that was never answered nothing is written until the platform hands the area back. A power domain or reset the platform changes only after answering is `unsupported`; notifications are not used, so a clock or domain something else changes is read from the platform each time it is asked and never cached. Suspending the driver only stops commands: the platform keeps what it was asked. No emulator here implements SCMI, so the evidence is `SCMISimulation`, written from Arm DEN 0056.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 19.2 names SCMI messages as a firmware service without a transport; DeviceKit.md 14.3 names `Mailbox` without operations. Delayed responses and notifications need the platform-to-agent channel and an asynchronous family contract that PD-055 does not have; a caller of `PowerControl` expects the resource changed on return. Writing into an area the platform still holds would corrupt the command in flight or let a late answer pass for the next command's.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2507, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

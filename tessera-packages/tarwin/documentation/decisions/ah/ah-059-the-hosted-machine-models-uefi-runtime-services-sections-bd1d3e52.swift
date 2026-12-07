import DocKit

/// DocKit conversion of `AH-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-059 — The hosted machine models UEFI runtime services (sections 4.2, 5.2, 6.6…", path: "tarwin/decisions/ah/ah-059-the-hosted-machine-models-uefi-runtime-services-sections-bd1d3e52")
enum DecisionAH059TheHostedMachineModelsUefiRuntimeBD1D3E52 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted machine models UEFI runtime services (sections 4.2, 5.2, 6.6; `RuntimeServices.swift`) as firmware of the reset domain, installed with `installRuntimeServices`; a platform without it has none, as a SoC boot chain has none. Semantics follow UEFI 2.9 section 8: after `exitBootServices` only runtime-access variables are visible and only non-volatile runtime ones writable; volatile variables, variable locks, the wake-up time and the virtual address map end at a platform reset and outlive a soft reboot; services the properties table leaves out answer unsupported at run time only. A second call while one is in the firmware answers a device error and is counted, except `resetSystem`. A non-volatile write spends firmware time on the calling CPU. Authenticated variables take a write whose HMAC-SHA256 under an enrolled key verifies and whose timestamp is strictly newer (appends exempt), in place of PKCS#7 signatures. `SetTime` refuses a time before 1970 or past what 64 bits of nanoseconds hold. Shutdown and platform-specific resets are recorded as cold resets. A capsule kept across reset is processed only by the configured reset kind (warm by default) and otherwise lost; results are left in `CapsuleNNNN` and `CapsuleLast`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names UEFI runtime services among firmware interfaces (4.2) and hands the kernel the system table (5.2, A.1) but leaves their behavior to UEFI; a kernel's variable, time and capsule callers need a firmware that refuses what real firmware refuses, including reentry and a failing store, to be tested on the host. The hosted clock counts nanoseconds from 1970 in 64 bits, and the machine has only warm and cold resets. An HMAC keeps the port free of a certificate parser while still exercising key enrolment, replay and tamper refusal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2067, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

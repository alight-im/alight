import DocKit

/// Landed Tarwin evidence supplement for 17986–18014.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2287-2335.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 17986–18014", path: "tarwin/coverage/sequences-17986-18014")
enum CoverageSequence17986To18014 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 17986–18014").docHeading(1).tocID("landed-evidence-supplement-sequences-17986-18014").docAttribute("tarwin.coverage.sequence", "17986-18014").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2287")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "17986-18014").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2289-2291")

        DocMarkdown(#"""
        Boot and platform evidence: aarch64 PSCI mechanism admission binds its complete firmware evidence to the immutable handoff memory ownership map before the mechanism artifact exists (BO-135): on the device-tree path the complete tree extent is bound with the inventory binding's exact evidence, and on the fixed-ACPI-table path the binder rewalks every descriptor over the RSDP, XSDT and fixed table, so allocator overlap or missing non-allocator backing of the FADT is exact per-table evidence rather than a coverage question. The root platform gate wires the x64 supervisor protection-key probe in beside the user-copy and control-flow probes: one keyed supervisor leaf, IA32_PKRS write/access-disable enforcement and the gated writer's exact key-opening preservation execute through the real exception-entry and frame-return objects, with a processor model without PKS reporting the probe's own bounded absence marker rather than failing. The probe's refused-write verification is corrected so the key returns to write-disable before proving both refused writes stored nothing, because access-disable closes the verification read itself.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17986-18014").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2293-2308")

        DocMarkdown(#"""
        Memory, IPC and user-mode execution: swap backing handoff composition joins tarwin-mm's owner-aware compressed-to-swap conversion with the virt director's swap-out backing-transfer machine, so no fault may newly publish a translation of the compressed block once conversion begins, every published consumer is proven gone in fixed bounded revocation quanta, and completion or cancellation finishes exactly the transfer whose mutation was attempted. The blocking large call's start is never wrapped in the memory manager's sleeping serialization because it may direct-switch; reply collection and call cleanup remain serialized memory work and the caller's park is never serialized. The LibTessera target probe exercises ring-backed ports whose rings live in the process's own pinned memory-object frames, so the process reads its completions without a kernel entry. The hosted conformance registry gains exact IPC limit cases for the power-of-two ring-entry range, the 65,536-byte channel message maximum and the 64-handle message maximum, each with exact boundary acceptance and refusal plus simultaneous boundary writers on separate hosted processors.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17986-18014").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2310-2326")

        DocMarkdown(#"""
        Power and diagnostics: an unanswered device-power request is observable in the kernel log at the exact supervision boundary (PW-151): `DeviceSleepLogLink` writes the §28.1 `deviceUnanswered` entry from the exact request before forwarding the same invocation to the DeviceKit supervisor link, samples the Monotonic clock only after the log-list fast path says the entry is recorded, and never lets a full or busy log delay supervision.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17986-18014").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2328-2334")
    }
}

import DocKit

/// DocKit conversion of `PW-114` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-114 — §26.2 makes interrupts of wake-capable devices, wake timers and matching network…", path: "tarwin/decisions/pw/pw-114-26-2-makes-interrupts-of-wake-capable-devices-1049d442")
enum DecisionPW114262MakesInterruptsOfWake1049D442 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        §26.2 makes interrupts of wake-capable devices, wake timers and matching network packets wake sources, and DeviceKit.md section 16.4 has drivers declare the events while the power service decides which are armed. Six calls on the `Power` resource carry that in bank `0x10940` of the train-private index (a bank of its own so the earlier power numbers never move): `Power.wakeSources(power, version, cursor, address, bytes)` writes a paged oldest-first view; `Power.registerWakeSource(power, owner, device, kind, patternAddress)` registers a declaration; `Power.unregisterWakeSource(power, owner, source)` removes it while the machine runs; `Power.setWakeSourceEnabled(power, owner, source, enabled)` is the owner-side enable; `Power.selectWakeSource(power, source, selected)` is the service's wake selection; and `Power.readWakeSourcePattern(power, source, address)` exports a network pattern. Kind is 0 interrupt, 1 timer, 2 network pattern. A version-1 wake-source record is 48 little-endian bytes: source, owner, device, kind, flags (bit 0 owner-enabled, bit 1 service-selected), pattern offset and pattern byte count. A version-1 pattern record is a fixed 288 bytes: version, offset, byte count, zero reserved word, 128 data bytes and 128 mask bytes, so x64's six-word call limit is met without variable-size kernel parsing. The machine requirement `powerRegisterWakeSource` is the integration boundary that proves the named owner and device against DeviceKit and the process table and invokes the registration closure inside the composition serialization that makes process-exit cleanup atomic with admission; it fails closed until a composition implements it. `KernelWakeSourceSpace` owns the pinned registry; process teardown drops the owner's registrations, and changes to an armed registration are `BadState`. Errors otherwise follow the earlier power banks: `InvalidArgument` for malformed words, versions, buffers or patterns; `WrongType` for a pattern read of a non-pattern source; `AccessDenied` for the wrong resource or an inadmissible owner/device; `NotFound` for a missing or wrongly-owned source; `NoMemory` when the fixed table is full. Measured through the real handle tables and resource directory: every call holds level from 24 to 4,096 registry slots.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The registry and policy operations already existed, but the power service had no numbered way to declare, inspect, enable or select a source. Registration is attributed to the owner rather than always to the power service because §26.2 and the registry require exact process attribution and process teardown must rescind a dead driver's declarations. The machine checks admission because the power resource holder supplies the owner and device but is not evidence that the driver is bound to a wake-capable device; passing registration into that machine decision keeps a process that exits concurrent with admission from escaping teardown. A paged listing follows the registry's live list, so reading page N+1 never scans page N or empty capacity.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Direct driver calls without the power service (rejected: DeviceKit.md has drivers declare events to the power service, and the service is the one client that knows the declaration). Trusting the service's owner/device words without a machine answer (rejected: a compromised or mistaken service could attribute wake events to another process or arm a device that is not wake-capable). Inline pattern bytes in every listing record (rejected: 288 bytes a source would make a 16-record page needlessly large; the pattern is needed only when the service inspects or reconstructs one). A shared bank with the frequency call (rejected: the index sorts within a bank, so existing numbers would move).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2704, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}

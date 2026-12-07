import DocKit

/// DocKit conversion of `AH-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-074 — TarwinArchHostedMachine depends on kcore alone, so its firmware models have the members…", path: "tarwin/decisions/ah/ah-074-tarwinarchhostedmachine-depends-on-kcore-alone-so-its-378ce317")
enum DecisionAH074TarwinarchhostedmachineDependsOnKcoreAloneSo378CE317 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinArchHostedMachine` depends on kcore alone, so its firmware models have the members of other kernel packages' port protocols without conforming to them, and those packages' code had never run against them. The conformances live in a nested package, `tarwin-arch-hosted/kernel-ports`, one target per kernel package, which depends on the hosted port and on that package; the hosted port itself keeps its single dependency. (1) `TarwinArchHostedTrace`: `HostedErrorStoreAccess` is tarwin-trace's `ErstPlatform`, and `HostedPanicStores` is the two places section 28.4 rule 2 names on one machine, its reset domain's reserved region and tarwin-trace's `ErstStore` over the platform's store. `capture` writes the region first and mirrors the committed record; `collect` hands the archive the region's record and then the store's, so after a warm reset the same record is handed over twice and the archive's key must make them one. A store that is absent, unmappable or whose table tarwin-trace refuses is no store, never an error. (2) `TarwinArchHostedTime`: `HostedACPITables` is tarwin-time's `FirmwareTableMemory` and `HostedPlatformTimerBus` its `PlatformTimerBus`; `HostedMachine.calibrateBootCounter(tables:bus:policy:)` is section 17.1's calibration with the references the tables name, and treats the machine's advertised frequency as an exact report, as a device tree's or a CPUID leaf's is. A machine with no tables has no reference on this path. (3) `TarwinArchHostedSecurity`: `HostedProtectionKey` is tarwin-security's `ProtectionKeyHardware`, and `HostedKeyedProtectedData` is its `KernelProtectedData` over `HostedKeyedMemory` pages under one key. tarwin-security's `KeyedProtectedMemoryPort` stores through the run's one mapping and relies on hardware to refuse a store under a closed key; the hosted machine refuses in `HostedKeyedMemory.store` and hands out only a read-only view, so the hosted port (`HostedKeyedProtectedPort`) keeps that port's open, close and one-page bookkeeping and stores through the memory. A CPU holds every key open when it comes online; it closes the key with `closeKeyOnThisCPU()` before it first reads protected data, and its first store closes it in any case.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34 wants the code that runs on hardware exercised by the conformance tests; a restated interpreter in a test proves only that the two restatements agree. A nested package keeps the dependency direction of every `<package>/hosted` join (toward the hosted port) while letting the port's owner hold the conformances for protocols several packages would otherwise each declare. Region first, then store, is the order section 28.4 gives, and handing over both copies rather than comparing them keeps collection free of a second buffer on the boot path. The keyed port is separate from tarwin-security's generic one because a host process has no supervisor protection key to put a raw pointer under; refusing in the model keeps a wild store a counted fault rather than a host crash. `PanicStoresTests`, `ReferenceTimerTests` and `KeyedProtectedDataTests` cover it, with the benchmarks `testBenchmarkCaptureAndCollection`, `testBenchmarkBootCalibration` and `testBenchmarkKeyedStoreCostDoesNotGrowWithTheTables`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2082, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

import DocKit

/// DocKit conversion of `LD-149` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-149 — ProcessLateTLS (tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/LateThreadTLS.swi…", path: "tarwin/decisions/ld/ld-149-processlatetls-tarwin-loader-loader-memory-sources-b90f0b47")
enum DecisionLD149ProcesslatetlsTarwinLoaderLoaderMemorySourcesB90F0B47 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ProcessLateTLS` (`tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/LateThreadTLS.swift`) is the production form of late-loaded static-TLS initialization for a process image. It reads the relocated template from the process's written copy-on-write image object (the same post-binding source `ProcessMainThreadArea` uses), never from staging, which is zero again after a load. Destinations are the kernel's trusted list of existing thread pointers; user memory is written only through a `LateTLSUserWriter`, one bounded chunk at a time, so the architecture's fault-recoverable user-copy path owns access control and faults. `ProcessImageProvider` and `ImageLoadKernel` expose the operation because the kernel owns the process's thread registry (held stable against creation and destruction), quiescing and copy path. The installer calls it after binding and final protections are in place, before publishing the staged `StaticTLSLayout`; a false answer unloads the just-loaded image, unplaces it and reports `threadInitialization`, leaving the layout unpublished. Validation uses caller-pinned ordinal storage exactly as LD-148 does, proves control blocks and destination blocks nonoverlapping in ordered passes, and costs O(count log count); copying prepares each bounded chunk once and writes it to every thread before advancing, so image-object reads are per chunk rather than per thread.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA.md section 19.2 requires a late-loaded template in threads that already exist, but LD-148's raw initializer operates on one contiguous relocated image and direct writable destinations. Neither fact holds in the memory composition: the relocated image lives in per-process copy-on-write objects after staging is erased, and thread memory is user memory the kernel must not dereference directly. Keeping those facts behind the writer boundary preserves the kernel profile while making integration with the real thread registry a linking exercise. Publishing only after every block is initialized is required by the layout type's own contract and prevents partially written surplus from ever being observable as TLS. Tests `ProcessImageInstallTests/testALateImageInitializesTLSInEveryExistingThreadBeforePublishingIt` and `testALateTLSWriteFailureUnloadsTheImageAndLeavesTheLayoutUnpublished` and `testLateTLSInitializationRefusesOverlappingThreadMemoryBeforeWriting`; scale benchmark `ProcessImageInstallBenchmarks/testLateTLSInitializationCostIsOrderedNotQuadraticInTheThreads`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2750, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

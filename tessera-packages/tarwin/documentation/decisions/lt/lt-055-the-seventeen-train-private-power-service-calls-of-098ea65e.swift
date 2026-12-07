import DocKit

/// DocKit conversion of `LT-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-055 — The seventeen train-private power-service calls of PW-110 through PW-116 are exposed…", path: "tarwin/decisions/lt/lt-055-the-seventeen-train-private-power-service-calls-of-098ea65e")
enum DecisionLT055TheSeventeenTrainPrivatePowerService098EA65E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The seventeen train-private power-service calls of PW-110 through PW-116 are exposed from `LibTesseraNative` as methods on `LibTessera` (`PowerService.swift`), separate from the application-facing `Power.read`, wake-lock and wake-scheduling API of `Power.swift`. Listing calls take caller-owned output buffers and answer typed pages whose records are decoded lazily from the bytes the kernel wrote; fixed records are decoded strictly, with malformed enumerants, reserved flags, impossible scopes or lengths refused as `BadState`. A network wake pattern keeps its significant bytes and mask in fixed inline storage and the register/read calls use a 288-byte inline scratch record rather than the 256-byte generic record scratch. Argument validation that section 26 defines before any service behavior (nonzero handles and owners, rising thermal thresholds, a present pattern exactly for network-pattern sources, and the documented zero exclusions) is performed in the library before entry; the kernel remains the authority for entitlement and object state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 9.4 and 26 define the kernel calls and wire records but not LibTessera's Swift shapes. Caller-owned buffers and lazy decoding preserve the profile's no-allocation rule and let a service choose how much of a page to inspect; fixed inline storage avoids arrays while preserving value semantics. Local validation keeps malformed requests deterministic across ISAs and never weakens the kernel's checks. Tests `PowerServiceKernelTests` run every method through the production `PowerServiceCalls` decoder on aarch64, x64 and rv64 argument passing, including listing pages, thermal state packing, detail-carrying polling refusals, the network-pattern round trip, energy accounts and shutdown outcomes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2839, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}

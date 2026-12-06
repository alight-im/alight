import Foundation

// Platform-composition, train-integrity and observability cases are finite
// behavioral observations too. They must not pass on a bare result row: a
// train boundary that was never exercised, a layer audit that stopped early,
// or a trace capture that only printed prose is indistinguishable from a
// fixture unless its case certifies completion in the same strict vocabulary
// as the other §34.1 behavior suites.
private let platformBehaviorKeys = [
  "platform.driver-boundary",
  "platform.completion-rings",
  "platform.no-loadable-modules",
]

private let trainBehaviorKeys = [
  "train.native-abi",
  "train.driver-window",
  "train.bib-window",
  "train.limits",
  "train.diagnostics",
  "train.kernel-profile",
  "train.layers",
  "train.hv-version",
  "train.changelog",
  "train.decisions",
  "train.external-contracts",
]

private let traceBehaviorKeys = [
  "trace.log-filter-ring",
  "trace.perfetto",
  "trace.counters-ownership",
  "trace.panic-warm-reset",
  "trace.debug-only",
  "trace.per-cpu-events",
  "trace.user-ring",
  "trace.monotonic",
  "trace.counter-callchains",
  "trace.crash-report",
  "trace.debug-dump",
  "trace.stop-all",
  "trace.release-no-debugger",
]

let platformBehaviorNames = Dictionary(
  uniqueKeysWithValues: platformBehaviorKeys.map {
    ($0, keySuffixBehavior($0, prefix: "platform."))
  })

let trainBehaviorNames = Dictionary(
  uniqueKeysWithValues: trainBehaviorKeys.map {
    ($0, keySuffixBehavior($0, prefix: "train."))
  })

let traceBehaviorNames = Dictionary(
  uniqueKeysWithValues: traceBehaviorKeys.map {
    ($0, keySuffixBehavior($0, prefix: "trace."))
  })

func platformCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: platformBehaviorNames, rowKind: "platform-behavior",
    health: "tarwin-platform-health")
}

func trainCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: trainBehaviorNames, rowKind: "train-behavior",
    health: "tarwin-train-health")
}

func traceCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: traceBehaviorNames, rowKind: "trace-behavior",
    health: "tarwin-trace-health")
}

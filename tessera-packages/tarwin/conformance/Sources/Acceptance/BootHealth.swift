import Foundation

// The independently required behaviour groups of the on-target A/B fallback
// case. The guest executes many individual observations inside each group;
// these rows bind completion and the observed outcome of the group itself to
// the collection, architecture and build. An incomplete group is absent
// evidence, never a failure of the kernel mechanism it did not finish.
let bootABFallbackBehaviors = [
  "fallback-countdown-and-confirmation",
  "exhaustion-recovery-and-refusal-charge",
  "power-loss-write-atomicity",
  "damage-rejection",
]

func bootABFallbackCoverageHealth(root: String, ref: Reference, collection: UUID) -> CoverageHealth? {
  behaviorCoverageHealth(
    root: root, ref: ref, key: "boot.ab-fallback", collection: collection,
    rowKind: "boot-ab-fallback",
    header: "tarwin-boot-ab-fallback-health\tv1\t26.11.1",
    terminator: "end\ttarwin-boot-ab-fallback-health",
    behaviors: bootABFallbackBehaviors)
}

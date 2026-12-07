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
  catalogBehaviorCoverageHealth(
    root: root, ref: ref, key: "boot.ab-fallback", collection: collection)
}

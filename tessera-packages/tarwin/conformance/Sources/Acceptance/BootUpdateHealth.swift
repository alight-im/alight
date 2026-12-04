import Foundation

// The behavior row each Boot-and-update case other than A/B fallback owes.
// A/B fallback has independent behaviors and its own health record; these
// cases each certify one finite sequence of observations.
let bootUpdateBehaviorNames = [
  "boot.rollback": "rollback-protection",
  "boot.recovery": "recovery",
  "boot.soft-reboot": "soft-reboot",
  "boot.live-update": "live-update",
]

func bootUpdateCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  guard let behavior = bootUpdateBehaviorNames[key] else { return nil }
  return behaviorCoverageHealth(
    root: root, ref: ref, key: key, collection: collection,
    rowKind: "boot-update-behavior",
    header: "tarwin-boot-update-health\tv1\t26.11.1",
    terminator: "end\ttarwin-boot-update-health",
    behaviors: [behavior])
}

import Foundation

// The behavior row each on-target Security case owes. The row certifies that
// the case's complete finite sequence of admission observations ran and
// whether every observation held.
let securityBehaviorNames = [
  "security.control-flow": "return-oriented-and-jump-oriented-attacks",
  "security.shadow-stack": "shadow-stack-violation",
  "security.user-memory": "user-memory-access-from-kernel",
  "security.gated-writer": "page-table-tampering-through-gated-writer",
  "security.speculation-cpu-model": "speculative-execution-per-cpu-model",
  "security.capability-only": "capability-only",
  "security.measured-firmware": "measured-firmware",
  "security.cpu-admission": "cpu-admission",
  "security.return-control-flow": "return-control-flow-enforcement",
  "security.indirect-control-flow": "indirect-control-flow-enforcement",
  "security.code-pointer-integrity": "code-pointer-substitution",
  "security.attestation-challenge": "attestation-challenge",
  "security.key-isolation": "key-isolation",
]

func securityCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  guard let behavior = securityBehaviorNames[key] else { return nil }
  return behaviorCoverageHealth(
    root: root, ref: ref, key: key, collection: collection,
    rowKind: "security-behavior",
    header: "tarwin-security-health\tv1\t26.11.1",
    terminator: "end\ttarwin-security-health",
    behaviors: [behavior])
}

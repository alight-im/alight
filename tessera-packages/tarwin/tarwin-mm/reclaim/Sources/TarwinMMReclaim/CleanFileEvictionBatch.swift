import TarwinMM

// Clean-file eviction execution in depth. `evictCleanFilePage` is tarwin-mm's
// indexed one-page mechanism: it already revokes translations before dropping
// exactly one clean unpinned lease and rotates a refused candidate behind the
// others. The pressure ladder, however, assigns a number of pages to the
// clean-file rung. This executor turns that assignment into a bounded loop
// whose cost is the pages it evicts, while making the two stopping states
// explicit: no indexed candidate remains, or the candidate class is present
// but the mechanism could not evict from it in this pass.
//
// The distinction matters under pressure. Calling the mechanism repeatedly
// after a refusal would rescan the same rotating candidate list and make one
// pass cost reclamation history rather than produced memory; treating an
// empty list as a refusal would conversely suppress later compression even
// though this rung is simply empty. Neither confusion is part of the ladder.

/// What one clean-file eviction batch did. Counts are pages, not objects:
/// every successful mechanism invocation drops one file-cache lease. The
/// candidate counts are exact indexed-class membership before and after the
/// batch, supplied for availability snapshots and scale evidence.
public struct CleanFileEvictionBatchReport: Equatable, Sendable {
  /// Calls made into the one-page mechanism, including the final refusing
  /// call when the batch stopped blocked.
  public var invocations: UInt64 = 0
  /// Clean file-cache pages whose leases were dropped after revocation.
  public var evicted: UInt64 = 0
  /// Indexed candidates present when the batch began.
  public var candidatesBefore: UInt64 = 0
  /// Indexed candidates present when it ended.
  public var candidatesAfter: UInt64 = 0
  /// No clean unpinned lease remained in the indexed candidate class.
  public var exhaustedCandidates: Bool = false
  /// Candidates existed but eviction could not produce one in this pass. The
  /// mechanism may have lacked its pager release closure or had every
  /// candidate's translation revocation refused. Immediate repetition would
  /// scan that same class again without new evidence.
  public var blocked: Bool = false

  public init() {}
}

/// Execute the clean-file rung for at most `pages` produced pages. There is
/// no separate small batch cap: unlike compression and swap, eviction copies
/// no page contents, and the pass's plan assignment is already the bound.
/// Each successful unit pays one indexed candidate, one scoped translation
/// revocation and one pager release; unrelated object and file history is
/// never scanned.
///
/// A successful evicted page leaves a file-backed hole. A later fault repins
/// the cache page through the pager, so this rung reclaims memory without
/// fabricating or losing file contents. Dirty leases are not candidates and
/// therefore never reach the release closure from this path.
public func executeCleanFileEvictionBatch(
  space: borrowing MemoryObjectSpace,
  pages: UInt64,
  unpinFilePage: FilePageUnpin?,
  revokeTranslations: PageTranslationRevoke
) -> CleanFileEvictionBatchReport {
  var report = CleanFileEvictionBatchReport()
  report.candidatesBefore = UInt64(space.cleanFileReclaimCandidateCount())
  while report.evicted < pages {
    if space.cleanFileReclaimCandidateCount() == 0 {
      report.exhaustedCandidates = true
      break
    }
    report.invocations += 1
    if space.evictCleanFilePage(
      unpinFilePage: unpinFilePage, revokeTranslations: revokeTranslations)
    {
      report.evicted += 1
    } else {
      report.blocked = true
      break
    }
  }
  if pages == 0 && report.candidatesBefore == 0 {
    report.exhaustedCandidates = true
  }
  report.candidatesAfter = UInt64(space.cleanFileReclaimCandidateCount())
  return report
}

/// True when another batch may immediately have useful work: this batch met
/// the whole assignment, candidates remain indexed, and it did not stop at a
/// refusal. A blocked batch needs changed translation or pager state before
/// retrying; re-entering it now would scan the same rotating candidate class.
public func cleanFileEvictionWorkRemains(
  _ report: CleanFileEvictionBatchReport, budget: UInt64
) -> Bool {
  budget != 0 && report.evicted == budget && !report.blocked && report.candidatesAfter != 0
}

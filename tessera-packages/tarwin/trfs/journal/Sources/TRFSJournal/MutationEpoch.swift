/// The epoch to which a mutable mapping or writeback reference is bound.
///
/// TRFS forbids binding a mutable writer merely to a root digest: the same
/// digest can later be republished as a fork, and a failed flush can leave a
/// writer uncertain about which generation media holds. The mount token and
/// anchor generation together distinguish those cases. A token is small,
/// comparable in constant time and carries no authority by itself; it is only
/// the journal's proof that the caller established the mapping against this
/// exact mount incarnation and publication generation.
public struct TRFSJournalMutationEpoch: Equatable {
  public let mount: UInt64
  public let generation: UInt64

  public init(mount: UInt64, generation: UInt64) {
    self.mount = mount
    self.generation = generation
  }
}

extension TRFSJournalCommitter {
  /// The epoch a caller may bind new mutable mappings to. It changes on every
  /// successful publication, including a fork that republishes a byte-for-byte
  /// old head, and it is invalid across recovery because recovery creates a
  /// new committer with a new mount token.
  public var mutationEpoch: TRFSJournalMutationEpoch? {
    guard let generation = anchor?.generation else { return nil }
    return TRFSJournalMutationEpoch(mount: mount, generation: generation)
  }

  /// Whether writeback state created under `epoch` still names this writer.
  /// Successful publication deliberately invalidates the previous epoch: the
  /// pager must re-establish the mapping against the new anchor before any
  /// later dirty-state transition. A fenced writer admits no ordinary mutation
  /// epoch at all; only the committed-reserved-extent exception remains.
  public func admitsMutationEpoch(_ epoch: TRFSJournalMutationEpoch) -> Bool {
    !fenced && epoch.mount == mount && epoch.generation == anchor?.generation
  }
}

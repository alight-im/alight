import Foundation
import Logging

/// The current consensus role of one replication member.
public enum ReplicationRole: Sendable, Equatable {
  /// Follows the current leader or waits for an election timeout.
  case follower
  /// Requests votes for a new term.
  case candidate
  /// Appends entries and advances commit after a majority acknowledges them.
  case leader
}

/// One message addressed to a specific replication peer.
public struct PeerMessage: Sendable {
  /// Destination member id.
  public var member: String
  /// Protocol message to send over the application's transport.
  public var message: ReplicationMessage
}

/// A visible event after a replicated log entry is applied locally.
public enum ReplicationEvent: Sendable {
  /// An entry was applied to the database of record. Its writes are in the
  /// database; its notes are opaque values for the application.
  case applied(ReplicationEntry)
  /// A leader's snapshot replaced the database of record up to this index.
  /// No entries were applied one by one, so readers must refresh everything.
  case installed(index: Number)
  /// This member became the leader for the term.
  case becameLeader(term: Number)
  /// A newer or same-term leader took control from this member.
  case followedLeader(id: String, term: Number)
  /// A forwarded mutation completed or failed at the known leader.
  case forwarded(index: Number?, failure: String?)
}

/// The immediate disposition of an application batch submitted to a member.
public enum ReplicationSubmission: Sendable {
  /// The local leader appended the entry at this index.
  case appended(Number)
  /// The batch was forwarded to the known leader.
  case forwarding(to: String)
  /// No leader is currently known.
  case unavailable
}

/// Timings used by the transport-independent consensus state machine.
public enum ReplicationTuning {
  /// Minimum interval between leader heartbeats.
  public static let heartbeat: Duration = .milliseconds(250)
  /// Heartbeat interval expressed in seconds for Foundation date arithmetic.
  public static let heartbeatSeconds = 0.25
  /// Base election timeout; followers randomize between one and two times it.
  public static let election: Duration = .milliseconds(1_500)
  /// Base election timeout expressed in seconds for Foundation date arithmetic.
  public static let electionSeconds = 1.5
  /// Largest key-plus-value content one snapshot piece carries, unless one
  /// pair alone is larger. The piece format counts pairs in its offset; this
  /// byte budget bounds the wire frame and scan memory instead.
  static let snapshotChunkBytes = 256 * 1_024
  /// Largest stored key-plus-value content one append carries, unless one
  /// entry alone is larger. Entries are atomic, so the budget bounds the frame
  /// without splitting an indivisible batch.
  static let appendChunkBytes = 256 * 1_024
}

/// How much of its applied history a member's replication log keeps.
public struct ReplicationLogRetention: Sendable, Equatable {
  /// Applied entries kept past the compaction point, so a follower a little
  /// behind catches up from the log instead of a snapshot.
  public var retainedAppliedEntries: UInt64
  /// Most entries one compaction drops, so trimming a long log never holds
  /// the node for one huge batch; later rounds continue where it stopped.
  public var compactionStep: UInt64

  public init(retainedAppliedEntries: UInt64, compactionStep: UInt64) {
    self.retainedAppliedEntries = retainedAppliedEntries
    self.compactionStep = max(1, compactionStep)
  }

  public static let standard = ReplicationLogRetention(retainedAppliedEntries: 1_024, compactionStep: 4_096)
}

/// A single-member and Raft-style multi-member replication engine.
///
/// The engine owns the separate durable replication log but not a socket. The
/// application calls `tick` on its event loop, sends the returned peer messages,
/// and passes responses to `receive`. Durable term/vote state is synced before
/// votes are sent; entries are written before append acknowledgements; and the
/// main database applies each committed entry together with its applied index.
public actor ReplicationNode {
  private let group: Group
  private let database: Database
  nonisolated let log: ReplicationLog
  private let writeAppliedBatch: @Sendable (WriteBatch) async throws -> Void
  private let logger = Logger(label: "kwiftdb.replication")
  private var started = false
  private var role: ReplicationRole = .follower
  private var term = Number.zero
  private var vote: String?
  private var snapshot: ReplicationSnapshot?
  private let logRetention: ReplicationLogRetention
  private var members: [Member]
  private var knownLeader: String?
  private var leadershipTransfer: (target: String, term: Number, until: Date)?
  private var lastIndex = Number.zero
  private var commitIndex = Number.zero
  private var appliedIndex = Number.zero
  private var applyingEntries = false
  private var applyRetry: (after: Date, delay: TimeInterval)?
  private var electionDeadline = Date.distantFuture
  private var lastHeartbeat = Date.distantPast
  /// The term this member leads and the index of the entry it appended on
  /// winning it: every entry from there on is of that term, so a heartbeat
  /// can name a follower's matched entry and its term without reading the
  /// log (``heartbeat(at:)``).
  private var leadership: (term: Number, firstIndex: Number)?
  private var votes: Set<String> = []
  /// The members granting this member's pre-vote for `term`, while it asks.
  private var preVotes: (term: Number, granted: Set<String>)?
  /// When this member last heard from a leader of its term: within an
  /// election timeout of it, the member refuses pre-votes and votes that
  /// would depose that leader.
  private var leaderContact = Date.distantPast
  /// When this member last became leader (check-quorum's grace).
  private var leaderSince = Date.distantPast
  private var nextIndex: [String: Number] = [:]
  private var matchIndex: [String: Number] = [:]
  private var lastHeard: [String: Date] = [:]
  private var leaderLive: [String] = []
  private var pendingForwarders: [Number: [String]] = [:]
  private var outgoing: [PeerMessage] = []
  private var events: [ReplicationEvent] = []
  private var installBuffer: SnapshotBuffer?
  private var majority: Int { members.count / 2 + 1 }

  /// Opens the primary database and this member's dedicated replication directory.
  /// - Parameter logRetention: how much applied history the log keeps.
  public init(
    group: Group, database: Database, replicationDirectory: URL, logRetention: ReplicationLogRetention = .standard
  ) throws {
    try self.init(group: group, database: database, replicationDirectory: replicationDirectory, logRetention: logRetention) { batch in
      try await database.writeBatch(batch)
    }
  }

  init(
    group: Group, database: Database, replicationDirectory: URL, logRetention: ReplicationLogRetention = .standard,
    writeAppliedBatch: @escaping @Sendable (WriteBatch) async throws -> Void
  ) throws {
    self.logRetention = logRetention
    self.group = group
    self.database = database
    self.writeAppliedBatch = writeAppliedBatch
    log = try ReplicationLog(directory: replicationDirectory)
    members = group.members
  }

  /// Recovers local state and establishes the initial follower or single-member leader.
  public func start(at date: Date = Date()) async throws {
    guard !started else { return }
    let state = try await log.state()
    term = state.term
    vote = state.vote
    snapshot = state.snapshot
    if let snapshot { members = snapshot.members }
    // The log stores its tip in the same durable batches that append,
    // truncate or compact entries. Recovery is therefore constant in the
    // retained log's length; logs written before that metadata existed are
    // migrated by `position()` with one compatibility scan.
    let position = try await log.position()
    lastIndex = position.index
    members = position.members ?? members
    commitIndex = try await readAppliedIndex()
    appliedIndex = commitIndex

    if snapshot == nil, group.members.first?.id == group.me {
      let initial = ReplicationSnapshot(index: Number(1), term: Number(1), members: group.members)
      snapshot = initial
      members = group.members
      term = Number(1)
      vote = nil
      lastIndex = Number(1)
      commitIndex = Number(1)
      appliedIndex = Number(1)
      try await log.store(snapshot: initial)
      try await log.store(term: term, vote: nil)
      try await storeAppliedIndex(appliedIndex)
    }
    if members.count == 1 && members.first?.id == group.me {
      role = .leader
      knownLeader = group.me
      nextIndex[group.me] = try Self.incremented(lastIndex)
      matchIndex[group.me] = lastIndex
      // A group of one holds a majority of every entry in its own log. A
      // crash between appending an entry and applying it leaves that tail
      // uncommitted; a lone leader writes nothing else to commit it, and
      // every write waits for it in `awaitLeaderReady` until it times out.
      if commitIndex < lastIndex {
        commitIndex = lastIndex
        try await applyCommittedEntries()
      }
    } else {
      role = .follower
      resetElectionDeadline(from: date)
    }
    started = true
  }

  /// Returns role, term, leader, commit and applied indexes for status displays.
  public func status() -> (role: ReplicationRole, term: Number, leader: String?, commit: Number, applied: Number, last: Number) {
    (role, term, knownLeader, commitIndex, appliedIndex, lastIndex)
  }

  /// The members of the group's current list, in list order (spec section 9.8).
  public func currentMembers() -> [Member] { members }

  /// The members the leader last heard from within the election timeout, this
  /// member included (spec section 9.5).
  ///
  /// The leader computes the list from its acknowledgements. A follower reports
  /// the list of the leader's latest `append` while it still hears the leader,
  /// and otherwise only itself.
  public func liveMembers(at date: Date = Date()) -> [Member] {
    let ids: Set<String>
    switch role {
    case .leader:
      ids = Set(members.filter { isLive($0.id, at: date) }.map(\.id))
    case .follower where date < electionDeadline:
      ids = Set(leaderLive).union([group.me])
    case .follower, .candidate:
      ids = [group.me]
    }
    return members.filter { ids.contains($0.id) }
  }

  /// Takes the messages queued by `submit` and `changeMembers`, which return
  /// only a disposition. `tick` and `receive` return their own.
  public func takeOutgoing() -> [PeerMessage] { takeMessages() }

  /// Advances timers and returns heartbeats or election requests that are due.
  public func tick(at date: Date = Date()) async throws -> [PeerMessage] {
    try ensureStarted()
    if role == .leader {
      // One decision for every member: `sendAppend` moves `lastHeartbeat`, so
      // checking it per member would starve all but the first.
      if date.timeIntervalSince(lastHeartbeat) >= ReplicationTuning.heartbeatSeconds {
        for member in members where member.id != group.me { try await sendAppend(to: member.id, at: date) }
        lastHeartbeat = date
        if let target = transferTarget(at: date) { sendTransfer(to: target) }
      }
      try await checkQuorum(at: date)
    } else if date >= electionDeadline && lastIndex > .zero && members.contains(where: { $0.id == group.me }) {
      try await beginPreVote(at: date)
    }
    try await retryCommittedEntries(at: date)
    return takeMessages()
  }

  /// The leader's heartbeat, when one is due, without reading the log or
  /// waiting for the call in progress: it runs between the suspensions of a
  /// long submit or apply, so followers keep hearing from a busy leader
  /// instead of electing another. Each follower is sent an empty append
  /// naming the entry it last matched, which is of this leader's term; a
  /// follower not yet matched in this term is left to ``tick(at:)``.
  ///
  /// - Returns: The messages to send now; empty when this member does not
  ///   lead or no heartbeat is due.
  public func heartbeat(at date: Date = Date()) -> [PeerMessage] {
    guard started, role == .leader, let leadership, leadership.term == term,
          date.timeIntervalSince(lastHeartbeat) >= ReplicationTuning.heartbeatSeconds else { return [] }
    let live = members.filter { isLive($0.id, at: date) }.map(\.id)
    var messages: [PeerMessage] = []
    var everyFollower = true
    for member in members where member.id != group.me {
      guard let matched = matchIndex[member.id], matched >= leadership.firstIndex else {
        everyFollower = false
        continue
      }
      messages.append(PeerMessage(member: member.id, message: .append(
        term: term, leader: group.me, previousIndex: matched, previousTerm: term,
        entries: [], commit: commitIndex, live: live
      )))
    }
    // A follower left out still needs ``tick(at:)``'s heartbeat.
    if everyFollower { lastHeartbeat = date }
    return messages
  }

  /// Applies one consensus message and returns all messages this node must send.
  public func receive(from sender: String, message: ReplicationMessage, at date: Date = Date()) async throws -> [PeerMessage] {
    try ensureStarted()
    guard members.contains(where: { $0.id == sender }) else {
      throw KwiftDBError.invalidEncoding("message sender is not a group member")
    }
    switch message {
    case .vote(let incomingTerm, let candidate, let candidateIndex, let candidateLastTerm, let transfer):
      try await handleVote(from: sender, term: incomingTerm, candidate: candidate, lastIndex: candidateIndex, lastTerm: candidateLastTerm, transfer: transfer, at: date)
    case .voted(let incomingTerm, let granted):
      try await handleVoted(from: sender, term: incomingTerm, granted: granted, at: date)
    case .preVote(let askedTerm, let candidate, let candidateIndex, let candidateLastTerm):
      try await handlePreVote(from: sender, term: askedTerm, candidate: candidate, lastIndex: candidateIndex, lastTerm: candidateLastTerm, at: date)
    case .preVoted(let incomingTerm, let granted):
      try await handlePreVoted(from: sender, term: incomingTerm, granted: granted, at: date)
    case .append(let incomingTerm, let leader, let previousIndex, let previousTerm, let entries, let leaderCommit, let live):
      try await handleAppend(from: sender, term: incomingTerm, leader: leader, previousIndex: previousIndex, previousTerm: previousTerm, entries: entries, leaderCommit: leaderCommit, live: live, at: date)
    case .appended(let incomingTerm, let success, let last):
      try await handleAppended(from: sender, term: incomingTerm, success: success, last: last, at: date)
    case .install(let incomingTerm, let leader, let index, let indexTerm, let newMembers, let offset, let pairs, let done):
      try await handleInstall(from: sender, term: incomingTerm, leader: leader, index: index, indexTerm: indexTerm, members: newMembers, offset: offset, pairs: pairs, done: done, at: date)
    case .installed(let incomingTerm):
      try await handleInstalled(from: sender, term: incomingTerm, at: date)
    case .transfer(let leaderTerm, let requiredIndex):
      if role == .follower, knownLeader == sender, leaderTerm == term,
         date < electionDeadline, appliedIndex == requiredIndex, lastIndex == requiredIndex {
        // The leader asked: no pre-vote, and the vote overrides the other
        // members' loyalty to that leader.
        try await beginElection(at: date, transfer: true)
      }
    case .forward(let payload, let notes):
      try await handleForward(from: sender, payload: payload, notes: notes, at: date)
    case .forwarded(let index, let failure):
      events.append(.forwarded(index: index, failure: failure))
    }
    return takeMessages()
  }

  /// Appends a batch locally as leader or forwards it to the known leader.
  ///
  /// - Parameter date: Now, on the clock ``tick(at:)`` and
  ///   ``receive(from:message:at:)`` are given: the appends sent count as
  ///   the leader's heartbeat.
  public func submit(_ batch: WriteBatch, notes: [Value] = [], at date: Date = Date()) async throws -> ReplicationSubmission {
    try ensureStarted()
    guard !batch.isEmpty || !notes.isEmpty else { return .unavailable }
    if role == .leader {
      guard transferTarget(at: date) == nil else { return .unavailable }
      let index = try await appendLocal(batch, notes: notes)
      if members.count == 1 {
        commitIndex = index
        try await applyCommittedEntries()
      } else {
        for member in members where member.id != group.me { try await sendAppend(to: member.id, at: date) }
      }
      return .appended(index)
    }
    guard let knownLeader, knownLeader != group.me else { return .unavailable }
    outgoing.append(PeerMessage(member: knownLeader, message: .forward(batch: WriteBatchCodec.encode(batch), notes: notes)))
    return .forwarding(to: knownLeader)
  }

  /// Appends one addition or removal to the group membership through the log.
  ///
  /// - Parameter date: Now, on the clock ``tick(at:)`` is given (see
  ///   ``submit(_:notes:at:)``).
  public func changeMembers(_ newMembers: [Member], at date: Date = Date()) async throws -> Number {
    try ensureStarted()
    guard role == .leader else { throw KwiftDBError.table("only the replication leader can change members") }
    guard transferTarget(at: date) == nil else { throw ReplicationError.unavailable }
    guard !newMembers.isEmpty, Set(newMembers.map(\.id)).count == newMembers.count,
          newMembers.allSatisfy({ !$0.id.isEmpty }) else {
      throw KwiftDBError.invalidSchema("replication member ids must be unique and non-empty")
    }
    let oldIDs = Set(members.map(\.id))
    let newIDs = Set(newMembers.map(\.id))
    guard oldIDs.subtracting(newIDs).count + newIDs.subtracting(oldIDs).count == 1 else {
      throw KwiftDBError.table("membership changes add or remove exactly one member")
    }
    guard try await log.entries(after: commitIndex).allSatisfy({ $0.members == nil }) else {
      throw KwiftDBError.table("a previous membership change is not committed")
    }
    let index = try await appendLocal(WriteBatch(), notes: [], members: newMembers)
    members = newMembers
    for member in newMembers where member.id != group.me && nextIndex[member.id] == nil {
      nextIndex[member.id] = Number(1)
      matchIndex[member.id] = .zero
    }
    if members.count == 1 {
      commitIndex = index
      try await applyCommittedEntries()
    } else {
      for member in members where member.id != group.me { try await sendAppend(to: member.id, at: date) }
    }
    return index
  }

  /// Freeze mutations briefly and invite the chosen follower to campaign.
  /// Only the election protocol can appoint the next leader.
  func startLeadershipTransfer(to target: String, at date: Date = Date()) async throws -> Number {
    try ensureStarted()
    guard role == .leader else { throw ReplicationError.unavailable }
    guard transferTarget(at: date) == nil else {
      throw ReplicationError.refused("leadership transfer is already in progress")
    }
    guard target != group.me, members.contains(where: { $0.id == target }),
          isLive(target, at: date), matchIndex[target] == lastIndex, appliedIndex == lastIndex else {
      throw ReplicationError.refused("the target must hold the leader's committed log tip")
    }
    leadershipTransfer = (target, term, date.addingTimeInterval(2 * ReplicationTuning.electionSeconds))
    // Give the target the latest commit before asking it to campaign.
    try await sendAppend(to: target, at: date)
    sendTransfer(to: target)
    return term
  }

  private func transferTarget(at date: Date) -> String? {
    guard let transfer = leadershipTransfer, role == .leader, transfer.term == term, date < transfer.until else {
      leadershipTransfer = nil
      return nil
    }
    return transfer.target
  }

  private func sendTransfer(to target: String) {
    outgoing.append(PeerMessage(member: target, message: .transfer(term: term, index: lastIndex)))
  }

  /// Takes application notes and leader-election events since the previous drain.
  public func takeEvents() -> [ReplicationEvent] {
    defer { events.removeAll(keepingCapacity: true) }
    return events
  }

  /// Closes the separate replication log database.
  public func close() async throws { try await log.close() }

  /// Asks every member whether it would vote for this member in the next
  /// term; stands only once a majority would (``ReplicationMessage/preVote(term:candidate:lastIndex:lastTerm:)``).
  private func beginPreVote(at date: Date) async throws {
    let next = try Self.incremented(term)
    preVotes = (next, [group.me])
    resetElectionDeadline(from: date)
    if 1 >= majority {
      try await beginElection(at: date)
      return
    }
    let (index, lastTerm) = try await lastPosition()
    for member in members where member.id != group.me {
      outgoing.append(PeerMessage(member: member.id, message: .preVote(term: next, candidate: group.me, lastIndex: index, lastTerm: lastTerm)))
    }
  }

  /// Whether this member heard from a working leader within the shortest
  /// election timeout, or leads itself: then no candidate needs its vote.
  private func hasLeader(at date: Date) -> Bool {
    role == .leader || (knownLeader != nil && date.timeIntervalSince(leaderContact) < ReplicationTuning.electionSeconds)
  }

  private func handlePreVote(from sender: String, term asked: Number, candidate: String, lastIndex candidateIndex: Number, lastTerm candidateTerm: Number, at date: Date) async throws {
    guard sender == candidate else { return }
    var granted = false
    if asked > term, !hasLeader(at: date), members.contains(where: { $0.id == candidate }) {
      let (localIndex, localTerm) = try await lastPosition()
      granted = candidateTerm > localTerm || (candidateTerm == localTerm && candidateIndex >= localIndex)
    }
    outgoing.append(PeerMessage(member: sender, message: .preVoted(term: granted ? asked : term, granted: granted)))
  }

  private func handlePreVoted(from sender: String, term incoming: Number, granted: Bool, at date: Date) async throws {
    if !granted, incoming > term {
      // A member ahead of this one: follow its term, as any message does.
      term = incoming
      vote = nil
      role = .follower
      knownLeader = nil
      preVotes = nil
      try await log.store(term: term, vote: nil)
      resetElectionDeadline(from: date)
      return
    }
    guard granted, role != .leader, var asking = preVotes, asking.term == incoming,
          incoming == (try Self.incremented(term)), members.contains(where: { $0.id == sender }) else { return }
    asking.granted.insert(sender)
    preVotes = asking
    if asking.granted.count >= majority { try await beginElection(at: date) }
  }

  /// Check-quorum: a leader that has not heard from a majority within an
  /// election timeout steps down, so a leader cut off from the group stops
  /// accepting writes it cannot commit, and the members that still hear it
  /// do not keep refusing the majority's new leader for it.
  private func checkQuorum(at date: Date) async throws {
    guard role == .leader, members.count > 1,
          date.timeIntervalSince(leaderSince) >= 2 * ReplicationTuning.electionSeconds else { return }
    let heard = members.filter { member in
      member.id == group.me || lastHeard[member.id].map { date.timeIntervalSince($0) < 2 * ReplicationTuning.electionSeconds } == true
    }.count
    guard heard < majority else { return }
    logger.warning("leader steps down: heard from \(heard) of \(members.count) members within the election timeout")
    role = .follower
    knownLeader = nil
    leadership = nil
    resetElectionDeadline(from: date)
  }

  private func beginElection(at date: Date, transfer: Bool = false) async throws {
    preVotes = nil
    term = try Self.incremented(term)
    vote = group.me
    role = .candidate
    knownLeader = nil
    votes = [group.me]
    try await log.store(term: term, vote: vote)
    resetElectionDeadline(from: date)
    let (index, lastTerm) = try await lastPosition()
    for member in members where member.id != group.me {
      outgoing.append(PeerMessage(member: member.id, message: .vote(term: term, candidate: group.me, lastIndex: index, lastTerm: lastTerm, transfer: transfer)))
    }
    if votes.count >= majority { try await becomeLeader(at: date) }
  }

  private func handleVote(from sender: String, term incoming: Number, candidate: String, lastIndex candidateIndex: Number, lastTerm candidateTerm: Number, transfer: Bool, at date: Date) async throws {
    guard sender == candidate else { return }
    // Loyal to a working leader: a vote that would depose it is refused
    // without taking its term, unless that leader handed over.
    if incoming > term, !transfer, hasLeader(at: date) {
      outgoing.append(PeerMessage(member: sender, message: .voted(term: term, granted: false)))
      return
    }
    if incoming > term {
      term = incoming
      vote = nil
      role = .follower
      knownLeader = nil
      try await log.store(term: term, vote: nil)
    }
    var granted = false
    if incoming >= term, members.contains(where: { $0.id == candidate }),
       vote == nil || vote == candidate {
      let (localIndex, localTerm) = try await lastPosition()
      if candidateTerm > localTerm || (candidateTerm == localTerm && candidateIndex >= localIndex) {
        vote = candidate
        try await log.store(term: term, vote: candidate)
        resetElectionDeadline(from: date)
        granted = true
      }
    }
    outgoing.append(PeerMessage(member: sender, message: .voted(term: term, granted: granted)))
  }

  private func handleVoted(from sender: String, term incoming: Number, granted: Bool, at date: Date) async throws {
    if incoming > term {
      term = incoming
      vote = nil
      role = .follower
      knownLeader = nil
      try await log.store(term: term, vote: nil)
      resetElectionDeadline(from: date)
      return
    }
    guard role == .candidate, incoming == term, granted, members.contains(where: { $0.id == sender }) else { return }
    votes.insert(sender)
    if votes.count >= majority { try await becomeLeader(at: date) }
  }

  private func becomeLeader(at date: Date) async throws {
    role = .leader
    knownLeader = group.me
    leaderSince = date
    preVotes = nil
    lastHeard = [:]
    events.append(.becameLeader(term: term))
    let next = try Self.incremented(lastIndex)
    for member in members where member.id != group.me {
      nextIndex[member.id] = next
      matchIndex[member.id] = .zero
    }
    matchIndex[group.me] = lastIndex
    let firstIndex = try await appendLocal(WriteBatch(), notes: [])
    if role == .leader { leadership = (term, firstIndex) }
    if members.count == 1 {
      commitIndex = lastIndex
      try await applyCommittedEntries()
    } else {
      for member in members where member.id != group.me { try await sendAppend(to: member.id, at: date) }
    }
  }

  private func handleAppend(from sender: String, term incoming: Number, leader: String, previousIndex: Number, previousTerm: Number, entries: [ReplicationEntry], leaderCommit: Number, live: [String], at date: Date) async throws {
    if incoming < term {
      outgoing.append(PeerMessage(member: sender, message: .appended(term: term, success: false, last: lastIndex)))
      return
    }
    if incoming > term {
      term = incoming
      vote = nil
      try await log.store(term: term, vote: nil)
    }
    role = .follower
    knownLeader = leader
    preVotes = nil
    resetElectionDeadline(from: date)
    if leader != sender { throw KwiftDBError.invalidEncoding("append sender does not match its leader id") }
    leaderContact = date
    // Time this member spends writing and applying the leader's entries is
    // not the leader's silence: the timeout restarts when handling ends, or
    // a follower slowed by a large entry would depose the leader that sent it.
    let handling = ContinuousClock.now
    defer { resetElectionDeadline(from: date.addingTimeInterval((ContinuousClock.now - handling).seconds)) }
    events.append(.followedLeader(id: leader, term: term))
    let localPreviousTerm = try await term(at: previousIndex)
    guard localPreviousTerm == previousTerm else {
      outgoing.append(PeerMessage(member: sender, message: .appended(term: term, success: false, last: lastIndex)))
      return
    }

    var expectedIndex = try Self.incremented(previousIndex)
    let lastIndexBeforeAppend = lastIndex
    var truncated = false
    var entriesToAppend: [ReplicationEntry] = []
    for incomingEntry in entries {
      guard incomingEntry.index == expectedIndex else {
        throw KwiftDBError.invalidEncoding("append entries are not contiguous")
      }
      expectedIndex = try Self.incremented(expectedIndex)
      if let local = try await log.entry(at: incomingEntry.index) {
        if local.term != incomingEntry.term {
          truncated = true
          try await log.append(contentsOf: entriesToAppend)
          entriesToAppend.removeAll(keepingCapacity: true)
          try await log.truncate(from: incomingEntry.index)
          entriesToAppend.append(incomingEntry)
        }
      } else if incomingEntry.index > (snapshot?.index ?? .zero) {
        entriesToAppend.append(incomingEntry)
      }
    }
    try await log.append(contentsOf: entriesToAppend)
    if truncated {
      // A conflict can remove the entry that carried the current membership.
      // `truncate` has already rolled the durable position back atomically;
      // reading that record keeps even this rare path from scanning the log a
      // second time in the consensus state machine.
      let position = try await log.position()
      lastIndex = position.index
      members = position.members ?? snapshot?.members ?? group.members
    } else if let accepted = entries.last {
      if accepted.index > lastIndex { lastIndex = accepted.index }
      for entry in entries where entry.index > lastIndexBeforeAppend && entry.index > (snapshot?.index ?? .zero) {
        if let changedMembers = entry.members { members = changedMembers }
      }
    }
    let acceptedIndex = entries.last?.index ?? previousIndex
    let upperCommit = leaderCommit < acceptedIndex ? leaderCommit : acceptedIndex
    if upperCommit > commitIndex { commitIndex = upperCommit; try await applyCommittedEntries() }
    leaderLive = live
    outgoing.append(PeerMessage(member: sender, message: .appended(term: term, success: true, last: acceptedIndex)))
  }

  private func handleAppended(from sender: String, term incoming: Number, success: Bool, last: Number, at date: Date) async throws {
    if incoming > term {
      term = incoming
      vote = nil
      role = .follower
      knownLeader = nil
      try await log.store(term: term, vote: nil)
      resetElectionDeadline(from: date)
      return
    }
    guard role == .leader, incoming == term else { return }
    lastHeard[sender] = date
    if success {
      if last > (matchIndex[sender] ?? .zero) { matchIndex[sender] = last }
      // An acknowledged heartbeat (``heartbeat(at:)``) names an older entry
      // than an append still in flight; it never moves the next send back.
      nextIndex[sender] = max(nextIndex[sender] ?? .zero, try Self.incremented(last))
      let committedBefore = commitIndex
      try await advanceCommitIndex(at: date)
      // A byte-bounded append can be only the first piece of a long suffix.
      // Chain the next piece from the acknowledgement instead of waiting for
      // the next heartbeat; when commit advanced, `advanceCommitIndex` already
      // queued that piece with the newer commit index.
      if commitIndex == committedBefore, let next = nextIndex[sender], next <= lastIndex {
        try await sendAppend(to: sender, at: date)
      }
    } else {
      // The rejected append's previous entry conflicts, so the retry must
      // start strictly before it. The follower's `last` alone is not enough:
      // when its newest entries are from an older term, `last` is at or past
      // the rejected index and the same append would be refused forever.
      var next = try Self.incremented(min(last, lastIndex))
      if let current = nextIndex[sender], current > (try Self.incremented(.zero)) {
        next = min(next, try Self.decremented(current))
      }
      nextIndex[sender] = next
      try await sendAppend(to: sender, at: date)
    }
  }

  private func handleInstall(from sender: String, term incoming: Number, leader: String, index: Number, indexTerm: Number, members newMembers: [Member], offset: Number, pairs: [KeyValue], done: Bool, at date: Date) async throws {
    guard incoming >= term else { return }
    if incoming > term { term = incoming; vote = nil; try await log.store(term: term, vote: nil) }
    role = .follower
    knownLeader = leader
    preVotes = nil
    resetElectionDeadline(from: date)
    guard leader == sender else { throw KwiftDBError.invalidEncoding("snapshot sender does not match its leader id") }
    leaderContact = date
    // Installing the leader's snapshot is not the leader's silence either
    // (``handleAppend``).
    let handling = ContinuousClock.now
    defer { resetElectionDeadline(from: date.addingTimeInterval((ContinuousClock.now - handling).seconds)) }
    let offsetValue = try Self.unsigned(offset)
    if offsetValue.isZero {
      installBuffer = SnapshotBuffer(leaderTerm: incoming, index: index, term: indexTerm, members: newMembers, pairs: [], nextOffset: .zero)
    }
    guard var buffer = installBuffer, buffer.leaderTerm == incoming, buffer.index == index,
          buffer.term == indexTerm, buffer.members == newMembers, buffer.nextOffset == offsetValue else {
      throw KwiftDBError.invalidEncoding("snapshot pieces are missing, inconsistent or out of order")
    }
    buffer.pairs.append(contentsOf: pairs)
    buffer.nextOffset = buffer.nextOffset.adding(UInt64(pairs.count))
    installBuffer = buffer
    guard done else { return }
    var snapshotPairs = buffer.pairs
    let appliedKey = Self.appliedKey()
    let appliedValue = Array(try ValueCodec.encode(.number(index)))
    if let existing = snapshotPairs.firstIndex(where: { $0.key == appliedKey }) {
      snapshotPairs[existing].value = appliedValue
    } else {
      snapshotPairs.append(KeyValue(key: appliedKey, value: appliedValue))
    }
    snapshotPairs.sort { $0.key.lexicographicallyPrecedes($1.key) }
    try await database.replaceAll(with: snapshotPairs)
    let replacement = ReplicationSnapshot(index: index, term: indexTerm, members: buffer.members)
    try await log.install(snapshot: replacement)
    snapshot = replacement
    members = newMembers
    lastIndex = index
    commitIndex = index
    appliedIndex = index
    installBuffer = nil
    events.append(.installed(index: index))
    outgoing.append(PeerMessage(member: sender, message: .installed(term: term)))
  }

  private func handleInstalled(from sender: String, term incoming: Number, at date: Date) async throws {
    if incoming > term { term = incoming; vote = nil; role = .follower; try await log.store(term: term, vote: nil); resetElectionDeadline(from: date); return }
    guard role == .leader, incoming == term else { return }
    lastHeard[sender] = date
    let index = appliedIndex
    matchIndex[sender] = index
    nextIndex[sender] = try Self.incremented(index)
    try await sendAppend(to: sender, at: date)
  }

  private func handleForward(from sender: String, payload: Data, notes: [Value], at date: Date) async throws {
    guard role == .leader else {
      if let knownLeader, knownLeader != group.me {
        outgoing.append(PeerMessage(member: knownLeader, message: .forward(batch: payload, notes: notes)))
      } else {
        outgoing.append(PeerMessage(member: sender, message: .forwarded(index: nil, failure: "Unavailable")))
      }
      return
    }
    guard transferTarget(at: date) == nil else {
      outgoing.append(PeerMessage(member: sender, message: .forwarded(index: nil, failure: ReplicationError.unavailableText)))
      return
    }
    let batch = try WriteBatchCodec.decode(payload)
    let index = try await appendLocal(batch, notes: notes)
    pendingForwarders[index, default: []].append(sender)
    if members.count == 1 {
      commitIndex = index
      try await applyCommittedEntries()
    } else {
      for member in members where member.id != group.me { try await sendAppend(to: member.id, at: date) }
    }
  }

  private func appendLocal(_ batch: WriteBatch, notes: [Value], members: [Member]? = nil) async throws -> Number {
    let index = try Self.incremented(lastIndex)
    let entry = ReplicationEntry(index: index, term: term, batch: batch, notes: notes, members: members)
    try await log.append(entry)
    lastIndex = index
    matchIndex[group.me] = index
    return index
  }

  private func sendAppend(to member: String, at date: Date) async throws {
    guard let next = nextIndex[member] else { return }
    if let snapshot, next <= snapshot.index {
      try await sendSnapshot(to: member)
      return
    }
    let previousIndex = try Self.decremented(next)
    let previousTerm = try await term(at: previousIndex)
    let entries = try await log.entries(after: previousIndex, maximumBytes: ReplicationTuning.appendChunkBytes)
    let live = members.filter { isLive($0.id, at: date) }.map(\.id)
    outgoing.append(PeerMessage(member: member, message: .append(
      term: term, leader: group.me, previousIndex: previousIndex, previousTerm: previousTerm,
      entries: entries, commit: commitIndex, live: live
    )))
    lastHeartbeat = date
  }

  /// Sends the consistent database state at one applied index as ordered,
  /// byte-bounded snapshot pieces. Capturing the store snapshot can suspend,
  /// so the applied index is checked again afterwards: if entries were applied
  /// concurrently, the capture is discarded and retaken rather than pairing a
  /// newer database image with an older log index.
  private func sendSnapshot(to member: String) async throws {
    let capture = try await consistentDatabaseSnapshot()
    let freshSnapshot = ReplicationSnapshot(index: capture.index, term: try await term(at: capture.index), members: members)
    try await log.store(snapshot: freshSnapshot)
    snapshot = freshSnapshot

    var start: [UInt8] = []
    var offset = DatabaseUInt(0)
    let snapshotTerm = term
    while true {
      let chunk = try capture.view.scanChunk(from: start, maximumBytes: ReplicationTuning.snapshotChunkBytes)
      let done = chunk.nextStart == nil
      outgoing.append(PeerMessage(member: member, message: .install(
        term: snapshotTerm, leader: group.me, index: freshSnapshot.index, indexTerm: freshSnapshot.term,
        members: freshSnapshot.members, offset: try Number(offset.description), pairs: chunk.pairs, done: done
      )))
      guard let nextStart = chunk.nextStart else { return }
      offset = offset.adding(UInt64(chunk.pairs.count))
      start = nextStart
      // A large scan does not monopolise the state machine between pieces.
      await Task.yield()
    }
  }

  /// Captures a store snapshot known to belong to the returned applied index.
  private func consistentDatabaseSnapshot() async throws -> (index: Number, view: StoreReadSnapshot) {
    while true {
      let index = appliedIndex
      let view = try await database.storageSnapshot()
      if appliedIndex == index { return (index, view) }
    }
  }

  private func isLive(_ id: String, at date: Date) -> Bool {
    id == group.me || date.timeIntervalSince(lastHeard[id] ?? .distantPast) <= ReplicationTuning.electionSeconds
  }

  private func advanceCommitIndex(at date: Date) async throws {
    let start = try Self.incremented(commitIndex)
    if start > lastIndex { return }
    let acknowledged = members.map { member in
      member.id == group.me ? lastIndex : (matchIndex[member.id] ?? .zero)
    }.sorted(by: >)
    let majorityIndex = acknowledged[majority - 1]
    if majorityIndex <= commitIndex { return }
    var candidate = commitIndex
    // Every index through the majority-th highest acknowledgement necessarily
    // has a majority, and no later index can have one. Reading only that
    // prefix keeps a long replication tail out of every acknowledgement round.
    for value in try await log.entries(after: commitIndex, through: majorityIndex) where value.term == term {
      candidate = value.index
    }
    if candidate > commitIndex {
      commitIndex = candidate
      try await applyCommittedEntries()
      for member in members where member.id != group.me { try await sendAppend(to: member.id, at: date) }
    }
  }

  /// Applies a committed entry left pending by an earlier storage failure.
  /// Adding or receiving a newer log entry is not required for recovery.
  private func retryCommittedEntries(at date: Date) async throws {
    guard appliedIndex < commitIndex, !applyingEntries else { return }
    if let applyRetry, date < applyRetry.after { return }
    do {
      try await applyCommittedEntries()
    } catch is CancellationError {
      logger.debug("Retrying committed entries was cancelled")
      throw CancellationError()
    } catch {
      let delay = applyRetry.map { min($0.delay * 2, 30) } ?? ReplicationTuning.heartbeatSeconds
      applyRetry = (after: date.addingTimeInterval(delay), delay: delay)
      logger.warning(
        "Could not apply committed replication entries: \(error)",
        metadata: [
          "applied": "\(appliedIndex)", "commit": "\(commitIndex)", "retryAfterSeconds": "\(delay)",
        ])
    }
  }

  private func applyCommittedEntries() async throws {
    guard !applyingEntries else { return }
    applyingEntries = true
    defer { applyingEntries = false }
    while appliedIndex < commitIndex {
      let next = try Self.incremented(appliedIndex)
      guard let entry = try await log.entry(at: next) else {
        if let snapshot, next <= snapshot.index { appliedIndex = next; continue }
        throw KwiftDBError.corruptStorage("committed replication entry is missing")
      }
      var batch = try entry.writeBatch()
      batch.put(Array(try ValueCodec.encode(.number(next))), for: Self.appliedKey())
      try await writeAppliedBatch(batch)
      appliedIndex = next
      events.append(.applied(entry))
      if let newMembers = entry.members { members = newMembers }
      if let forwarded = pendingForwarders.removeValue(forKey: next) {
        for member in forwarded {
          outgoing.append(PeerMessage(member: member, message: .forwarded(index: next, failure: nil)))
        }
      }
    }
    applyRetry = nil
    try await compactAppliedEntries()
    if !members.contains(where: { $0.id == group.me }) {
      role = .follower
      knownLeader = nil
    }
  }

  private func lastPosition() async throws -> (index: Number, term: Number) {
    // `lastIndex` is the node's newest log position on every path that writes
    // one: recovery, append, truncation and snapshot installation keep it in
    // step with the log. Elections and vote decisions must not reread the
    // whole retained log to rediscover it; only the last entry's term is a
    // point read away.
    return (lastIndex, try await term(at: lastIndex))
  }

  private func term(at index: Number) async throws -> Number {
    if index.isZero { return .zero }
    if let snapshot, snapshot.index == index { return snapshot.term }
    return try await log.entry(at: index)?.term ?? .zero
  }

  private func readAppliedIndex() async throws -> Number {
    guard let bytes = try await database.readKey(Self.appliedKey()) else { return snapshot?.index ?? .zero }
    guard case .number(let number) = try ValueCodec.decode(Data(bytes)) else {
      throw KwiftDBError.corruptStorage("replication applied index is not numeric")
    }
    return number
  }

  private func storeAppliedIndex(_ index: Number) async throws {
    var batch = WriteBatch()
    batch.put(Array(try ValueCodec.encode(.number(index))), for: Self.appliedKey())
    try await database.writeBatch(batch)
  }

  private static func appliedKey() -> [UInt8] {
    KeyEncoder.encodeTextTuple(["r", "applied"])
  }

  /// Drops log entries the database of record already holds: every entry
  /// applied more than ``ReplicationLogRetention/retainedAppliedEntries``
  /// ago, at most ``ReplicationLogRetention/compactionStep`` per round.
  ///
  /// The log only exists to bring members up to date. Without this, a group
  /// that never has to send a snapshot (one member, or members that never
  /// fall behind) keeps every write it ever made; a member behind the
  /// compaction point gets a snapshot (`sendAppend`).
  private func compactAppliedEntries() async throws {
    guard let applied = Self.integer(appliedIndex), applied > logRetention.retainedAppliedEntries else { return }
    let floor = snapshot.flatMap { Self.integer($0.index) } ?? 0
    let target = applied - logRetention.retainedAppliedEntries
    // Compaction is a write of its own: once per commit, it was a third of
    // every commit's cost on a busy leader (Cairn, 2026-12-07). It waits
    // until a quarter of the retained window (at most a quarter of a step)
    // has passed the floor, then drops it in one round.
    let batch = max(1, min(logRetention.compactionStep, logRetention.retainedAppliedEntries) / 4)
    guard target >= floor + batch else { return }
    let through = Number(Int64(min(target, floor + logRetention.compactionStep)))
    let compacted = ReplicationSnapshot(index: through, term: try await term(at: through), members: members)
    try await log.store(snapshot: compacted)
    snapshot = compacted
  }

  private static func integer(_ number: Number) -> UInt64? {
    number.unsignedIntegerText.flatMap { UInt64($0) }
  }

  private static func incremented(_ number: Number) throws -> Number {
    guard let text = number.unsignedIntegerText else { throw KwiftDBError.corruptStorage("replication counter is not unsigned") }
    return try Number(DatabaseUInt(text).incremented().description)
  }

  private static func decremented(_ number: Number) throws -> Number {
    guard let text = number.unsignedIntegerText, let value = try? DatabaseUInt(text), !value.isZero else {
      throw KwiftDBError.corruptStorage("replication index cannot be decremented")
    }
    return try Number(value.decremented().description)
  }

  private static func unsigned(_ number: Number) throws -> DatabaseUInt {
    guard let text = number.unsignedIntegerText else { throw KwiftDBError.invalidEncoding("expected unsigned replication index") }
    return try DatabaseUInt(text)
  }

  private func resetElectionDeadline(from date: Date) {
    let timeout = Double.random(in: ReplicationTuning.electionSeconds...(ReplicationTuning.electionSeconds * 2))
    electionDeadline = date.addingTimeInterval(timeout)
  }

  private func takeMessages() -> [PeerMessage] {
    defer { outgoing.removeAll(keepingCapacity: true) }
    return outgoing
  }

  private func ensureStarted() throws {
    if !started { throw KwiftDBError.io("replication node has not been started") }
  }
}

private struct SnapshotBuffer {
  let leaderTerm: Number
  let index: Number
  let term: Number
  let members: [Member]
  var pairs: [KeyValue]
  var nextOffset: DatabaseUInt
}

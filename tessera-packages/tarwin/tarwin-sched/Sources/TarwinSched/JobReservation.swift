/// One job's row in the reservation ledger. `usedPpb` is the reservation of
/// every deadline thread in the job's subtree: its own processes' and its
/// descendants'.
public struct JobReservationSlot {
  fileprivate var live = false
  fileprivate var parent: Int = -1
  fileprivate var children: UInt32 = 0
  fileprivate var limitPpb: UInt64 = .max
  fileprivate var usedPpb: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

/// The job inputs of deadline admission (`canAdmit`, the run queue's and the
/// coordinator's deadline operations), taken from the ledger for one job.
/// `usedPpb` leaves out the reservation the operation replaces.
public struct JobReservationTerms: Equatable, Sendable {
  public let usedPpb: UInt64
  public let limitPpb: UInt64

  @_semantics("tarwin.context.any")
  public init(usedPpb: UInt64, limitPpb: UInt64) {
    self.usedPpb = usedPpb
    self.limitPpb = limitPpb
  }
}

/// Section 12.3 rule 3: a job's policy can cap the total budget its
/// processes may reserve. Jobs form a tree and a policy is a ceiling for the
/// job's children (section 11.1), so a job's cap bounds the reservations of
/// its whole subtree. The ledger keeps that total for every job, in a row at
/// the job's position in the job tree's storage, and an admission checks
/// and charges the job and each of its ancestors. Its cost is the job's
/// depth in the tree; it does not grow with the number of jobs, processes,
/// threads or reservations. A job without a cap of its own has the limit
/// `UInt64.max`. Every failure leaves the ledger unchanged.
@safe
public struct JobReservationLedger: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<JobReservationSlot>

  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // storage is exclusively the ledger's for its lifetime; each element is
  // initialized through the buffer's own indices.
  @_semantics("tarwin.context.any")
  @unsafe public init(storage: UnsafeMutableBufferPointer<JobReservationSlot>) {
    unsafe slots = unsafe storage
    for i in unsafe slots.indices { unsafe slots[i] = JobReservationSlot() }
  }

  // Invariant: `slots` is the storage the `@unsafe` initializer took,
  // exclusively held for the ledger's lifetime; the index is checked against
  // its bounds before the read.
  @_semantics("tarwin.context.any")
  private func isLive(_ job: Int) -> Bool {
    guard unsafe job >= 0 && job < slots.count else { return false }
    return unsafe slots[job].live
  }

  /// Add a job beneath `parent` (nil for the root job) with its policy's cap.
  // Invariant: `slots` is the storage the `@unsafe` initializer took,
  // exclusively held for the ledger's lifetime; `job` is checked against its
  // bounds here and `parent` by `isLive`.
  @_semantics("tarwin.context.any")
  public mutating func register(job: Int, parent: Int?, limitPpb: UInt64) -> Bool {
    guard unsafe job >= 0 && job < slots.count, unsafe !slots[job].live else { return false }
    if let parent {
      guard parent != job, isLive(parent), unsafe slots[parent].children != .max
      else { return false }
      unsafe slots[parent].children += 1
    }
    unsafe slots[job] = JobReservationSlot()
    unsafe slots[job].live = true
    unsafe slots[job].parent = parent ?? -1
    unsafe slots[job].limitPpb = limitPpb
    return true
  }

  /// Remove a job that holds no reservation and has no child job.
  // Invariant: `slots` is the storage the `@unsafe` initializer took,
  // exclusively held for the ledger's lifetime; `isLive` checked `job`, and
  // a live job's `parent` is -1 or a live job's position.
  @_semantics("tarwin.context.any")
  public mutating func retire(job: Int) -> Bool {
    guard isLive(job), unsafe slots[job].usedPpb == 0, unsafe slots[job].children == 0
    else { return false }
    let parent = unsafe slots[job].parent
    if parent >= 0 { unsafe slots[parent].children -= 1 }
    unsafe slots[job] = JobReservationSlot()
    return true
  }

  /// Change a job's cap. A cap below what the job's subtree has reserved
  /// revokes nothing: the admitted reservations stand, and nothing more is
  /// admitted beneath the job until its total is under the cap again.
  // Invariant: `slots` is the storage the `@unsafe` initializer took,
  // exclusively held for the ledger's lifetime; `isLive` checked `job`.
  @_semantics("tarwin.context.any")
  public mutating func setLimit(job: Int, limitPpb: UInt64) -> Bool {
    guard isLive(job) else { return false }
    unsafe slots[job].limitPpb = limitPpb
    return true
  }

  // Invariant: `slots` is the storage the `@unsafe` initializer took,
  // exclusively held for the ledger's lifetime; `isLive` checked `job`.
  @_semantics("tarwin.context.any")
  public func usedPpb(of job: Int) -> UInt64? {
    guard isLive(job) else { return nil }
    return unsafe slots[job].usedPpb
  }

  // Invariant: `slots` is the storage the `@unsafe` initializer took,
  // exclusively held for the ledger's lifetime; `isLive` checked `job`.
  @_semantics("tarwin.context.any")
  public func limitPpb(of job: Int) -> UInt64? {
    guard isLive(job) else { return nil }
    return unsafe slots[job].limitPpb
  }

  /// What a process of `job` may still reserve when the reservation `old`
  /// of one of its threads is given back first: the least room left under
  /// the job's cap and under each ancestor's. Nil when the job is unknown or
  /// `old` is more than some job on the path holds.
  // Invariant: `slots` is the storage the `@unsafe` initializer took,
  // exclusively held for the ledger's lifetime; `isLive` checked `job`, and
  // a live job's `parent` is -1 or a live job's position, so the walk reads
  // live rows only and ends at the root.
  @_semantics("tarwin.context.any")
  public func headroomPpb(of job: Int, replacing old: UInt64 = 0) -> UInt64? {
    guard isLive(job) else { return nil }
    var room = UInt64.max
    var cursor = job
    while cursor >= 0 {
      let used = unsafe slots[cursor].usedPpb
      let limit = unsafe slots[cursor].limitPpb
      guard used >= old else { return nil }
      let net = used - old
      room = min(room, net > limit ? 0 : limit - net)
      cursor = unsafe slots[cursor].parent
    }
    return room
  }

  /// The job inputs for an admission into `job` that replaces the
  /// reservation `old` (zero for a thread that holds none): the path's
  /// tightest remaining room as a limit with nothing used against it.
  @_semantics("tarwin.context.any")
  public func terms(for job: Int, replacing old: UInt64 = 0) -> JobReservationTerms? {
    guard let room = headroomPpb(of: job, replacing: old) else { return nil }
    return JobReservationTerms(usedPpb: 0, limitPpb: room)
  }

  /// Whether `replace` would succeed, without changing anything.
  @_semantics("tarwin.context.any")
  public func canReplace(_ old: UInt64, with request: UInt64, in job: Int) -> Bool {
    guard let room = headroomPpb(of: job, replacing: old) else { return false }
    return request <= room
  }

  /// Commit a replacement already validated by `canReplace`. The walk is
  /// shared by direct replacement and transactional replacement so neither
  /// can invent a different accounting rule.
  // Invariant: as `replace`; validation has established every subtraction
  // and cap inequality, so the additions cannot overflow.
  @_semantics("tarwin.context.any")
  private mutating func commitReplace(_ old: UInt64, with request: UInt64, in job: Int) {
    var cursor = job
    while cursor >= 0 {
      unsafe slots[cursor].usedPpb = unsafe slots[cursor].usedPpb - old + request
      cursor = unsafe slots[cursor].parent
    }
  }

  /// Validate a reservation replacement, run the object mutation that owns
  /// the reservation, and commit the ledger replacement only when that
  /// mutation commits. The caller holds the job accounting lock from before
  /// this call until after it returns; that serialization is what makes the
  /// validation, foreign-object mutation and commit one transaction. Nil
  /// means admission was refused before `mutation` ran. A mutation result
  /// with `commit == false` is returned with the ledger unchanged.
  ///
  /// This is the portable accounting half of a cross-object atomic realtime
  /// transaction. It does not itself know which object reserves processor
  /// time; the closure supplies that object's mutation and its commit truth.
  // Invariant: as `replace`; the caller's serialization means validation is
  // still true when `commitReplace` runs.
  @_semantics("tarwin.context.any")
  public mutating func transact<Result>(
    _ old: UInt64, with request: UInt64, in job: Int,
    mutation: () -> (result: Result, commit: Bool)
  ) -> Result? {
    guard canReplace(old, with: request, in: job) else { return nil }
    let produced = mutation()
    if produced.commit { commitReplace(old, with: request, in: job) }
    return produced.result
  }

  /// Exchange the reservation `old` of a thread of `job` for `request`,
  /// in the job's total and in every ancestor's. Admission is `old == 0`,
  /// release is `request == 0`; a release always fits. The caller holds the
  /// job accounting lock, so a preflight with `terms` or `canReplace`
  /// followed by this cannot fail.
  // Invariant: `slots` is the storage the `@unsafe` initializer took,
  // exclusively held for the ledger's lifetime; `canReplace` found `job`
  // live with at least `old` on every row of its path, and a live job's
  // `parent` is -1 or a live job's position.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func replace(_ old: UInt64, with request: UInt64, in job: Int) -> Bool {
    guard canReplace(old, with: request, in: job) else { return false }
    commitReplace(old, with: request, in: job)
    return true
  }

  /// Admit `request` for a thread of `job` that holds no reservation.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func charge(_ request: UInt64, to job: Int) -> Bool {
    replace(0, with: request, in: job)
  }

  /// Give back the reservation `request` of a thread of `job`.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func release(_ request: UInt64, from job: Int) -> Bool {
    replace(request, with: 0, in: job)
  }
}

/// RFC 6298 round-trip-time estimator. The transport, not the estimator,
/// applies Karn's rule: measurements fed here are only from transmissions
/// whose acknowledgment is unambiguous. All times are nanoseconds.
public struct TcpRttEstimator: Equatable, Sendable {
  public private(set) var smoothed: UInt64 = 0
  public private(set) var variance: UInt64 = 0
  public private(set) var minimum: UInt64 = .max
  public private(set) var latest: UInt64 = 0
  public var minimumRetransmissionTimeout: UInt64
  public var maximumRetransmissionTimeout: UInt64
  public private(set) var backoffShift: UInt8 = 0

  public init(
    minimumRetransmissionTimeout: UInt64 = 1_000_000,
    maximumRetransmissionTimeout: UInt64 = 120_000_000_000
  ) {
    self.minimumRetransmissionTimeout = minimumRetransmissionTimeout
    self.maximumRetransmissionTimeout = maximumRetransmissionTimeout
  }

  /// Initial RTO is one second when no measurement exists (RFC 6298),
  /// subject to the configured implementation ceiling.
  public var unbackedOffTimeout: UInt64 {
    guard smoothed > 0 else { return min(1_000_000_000, maximumRetransmissionTimeout) }
    let base = smoothed + max(4 * variance, 1)
    return min(max(base, minimumRetransmissionTimeout), maximumRetransmissionTimeout)
  }

  /// The timeout after exponential backoff. Backoff is limited to the
  /// configured maximum and is reset only by an unambiguous measurement.
  public var timeout: UInt64 {
    guard backoffShift > 0 else { return unbackedOffTimeout }
    var value = unbackedOffTimeout
    var shift = backoffShift
    while shift > 0, value < maximumRetransmissionTimeout / 2 {
      value *= 2
      shift -= 1
    }
    return min(value, maximumRetransmissionTimeout)
  }

  public mutating func measure(_ roundTripTime: UInt64) {
    guard roundTripTime > 0 else { return }
    latest = roundTripTime
    minimum = min(minimum, roundTripTime)
    if smoothed == 0 {
      smoothed = roundTripTime
      variance = max(roundTripTime / 2, 1)
    } else {
      let delta = smoothed > roundTripTime ? smoothed - roundTripTime : roundTripTime - smoothed
      // RTTVAR = 3/4 RTTVAR + 1/4 |SRTT-R'|, then
      // SRTT = 7/8 SRTT + 1/8 R'. Multiply rather than shifting negative
      // quantities, keeping the exact RFC fixed-point direction.
      variance = (3 * variance + delta) / 4
      smoothed = (7 * smoothed + roundTripTime) / 8
    }
    backoffShift = 0
  }

  public mutating func backoff() {
    backoffShift = min(backoffShift &+ 1, 16)
  }

  public mutating func resetBackoff() {
    backoffShift = 0
  }
}

/// Metadata for one transmitted sequence range. Payload bytes remain in
/// the connection's send buffer; this record is only the scoreboard and
/// timing evidence needed for acknowledgment, retransmission and RACK.
public struct TcpFlightRecord: Equatable, Sendable {
  public var sequence: TcpSequenceNumber
  public var payloadBytes: Int
  public var includesSyn: Bool
  public var includesFin: Bool
  public var firstSent: UInt64
  public var lastSent: UInt64
  public var timestampValue: UInt32?
  public var deliveredAtFirstSent: UInt64
  public var applicationLimited: Bool
  public var retransmitted = false
  public var probe = false
  /// Exact sequence units reported selectively acknowledged. Input SACK
  /// blocks are normalized before they reach the scoreboard; wire segments
  /// are never partially delivered, so whole-segment traffic remains exact.
  public private(set) var selectivelyAcknowledgedUnits = 0
  public private(set) var lost = false
  var sendBefore = 0
  var sendAfter = 0
  var inSendOrder = false

  public init(
    sequence: TcpSequenceNumber, payloadBytes: Int, includesSyn: Bool = false,
    includesFin: Bool = false, firstSent: UInt64, lastSent: UInt64,
    timestampValue: UInt32? = nil, deliveredAtFirstSent: UInt64 = 0,
    applicationLimited: Bool = false, probe: Bool = false
  ) {
    self.sequence = sequence
    self.payloadBytes = payloadBytes
    self.includesSyn = includesSyn
    self.includesFin = includesFin
    self.firstSent = firstSent
    self.lastSent = lastSent
    self.timestampValue = timestampValue
    self.deliveredAtFirstSent = deliveredAtFirstSent
    self.applicationLimited = applicationLimited
    self.probe = probe
  }

  public var sequenceUnits: Int {
    payloadBytes + (includesSyn ? 1 : 0) + (includesFin ? 1 : 0)
  }
  public var end: TcpSequenceNumber { sequence + sequenceUnits }
  public var fullySelectivelyAcknowledged: Bool {
    sequenceUnits > 0 && selectivelyAcknowledgedUnits >= sequenceUnits
  }
  public var outstanding: Bool { !fullySelectivelyAcknowledged && !lost }
  public var retransmissionAmbiguous: Bool { retransmitted }

  mutating func addSelectiveCoverage(_ units: Int) {
    selectivelyAcknowledgedUnits = max(
      0, min(sequenceUnits, selectivelyAcknowledgedUnits + units))
  }
  mutating func markLost() { lost = true }
  mutating func noteRetransmitted(now: UInt64, timestamp: UInt32?) {
    retransmitted = true
    lost = false
    lastSent = now
    timestampValue = timestamp
  }
}

/// What cumulative acknowledgment retired or advanced through.
public struct TcpCumulativeAcknowledgment: Equatable, Sendable {
  public var sequenceUnits = 0
  public var payloadBytes = 0
  public var flightsRemoved = 0
  public var partialFlightAdvanced = false
  public var newestDelivered: TcpFlightRecord?
  public init() {}
}

/// The outcome of one RACK loss-detection pass. `timer` is the maximum
/// positive remaining wait among still-pending candidates; the loss counts
/// are only newly declared loss in this pass, never cumulative state echoed
/// back as a fresh congestion signal.
public struct TcpRackLossDetection: Equatable, Sendable {
  public var newlyLostUnits = 0
  public var newlyLostFlights = 0
  public var timer: UInt64?
  public init(newlyLostUnits: Int = 0, newlyLostFlights: Int = 0, timer: UInt64? = nil) {
    self.newlyLostUnits = newlyLostUnits
    self.newlyLostFlights = newlyLostFlights
    self.timer = timer
  }
}

/// A fixed-capacity sequence-ordered flight scoreboard in owner-supplied
/// records. Lookup is by bisection; delivery removes a prefix; SACK walks
/// only overlapped records; RACK walks a send-time linked list and stops
/// where later transmissions begin. No payload bytes live here.
public struct TcpFlightTable {
  private let records: UnsafeMutableBufferPointer<TcpFlightRecord>
  private var oldestSlot = 0
  public private(set) var count = 0
  /// Sequence units neither fully SACKed nor lost: congestion-window
  /// flight size in sequence units.
  public private(set) var outstandingUnits = 0
  /// Application payload bytes still owned by the scoreboard. Unlike
  /// `outstandingUnits` this excludes SYN/FIN control units and is not
  /// reduced by loss or selective acknowledgment: Nagle's question is
  /// whether previously accepted data remains cumulatively unacknowledged.
  public private(set) var payloadBytes = 0
  public private(set) var lostUnits = 0
  public private(set) var selectivelyAcknowledgedUnits = 0
  private var sendFirst = 0
  private var sendLast = 0
  private var firstLostHint = -1

  public init(records: UnsafeMutableBufferPointer<TcpFlightRecord>) {
    self.records = records
  }

  public var capacity: Int { records.count }
  public var isEmpty: Bool { count == 0 }

  private func slot(_ logical: Int) -> Int { (oldestSlot + logical) % capacity }
  private func logical(slot: Int) -> Int { (slot + capacity - oldestSlot) % capacity }

  public func flight(_ logical: Int) -> TcpFlightRecord? {
    guard logical >= 0, logical < count else { return nil }
    return records[slot(logical)]
  }
  public var first: TcpFlightRecord? { flight(0) }
  public var last: TcpFlightRecord? { flight(count - 1) }

  @discardableResult
  private func update(_ logical: Int, _ body: (inout TcpFlightRecord) -> Void) -> Bool {
    guard logical >= 0, logical < count else { return false }
    body(&records[slot(logical)])
    return true
  }

  private mutating func unlinkSendOrder(slot: Int) {
    guard records[slot].inSendOrder else { return }
    let before = records[slot].sendBefore
    let after = records[slot].sendAfter
    if before == 0 {
      sendFirst = after
    } else {
      records[before - 1].sendAfter = after
    }
    if after == 0 {
      sendLast = before
    } else {
      records[after - 1].sendBefore = before
    }
    records[slot].sendBefore = 0
    records[slot].sendAfter = 0
    records[slot].inSendOrder = false
  }

  /// Link a live record in ascending last-sent order. Retransmission moves
  /// it to the tail in the common case; equal or earlier times are placed
  /// exactly so the RACK scan can stop at the first newer transmission.
  private mutating func linkSendOrder(slot: Int) {
    unlinkSendOrder(slot: slot)
    let sent = records[slot].lastSent
    var previous = sendLast
    var following = 0
    while previous != 0, records[previous - 1].lastSent > sent {
      following = previous
      previous = records[previous - 1].sendBefore
    }
    records[slot].sendBefore = previous
    records[slot].sendAfter = following
    records[slot].inSendOrder = true
    if previous == 0 {
      sendFirst = slot + 1
    } else {
      records[previous - 1].sendAfter = slot + 1
    }
    if following == 0 {
      sendLast = slot + 1
    } else {
      records[following - 1].sendBefore = slot + 1
    }
  }

  /// Append a newly transmitted flight. Sequence order is nondecreasing;
  /// retransmission of an old flight uses `noteRetransmission` instead of
  /// appending overlapping sequence space.
  public mutating func append(_ flight: TcpFlightRecord) -> Bool {
    guard capacity > 0, count < capacity, flight.sequenceUnits > 0 else { return false }
    if let last, flight.sequence.isBefore(last.sequence) { return false }
    let slot = slot(count)
    records[slot] = flight
    count += 1
    if flight.outstanding {
      outstandingUnits += flight.sequenceUnits
      linkSendOrder(slot: slot)
    }
    payloadBytes += flight.payloadBytes
    return true
  }

  /// Bisect for the first flight whose end is not before `sequence`.
  private func lowerBoundEnd(_ sequence: TcpSequenceNumber) -> Int {
    guard count > 0, let first = self.first else { return 0 }
    let wanted = first.sequence.distance(to: sequence)
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      let flight = records[slot(middle)]
      let key = first.sequence.distance(to: flight.end)
      if key < wanted {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return low
  }

  /// Index of the first flight overlapping or starting at `sequence`.
  public func indexOverlapping(_ sequence: TcpSequenceNumber) -> Int? {
    let index = lowerBoundEnd(sequence)
    guard index < count else { return nil }
    return index
  }

  /// Consume sequence space up to cumulative acknowledgment `ack`. Flights
  /// wholly retired are passed to `delivered` exactly once before removal;
  /// a partially acknowledged leading flight is advanced in place. Invalid
  /// future ACKs are the caller's protocol decision and must not be passed
  /// here.
  @discardableResult
  public mutating func acknowledgeThrough(
    _ ack: TcpSequenceNumber,
    delivered: (TcpFlightRecord) -> Void = { _ in }
  ) -> TcpCumulativeAcknowledgment {
    var result = TcpCumulativeAcknowledgment()
    while count > 0 {
      let slot = self.slot(0)
      let flight = records[slot]
      guard flight.end.isAtOrBefore(ack) else { break }
      result.sequenceUnits += flight.sequenceUnits
      result.payloadBytes += flight.payloadBytes
      payloadBytes -= flight.payloadBytes
      result.flightsRemoved += 1
      result.newestDelivered = flight
      delivered(flight)
      if flight.outstanding { outstandingUnits -= flight.sequenceUnits }
      if flight.lost { lostUnits -= flight.sequenceUnits }
      selectivelyAcknowledgedUnits -= flight.selectivelyAcknowledgedUnits
      unlinkSendOrder(slot: slot)
      oldestSlot = (oldestSlot + 1) % capacity
      count -= 1
      if firstLostHint >= 0 { firstLostHint -= 1 }
    }

    guard count > 0, let first = self.first, ack.isAfter(first.sequence), ack.isBefore(first.end)
    else { return result }
    var flight = first
    var advance = first.sequence.bytesForward(to: ack)
    guard advance > 0 else { return result }
    // A cumulative ACK is byte-granular and may retire a strict prefix of
    // one wire flight. That prefix is still delivery evidence: report the
    // pre-trim record so RTT/RACK use the original transmission, then keep
    // the remainder as the sole owner of its sequence space.
    delivered(flight)
    result.newestDelivered = flight
    var payloadAdvanced = 0
    var unitsAdvanced = 0
    if flight.includesSyn {
      flight.includesSyn = false
      unitsAdvanced += 1
      advance -= 1
    }
    let payload = min(advance, flight.payloadBytes)
    flight.payloadBytes -= payload
    payloadAdvanced = payload
    unitsAdvanced += payload
    advance -= payload
    if advance > 0, flight.includesFin, flight.payloadBytes == 0 {
      flight.includesFin = false
      unitsAdvanced += 1
    }
    flight.sequence = ack
    let sackCoverage = min(flight.selectivelyAcknowledgedUnits, unitsAdvanced)
    flight.addSelectiveCoverage(-sackCoverage)
    if flight.outstanding { outstandingUnits -= unitsAdvanced }
    if flight.lost { lostUnits -= unitsAdvanced }
    selectivelyAcknowledgedUnits -= sackCoverage
    result.sequenceUnits += unitsAdvanced
    result.payloadBytes += payloadAdvanced
    payloadBytes -= payloadAdvanced
    result.partialFlightAdvanced = true
    records[slot(0)] = flight
    return result
  }

  /// Apply one normalized SACK block. Newly covered sequence units are
  /// charged exactly once against a flight's coverage count; overlapping
  /// flights are passed to `delivered` with their pre-mark metadata. The
  /// caller normalizes blocks within one ACK through `TcpSackSet`, which
  /// is what the wire parser exposes.
  @discardableResult
  public mutating func acknowledgeSelectively(
    _ block: TcpSequenceRange,
    delivered: (TcpFlightRecord) -> Void = { _ in }
  ) -> Int {
    guard !block.isEmpty, count > 0 else { return 0 }
    var newlyCovered = 0
    var index = lowerBoundEnd(block.start)
    while index < count {
      let flight = self.flight(index)!
      guard flight.sequence.isBefore(block.end) else { break }
      if let overlap = TcpSequenceRange(
        start: flight.sequence, length: flight.sequenceUnits
      ).intersection(block), !flight.fullySelectivelyAcknowledged {
        let before = flight.selectivelyAcknowledgedUnits
        let add = min(overlap.length, flight.sequenceUnits - before)
        if add > 0 {
          delivered(flight)
          newlyCovered += add
          selectivelyAcknowledgedUnits += add
          let becameFull = before + add >= flight.sequenceUnits
          _ = update(index) { record in
            record.addSelectiveCoverage(add)
          }
          // `outstanding` is derived from both loss and full SACK coverage,
          // so it cannot be tested after adding coverage: by then a fully
          // covered record is definitionally no longer outstanding. Capture
          // the transition instead.
          if becameFull, flight.outstanding {
            outstandingUnits -= flight.sequenceUnits
            unlinkSendOrder(slot: slot(index))
          }
        }
      }
      index += 1
    }
    return newlyCovered
  }

  /// Mark a flight retransmitted. The record remains the scoreboard owner
  /// of its sequence range; only timing and loss state change. Returning
  /// false means no such logical flight exists.
  @discardableResult
  public mutating func noteRetransmission(
    index: Int, now: UInt64, timestamp: UInt32?, probe: Bool = false
  ) -> Bool {
    guard index >= 0, index < count else { return false }
    let slot = self.slot(index)
    let wasLost = records[slot].lost
    let wasOutstanding = records[slot].outstanding
    records[slot].noteRetransmitted(now: now, timestamp: timestamp)
    records[slot].probe = probe
    if wasLost {
      lostUnits -= records[slot].sequenceUnits
      if !records[slot].fullySelectivelyAcknowledged {
        outstandingUnits += records[slot].sequenceUnits
      }
    } else if !wasOutstanding, records[slot].outstanding {
      outstandingUnits += records[slot].sequenceUnits
    }
    if records[slot].outstanding { linkSendOrder(slot: slot) }
    return true
  }

  /// RFC 8985 step 5. `deliveredSent`/`deliveredEnd` are the most recently
  /// transmitted delivered segment evidence, `roundTripTime` the RACK RTT
  /// and `reorderingWindow` the current adaptive window. The result carries
  /// newly declared loss separately from the reordering timer so congestion
  /// control never mistakes old loss state for a fresh signal.
  @discardableResult
  public mutating func detectRackLosses(
    deliveredSent: UInt64, deliveredEnd: TcpSequenceNumber,
    roundTripTime: UInt64, reorderingWindow: UInt64, now: UInt64
  ) -> TcpRackLossDetection {
    var result = TcpRackLossDetection()
    var link = sendFirst
    while link != 0 {
      let slot = link - 1
      let next = records[slot].sendAfter
      let flight = records[slot]
      // Stop at the first transmission after the delivered edge. Equal
      // timestamps are ordered by sequence end, as RFC 8985 requires.
      let afterDelivered = flight.lastSent > deliveredSent
        || (flight.lastSent == deliveredSent && !flight.end.isBefore(deliveredEnd))
      if afterDelivered { break }
      guard flight.outstanding else {
        link = next
        continue
      }
      let deadline = flight.lastSent &+ roundTripTime &+ reorderingWindow
      if deadline <= now {
        outstandingUnits -= flight.sequenceUnits
        lostUnits += flight.sequenceUnits
        result.newlyLostUnits += flight.sequenceUnits
        result.newlyLostFlights += 1
        records[slot].markLost()
        unlinkSendOrder(slot: slot)
        if firstLostHint < 0 { firstLostHint = logical(slot: slot) }
      } else {
        result.timer = max(result.timer ?? 0, deadline - now)
      }
      link = next
    }
    return result
  }

  /// RFC 8985 RTO rule: the first outstanding segment is always lost;
  /// later segments are lost when RTT plus the reordering window has
  /// elapsed since their last transmission.
  @discardableResult
  public mutating func markLossesOnTimeout(
    roundTripTime: UInt64, reorderingWindow: UInt64, now: UInt64
  ) -> Int {
    var marked = 0
    var firstOutstanding = true
    var index = 0
    while index < count {
      let flight = self.flight(index)!
      guard flight.outstanding else {
        index += 1
        continue
      }
      let overdue = now >= flight.lastSent &+ roundTripTime &+ reorderingWindow
      if firstOutstanding || overdue {
        _ = update(index) { record in record.markLost() }
        unlinkSendOrder(slot: slot(index))
        outstandingUnits -= flight.sequenceUnits
        lostUnits += flight.sequenceUnits
        firstLostHint = min(firstLostHint < 0 ? index : firstLostHint, index)
        marked += 1
        firstOutstanding = false
      }
      index += 1
    }
    return marked
  }

  /// Declare the oldest outstanding flight lost. This is the RFC 5681
  /// fast-retransmit compatibility trigger when duplicate acknowledgment
  /// evidence arrives on a path without enough SACK evidence for RACK to
  /// declare loss by itself.
  @discardableResult
  public mutating func markFirstOutstandingLost() -> (index: Int, flight: TcpFlightRecord)? {
    var index = 0
    while index < count {
      if let flight = flight(index), flight.outstanding {
        let slot = self.slot(index)
        records[slot].markLost()
        unlinkSendOrder(slot: slot)
        outstandingUnits -= flight.sequenceUnits
        lostUnits += flight.sequenceUnits
        firstLostHint = min(firstLostHint < 0 ? index : firstLostHint, index)
        return (index, records[slot])
      }
      index += 1
    }
    return nil
  }

  /// The first flight currently declared lost at or after `index`. A hint
  /// avoids rescanning acknowledged history; the scan itself is bounded by
  /// live flights and moves only forward until retransmission clears loss.
  public func firstLost(from index: Int = 0) -> (index: Int, flight: TcpFlightRecord)? {
    guard lostUnits > 0 else { return nil }
    var at = max(index, firstLostHint)
    while at < count {
      if let flight = flight(at), flight.lost { return (at, flight) }
      at += 1
    }
    return nil
  }

  public mutating func clearLostHint() { firstLostHint = -1 }
}

/// RFC 8985 per-connection RACK state. Sequence comparisons use TCP serial
/// arithmetic; times are nanoseconds in the connection's monotonic clock.
public struct TcpRackState: Equatable, Sendable {
  public private(set) var minimumRoundTripTime: UInt64 = .max
  public private(set) var smoothedRoundTripTime: UInt64 = 0
  public private(set) var rackRoundTripTime: UInt64 = 0
  public private(set) var deliveredSent: UInt64 = 0
  public private(set) var deliveredEnd = TcpSequenceNumber(0)
  public private(set) var deliveredAcknowledgmentTime: UInt64 = 0
  public private(set) var forwardAcknowledged = TcpSequenceNumber(0)
  public private(set) var reorderingSeen = false
  public private(set) var reorderingWindowMultiplier: UInt64 = 1
  public private(set) var reorderingWindowPersist = 0
  public private(set) var dsackRound: TcpSequenceNumber?
  public private(set) var selectivelyAcknowledgedSegments = 0

  public init() {}

  /// RFC 8985 step 2 validity test for delivered retransmissions. A
  /// retransmitted flight is usable only when timestamp evidence names its
  /// last transmission or, lacking that evidence, at least the recent
  /// minimum RTT has passed since that transmission.
  public func usableDelivery(
    _ flight: TcpFlightRecord, acknowledgmentTimestampEcho: UInt32?, now: UInt64
  ) -> Bool {
    guard flight.retransmitted else { return true }
    if let echo = acknowledgmentTimestampEcho, let stamp = flight.timestampValue {
      // Timestamp values are modulo 2^32; serial comparison handles wrap.
      let echoAge = Int32(bitPattern: echo &- stamp)
      if echoAge < 0 { return false }
      return true
    }
    return now >= flight.lastSent && now - flight.lastSent >= minimumRoundTripTime
  }

  /// Record one newly delivered flight in ascending transmit-time order.
  /// Returns the RTT sample when this delivery is admissible measurement
  /// evidence under RFC 8985's spurious-retransmission rules.
  @discardableResult
  public mutating func noteDelivered(
    _ flight: TcpFlightRecord, acknowledgmentTimestampEcho: UInt32?, now: UInt64
  ) -> UInt64? {
    var sample: UInt64?
    if usableDelivery(flight, acknowledgmentTimestampEcho: acknowledgmentTimestampEcho, now: now) {
      let rtt = now > flight.lastSent ? now - flight.lastSent : 0
      if rtt > 0 {
        rackRoundTripTime = rtt
        minimumRoundTripTime = min(minimumRoundTripTime, rtt)
        if smoothedRoundTripTime == 0 {
          smoothedRoundTripTime = rtt
        } else {
          smoothedRoundTripTime = (7 * smoothedRoundTripTime + rtt) / 8
        }
        sample = rtt
      }
      let newer = flight.lastSent > deliveredSent
        || (flight.lastSent == deliveredSent && deliveredEnd.isBefore(flight.end))
      if newer {
        deliveredSent = flight.lastSent
        deliveredEnd = flight.end
        deliveredAcknowledgmentTime = now
      }
    }

    // Step 3 reordering detection: a never-retransmitted segment below the
    // forward-most acknowledgment was delivered out of order.
    if forwardAcknowledged.isBefore(flight.end) {
      forwardAcknowledged = flight.end
    } else if flight.end.isBefore(forwardAcknowledged), !flight.retransmitted {
      reorderingSeen = true
    }
    return sample
  }

  /// Current adaptive reordering window. `segmentsSacked` is the number of
  /// distinct segments currently SACKed; `inRecovery` covers fast and RTO
  /// recovery. DSACK adaptation follows RFC 8985 step 4 exactly: one
  /// linear multiplier step per DSACK round, persisted through sixteen
  /// recoveries and bounded by SRTT.
  public mutating func reorderingWindow(
    hasDuplicateSack: Bool, sendUnacknowledged: TcpSequenceNumber,
    sendNext: TcpSequenceNumber, segmentsSacked: Int,
    duplicateThreshold: Int = 3, inRecovery: Bool, exitingRecovery: Bool
  ) -> UInt64 {
    selectivelyAcknowledgedSegments = segmentsSacked
    if let round = dsackRound, sendUnacknowledged.isAtOrAfter(round) {
      dsackRound = nil
    }
    if dsackRound == nil, hasDuplicateSack {
      dsackRound = sendNext
      reorderingWindowMultiplier += 1
      reorderingWindowPersist = 16
    } else if exitingRecovery {
      reorderingWindowPersist -= 1
      if reorderingWindowPersist <= 0 { reorderingWindowMultiplier = 1 }
    }

    if !reorderingSeen {
      if inRecovery || segmentsSacked >= duplicateThreshold { return 0 }
    }
    let minimum = minimumRoundTripTime == .max ? 1_000_000 : minimumRoundTripTime
    let base = reorderingWindowMultiplier * minimum / 4
    let ceiling = smoothedRoundTripTime == 0 ? UInt64.max : smoothedRoundTripTime
    return min(base, ceiling)
  }

  /// End-of-recovery bookkeeping separate from an ACK that had no DSACK.
  public mutating func noteExitingRecovery() {
    reorderingWindowPersist -= 1
    if reorderingWindowPersist <= 0 { reorderingWindowMultiplier = 1 }
  }
}

/// Tail Loss Probe state and timer arithmetic of RFC 8985 section 7.
public struct TcpTailLossProbe: Equatable, Sendable {
  /// End sequence of the latest unacknowledged probe; nil means no probe
  /// is in flight.
  public private(set) var probeEnd: TcpSequenceNumber?
  public private(set) var probeWasRetransmission = false
  /// Set when a measurement has arrived since the last probe or since
  /// connection start. RFC 8985 requires this before another probe.
  public private(set) var measurementSinceProbe = true

  public init() {}

  public mutating func reset() {
    probeEnd = nil
    probeWasRetransmission = false
    measurementSinceProbe = true
  }

  public mutating func noteRoundTripMeasurement() {
    measurementSinceProbe = true
  }

  /// PTO duration: 2×SRTT, plus the implementation's maximum delayed-ACK
  /// allowance when the flight is one segment, or one second without an
  /// SRTT estimate. The result is clipped so PTO never fires after the RTO
  /// deadline; a zero or negative difference is returned as zero and the
  /// caller lets the RTO win immediately.
  public func probeTimeout(
    smoothedRoundTripTime: UInt64, flightSizeSegments: Int,
    maximumAcknowledgmentDelay: UInt64, now: UInt64, retransmissionDeadline: UInt64
  ) -> UInt64 {
    var pto: UInt64
    if smoothedRoundTripTime > 0 {
      pto = 2 * smoothedRoundTripTime
      if flightSizeSegments == 1 { pto += maximumAcknowledgmentDelay }
    } else {
      pto = 1_000_000_000
    }
    if retransmissionDeadline <= now { return 0 }
    let untilRto = retransmissionDeadline - now
    return min(pto, untilRto)
  }

  /// May a probe be sent now? Both RFC 8985 conditions are enforced: at
  /// most one probe in flight and an unambiguous measurement since it.
  public var mayProbe: Bool { probeEnd == nil && measurementSinceProbe }

  public mutating func noteProbeSent(end: TcpSequenceNumber, retransmission: Bool) {
    probeEnd = end
    probeWasRetransmission = retransmission
    measurementSinceProbe = false
  }

  public enum ProbeAcknowledgment: Equatable, Sendable {
    case none
    /// Duplicate or DSACK evidence proves the original and probe both
    /// arrived; the episode ends without a congestion response.
    case spurious
    /// ACK advanced beyond the probe while it remained unproven: presume
    /// loss and invoke the fast-recovery congestion response.
    case presumedLoss
    /// The probe itself was cumulatively acknowledged with no evidence
    /// either way; its episode ends for probing purposes.
    case acknowledged
  }

  /// Classify acknowledgment evidence against the probe, implementing the
  /// RFC 8985 TLP_process_ack cases exactly. `duplicateAckWithoutSack` and
  /// `dsackMatchesProbe` are separate because they are different proof
  /// shapes on the wire; both end a retransmission episode as spurious.
  public mutating func acknowledge(
    cumulativeAcknowledgment: TcpSequenceNumber,
    duplicateAcknowledgmentWithoutSack: Bool,
    duplicateSackMatchesProbe: Bool
  ) -> ProbeAcknowledgment {
    guard let end = probeEnd,
      cumulativeAcknowledgment.isAtOrAfter(end)
    else { return .none }
    if !probeWasRetransmission {
      probeEnd = nil
      return .acknowledged
    }
    if duplicateSackMatchesProbe {
      probeEnd = nil
      probeWasRetransmission = false
      return .spurious
    }
    if cumulativeAcknowledgment.isAfter(end) {
      probeEnd = nil
      probeWasRetransmission = false
      return .presumedLoss
    }
    if duplicateAcknowledgmentWithoutSack {
      probeEnd = nil
      probeWasRetransmission = false
      return .spurious
    }
    return .none
  }
}

/// The mutually exclusive loss-recovery timer selection of RFC 8985 §8.
/// The connection owns the timer wheel; this value is the exact single
/// next deadline and why it exists.
public enum TcpLossTimer: Equatable, Sendable {
  case none
  case reordering(deadline: UInt64)
  case tailLossProbe(deadline: UInt64)
  case retransmissionTimeout(deadline: UInt64)
  case zeroWindowProbe(deadline: UInt64)

  public var deadline: UInt64? {
    switch self {
    case .none: return nil
    case .reordering(let deadline), .tailLossProbe(let deadline),
      .retransmissionTimeout(let deadline), .zeroWindowProbe(let deadline):
      return deadline
    }
  }
}

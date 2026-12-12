/// The scalar authority shape of one `Launch.complete` call after the
/// syscall dispatcher has copied its five argument words. Object type,
/// rights, handle-table custody and the outcome delivered to the parent all
/// remain with their owners. This contract owns the interpretation that must
/// be identical in every implementation of the call: the launch handle is a
/// nonzero resource name, status is a 32-bit completion value, success carries
/// exactly one nonzero request id plus nonzero process and channel names, and
/// failure carries no handles. A nonzero failure with id zero is the bulk
/// restart answer; a nonzero failure with a nonzero id answers exactly one
/// unanswered request.
///
/// The distinction is load-bearing because zero is not merely an inconvenient
/// encoding here. In id position it selects every unanswered request only for
/// an error, while in handle position it is the mandatory absence marker for
/// failure and impossible input for success. Interpreting those facts after
/// object-owner checks would let table state decide whether a scalar call was
/// even a completion shape; interpreting them here keeps the syscall edge
/// deterministic before any handle can move.
public struct LaunchCompletionContract: Equatable, Sendable {
  /// Raw handle of the launch resource in the caller's table. Type and access
  /// are proved by the object owner; the contract requires only the nonzero
  /// scalar fact shared by every table name.
  public let launch: UInt64
  /// The exact success or failure shape carried by the remaining four words.
  public let answer: LaunchCompletionAnswer

  /// Validate the five copied scalar words as one atomic completion input.
  /// No partial interpretation is returned: a malformed status shape cannot
  /// become a valid handle proof and a malformed handle shape cannot become a
  /// valid request-id lookup.
  public static func assess(
    launch: UInt64,
    id: UInt64,
    status: UInt64,
    process: UInt64,
    channel: UInt64
  ) -> LaunchCompletionAssessment {
    guard launch != 0 else { return .refused(.zeroLaunchHandle) }
    guard status >> 32 == 0 else { return .refused(.statusOutOfRange(status)) }
    let error = UInt32(truncatingIfNeeded: status)
    if error == 0 {
      guard id != 0 else { return .refused(.successWithZeroRequestID) }
      guard process != 0 else { return .refused(.successWithZeroProcessHandle) }
      guard channel != 0 else { return .refused(.successWithZeroChannelHandle) }
      return .valid(
        LaunchCompletionContract(
          launch: launch,
          answer: .success(id: id, process: process, channel: channel)))
    }
    guard process == 0 else { return .refused(.failureWithProcessHandle(process)) }
    guard channel == 0 else { return .refused(.failureWithChannelHandle(channel)) }
    let answer: LaunchCompletionAnswer = id == 0
      ? .failAll(error: error)
      : .failOne(id: id, error: error)
    return .valid(LaunchCompletionContract(launch: launch, answer: answer))
  }

  /// Assess an exact dispatcher argument-word buffer in public call order.
  /// Wrong width is malformed input before any word can become launch,
  /// request or handle evidence; exact-width input is projected through the
  /// same atomic scalar assessment as the five-argument spelling.
  public static func assess(
    words: UnsafeBufferPointer<UInt64>
  ) -> LaunchCompletionAssessment {
    guard words.count == argumentCount else {
      return .refused(.wrongArgumentCount(actual: words.count))
    }
    return unsafe assess(
      launch: words[0], id: words[1], status: words[2],
      process: words[3], channel: words[4])
  }

  /// Whether the scalar authority invariants hold. `assess` never produces an
  /// invalid value; rechecking here keeps canonical encoding total even when
  /// module-internal composition constructed the contract without decoding.
  public var isValid: Bool {
    guard launch != 0 else { return false }
    switch answer {
    case let .success(id, process, channel):
      return id != 0 && process != 0 && channel != 0
    case let .failOne(id, error):
      return id != 0 && error != 0
    case let .failAll(error):
      return error != 0
    }
  }

  /// Emit the five syscall argument words in call order. The contract is
  /// revalidated before the first write and the destination must have exactly
  /// the call's arity, so neither an invalid contract nor an undersized
  /// destination can expose a prefix that looks like a shorter completion.
  public func writeArguments(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard isValid, output.count == LaunchCompletionContract.argumentCount else { return false }
    output[0] = launch
    switch answer {
    case let .success(id, process, channel):
      output[1] = id
      output[2] = 0
      output[3] = process
      output[4] = channel
    case let .failOne(id, error):
      output[1] = id
      output[2] = UInt64(error)
      output[3] = 0
      output[4] = 0
    case let .failAll(error):
      output[1] = 0
      output[2] = UInt64(error)
      output[3] = 0
      output[4] = 0
    }
    return true
  }

  /// The number of scalar words in the train-private `Launch.complete` call:
  /// launch resource, request id, status, process handle and channel handle.
  public static let argumentCount = 5
}

/// The validated answer half of `Launch.complete`. The error value is always
/// nonzero in both failure cases; success is identified by the zero status
/// word rather than by a separate Boolean.
public enum LaunchCompletionAnswer: Equatable, Sendable {
  /// One launch succeeded. The two names must move together into the parent's
  /// table or not at all; their object types and Transfer rights are proved
  /// by the object owner before any move.
  case success(id: UInt64, process: UInt64, channel: UInt64)
  /// One unanswered request failed with this nonzero error.
  case failOne(id: UInt64, error: UInt32)
  /// Every request currently taken by this Launcher failed with this nonzero
  /// error. This is the restart-after-crash form and is deliberately unavailable
  /// for success, where id zero has no meaningful set of processes to install.
  case failAll(error: UInt32)

  /// Whether this answer is the bulk failure form.
  public var isBulkFailure: Bool {
    if case .failAll = self { return true }
    return false
  }
}

public enum LaunchCompletionIssue: Equatable, Sendable {
  case wrongArgumentCount(actual: Int)
  case zeroLaunchHandle
  case statusOutOfRange(UInt64)
  case successWithZeroRequestID
  case successWithZeroProcessHandle
  case successWithZeroChannelHandle
  case failureWithProcessHandle(UInt64)
  case failureWithChannelHandle(UInt64)
}

public enum LaunchCompletionAssessment: Equatable, Sendable {
  case valid(LaunchCompletionContract)
  case refused(LaunchCompletionIssue)
}

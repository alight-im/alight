/// The task-owned object-information topics of LibTessera section 11.2.
/// Object.info uses the object type number as its topic, so thread, process
/// and job information occupy the same closed numbers as the public object
/// model. Numbers outside this set are not malformed input; they are topics
/// owned by another object package or by no package at all.
public enum TaskObjectInformationTopic: UInt32, Equatable, Sendable {
  case thread = 7
  case process = 8
  case job = 9

  /// Byte count of the only version-one record this task owner publishes
  /// for the topic. Record layout remains with the canonical wire codec;
  /// this projection exists so post-authority sizing is not restated by an
  /// object-information provider.
  public var versionOneByteCount: UInt64 {
    switch self {
    case .thread: UInt64(ThreadInformationWire.byteCount)
    case .process: UInt64(ProcessInformationWire.byteCount)
    case .job: UInt64(JobInformationWire.byteCount)
    }
  }
}

/// Topic evidence projected from one width-exact Object.info scalar word.
/// `.other` preserves the exact public number without making it task-owner
/// evidence; a generic object-information router can therefore distinguish
/// malformed scalar width from a well-formed topic this package does not own.
public enum TaskObjectInformationTopicEvidence: Equatable, Sendable {
  case task(TaskObjectInformationTopic)
  case other(UInt32)
}

/// Canonical scalar geometry of one Object.info invocation as it reaches a
/// task-owned information edge.
///
/// The public call carries exactly five argument-register words: object
/// handle, topic, version, output base and output byte capacity. Topic and
/// version are UInt32 wire scalars even though registers are 64 bits wide;
/// any nonzero high half is malformed input. The object handle remains
/// opaque object-owner evidence, including zero, because handle validity,
/// type, Inspect rights and object lifetime have their own public error
/// mapping.
///
/// Output geometry is byte granular. A nonzero capacity must describe one
/// overflow-free extent wholly inside the caller's user range before object
/// authority is consumed. A zero capacity performs no user-memory access, so
/// its address need not name the user range; the object owner will normally
/// answer BufferTooSmall with the record size after authority and version
/// evidence succeed.
public struct TaskObjectInformationScalarContract: Equatable, Sendable {
  public static let argumentCount = 5

  /// Opaque object handle word. The object owner proves identity, type and
  /// Inspect rights after this scalar assessment.
  public let object: UInt64
  /// Width-exact topic scalar.
  public let topic: UInt32
  /// Width-exact wire-version scalar.
  public let version: UInt32
  /// Base of the caller-claimed output byte buffer.
  public let outputAddress: UInt64
  /// Byte capacity claimed by the caller.
  public let outputCapacity: UInt64
  /// Exclusive end of the nonzero validated output extent. Zero-capacity
  /// input performs no access and therefore carries no range proof.
  public let outputEnd: UInt64?
  /// Topic classification without ownership substitution.
  public let topicEvidence: TaskObjectInformationTopicEvidence

  private init(
    object: UInt64,
    topic: UInt32,
    version: UInt32,
    outputAddress: UInt64,
    outputCapacity: UInt64,
    outputEnd: UInt64?,
    topicEvidence: TaskObjectInformationTopicEvidence
  ) {
    self.object = object
    self.topic = topic
    self.version = version
    self.outputAddress = outputAddress
    self.outputCapacity = outputCapacity
    self.outputEnd = outputEnd
    self.topicEvidence = topicEvidence
  }

  /// Total allocation-free scalar validation. No object lookup and no user
  /// memory access occurs here. A well-formed foreign topic remains valid
  /// scalar input; ownership and version availability are later evidence.
  public static func assess(
    object: UInt64,
    topicWord: UInt64,
    versionWord: UInt64,
    outputAddress: UInt64,
    outputCapacity: UInt64,
    userRange: Range<UInt64>
  ) -> TaskObjectInformationScalarAssessment {
    guard let topic = UInt32(exactly: topicWord),
      let version = UInt32(exactly: versionWord)
    else { return .refused }

    let end: UInt64?
    if outputCapacity == 0 {
      end = nil
    } else {
      guard userRange.lowerBound < userRange.upperBound,
        outputAddress >= userRange.lowerBound,
        outputAddress < userRange.upperBound,
        outputCapacity <= userRange.upperBound - outputAddress
      else { return .refused }
      end = outputAddress + outputCapacity
    }

    let evidence: TaskObjectInformationTopicEvidence
    if let taskTopic = TaskObjectInformationTopic(rawValue: topic) {
      evidence = .task(taskTopic)
    } else {
      evidence = .other(topic)
    }
    return .valid(TaskObjectInformationScalarContract(
      object: object,
      topic: topic,
      version: version,
      outputAddress: outputAddress,
      outputCapacity: outputCapacity,
      outputEnd: end,
      topicEvidence: evidence))
  }

  /// Assess an exact dispatcher argument-word buffer. Wrong width is
  /// malformed input before any word becomes object or memory evidence.
  public static func assess(
    words: UnsafeBufferPointer<UInt64>,
    userRange: Range<UInt64>
  ) -> TaskObjectInformationScalarAssessment {
    guard words.count == argumentCount else { return .refused }
    return unsafe assess(
      object: words[0],
      topicWord: words[1],
      versionWord: words[2],
      outputAddress: words[3],
      outputCapacity: words[4],
      userRange: userRange)
  }

  /// Exact public argument-word projection.
  public var argumentWords: (UInt64, UInt64, UInt64, UInt64, UInt64) {
    (object, UInt64(topic), UInt64(version), outputAddress, outputCapacity)
  }

  /// Write the exact public argument words. The destination width must be
  /// the complete scalar width; false is returned before writing word one
  /// when it is not, so neither a short nor an overwide destination can
  /// expose a prefix as a complete Object.info input.
  @discardableResult
  public func writeArguments(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == Self.argumentCount else { return false }
    output[0] = object
    output[1] = UInt64(topic)
    output[2] = UInt64(version)
    output[3] = outputAddress
    output[4] = outputCapacity
    return true
  }

  /// Project this valid scalar shape through task-topic ownership and the
  /// version-one publication surface. A foreign topic is not an error at
  /// this layer: another object owner may define it. A task topic with any
  /// other version is unsupported object evidence, while the caller's
  /// already validated output capacity is deliberately not reinterpreted as
  /// scalar geometry here.
  public func taskRequest() -> TaskObjectInformationRequestAssessment {
    switch topicEvidence {
    case .other(let topic):
      return .foreignTopic(topic)
    case .task(let topic):
      guard version == 1 else { return .unsupportedVersion(version) }
      return .valid(TaskObjectInformationRequest(
        scalar: self,
        topic: topic,
        requiredByteCount: topic.versionOneByteCount))
    }
  }
}

/// Total scalar assessment. Refusal is malformed input only; it never
/// encodes handle validity, rights, topic ownership, version availability
/// or object state.
public enum TaskObjectInformationScalarAssessment: Equatable, Sendable {
  case valid(TaskObjectInformationScalarContract)
  case refused
}

/// One version-one task-owned Object.info request after scalar shape and
/// topic/version evidence have succeeded. Capacity sufficiency is still an
/// explicit post-authority outcome so BufferTooSmall cannot be confused with
/// malformed input.
public struct TaskObjectInformationRequest: Equatable, Sendable {
  public let scalar: TaskObjectInformationScalarContract
  public let topic: TaskObjectInformationTopic
  public let requiredByteCount: UInt64

  /// The public sizing answer implied by the already validated caller
  /// capacity. No byte is written by this predicate; publication remains the
  /// exact owner-composed wire edge of TA-127.
  public var outputSizing: TaskObjectInformationOutputSizing {
    scalar.outputCapacity >= requiredByteCount
      ? .sufficient
      : .tooSmall(required: requiredByteCount)
  }
}

/// Version-one output capacity evidence for one task-owned information
/// record. `.tooSmall` carries the complete required size exactly as the
/// Object.info error detail does.
public enum TaskObjectInformationOutputSizing: Equatable, Sendable {
  case sufficient
  case tooSmall(required: UInt64)
}

/// Topic/version projection of one valid Object.info scalar shape.
public enum TaskObjectInformationRequestAssessment: Equatable, Sendable {
  case valid(TaskObjectInformationRequest)
  case foreignTopic(UInt32)
  case unsupportedVersion(UInt32)
}

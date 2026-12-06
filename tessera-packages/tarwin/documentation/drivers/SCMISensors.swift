import DocKit

/// Conceptual documentation for the SCMI platform-sensor service.
///
/// This page explains the semantic boundary between platform sensor wire
/// evidence and Tarwin resource indexes, the exactness requirements for
/// units and intervals, and the evidence limits of the implementation.
@DocPage(title: "SCMI platform sensors", path: "tarwin/drivers/scmi-sensors")
enum SCMISensorDrivers {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    SCMI sensors are platform resources, not user-facing motion or environmental devices. The driver therefore exposes a `PlatformSensor` service to the platform manager rather than inventing a user-sensor device class. Its job is narrow and exact: translate the manager's zero-based resource index into the platform identifier, preserve the platform's measurement representation, and refuse malformed or unsupported evidence without writing a command to the channel.
    """#)

    DocText("Resource evidence").docHeading(1).tocID("resource-evidence")

    DocText(#"""
    Sensor identifiers are wire evidence and may be sparse. They are never valid manager resource indexes merely because they are small integers. Discovery enumerates sensor descriptions in platform order and the family uses that immutable order as the zero-based inventory for the device epoch. Every later operation looks up the validated description and sends its platform identifier. Duplicate identifiers, missing descriptions and paginated inventories that never terminate are contradictory platform evidence, not input for heuristic correction.
    """#)

    DocText(#"""
    Discovery is deliberately exact. Measurement type, signed decimal scale, axis count, trip-point count, asynchronous and continuous-update support, timestamp exponent, power cost, resolution and range remain separate fields. The implementation does not convert values through floating point, because that would erase representational distinctions the platform may depend on and can overflow or lose exact wire evidence.
    """#)

    DocText("Axes and names").docHeading(1).tocID("axes-names")

    DocText(#"""
    A version 3 sensor may be a vector of axes. Axis identifiers are also wire evidence; the family reports axes in platform order and reads exactly one sample per axis. Scalar sensors keep scalar extended attributes, while multi-axis sensors keep resolution and range evidence on each axis. A malformed shape, a scalar platform answer for a multi-axis description or the wrong number of reading words is hardware evidence rather than a partially valid sample.
    """#)

    DocText(#"""
    Short names are fixed wire fields. Long names require the version 3 extended-name command and are combined exactly; an absent or malformed extended name is not replaced by a vendor-looking guess. Axis names have the same boundary. This keeps user-visible strings traceable to platform evidence and prevents accidental fabrication of hardware identity.
    """#)

    DocText("Intervals and readings").docHeading(1).tocID("intervals-readings")

    DocText(#"""
    Update intervals are represented as a seconds mantissa and signed power-of-ten exponent. Version 3 sensors may expose either a discrete list or the wire's lowest/highest/step triple; version 2 sensors carry one interval in the high attributes word. The implementation preserves either form without expanding a segmented interval into an invented sequence. Configuration uses the same exact representation and rejects values that do not fit the wire before touching shared memory.
    """#)

    DocText(#"""
    Synchronous reads return signed 64-bit samples. In version 3 each sample carries the protocol's timestamp fields; a zero timestamp means no timestamp evidence and is exposed as absent rather than as time zero. The current implementation performs synchronous reads only. The protocol's delayed completion and event-notification lanes remain separate transport work and must not be claimed as implemented.
    """#)

    DocText("Failure and acceptance evidence").docHeading(1).tocID("failure-evidence")

    DocText(#"""
    Refusals are ordered. Bad resource indexes, impossible rounding values, missing trip points and intervals that cannot be encoded are caller errors before channel access. Platform statuses such as unsupported and invalid parameters remain distinct driver errors. Malformed inventory or answer shape poisons the operation as hardware evidence. Device removal is terminal through the same SCMI agent state as the other protocols.
    """#)

    DocText(#"""
    The package simulation demonstrates paginated discovery, sparse identifiers, exact negative scales, scalar and multi-axis reads, timestamps, configuration round-trips, trip-point encoding, version 2 behavior and malformed inventory refusal. This is development evidence for wire parity and driver behavior. It is neither physical-sensor acceptance nor proof of a platform firmware implementation; those remain future hardware evidence obligations.
    """#)
  }
}

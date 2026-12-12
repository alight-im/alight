import FuzzCore
import TarwinPackaging

/// Malformed-input harness for the release-package discovery documents
/// (Tarwin sections 29, 33 and 36): TRM1 metadata and TRC1 mirror catalogs
/// arrive from release storage or a mirror before installation authentication.
///
/// Byte 0 picks the surface:
///
///   0  one raw TRM1 metadata document
///   1  one raw TRC1 catalog document
///   2  a bounded mutation of a valid TRM1 document
///   3  a bounded mutation of a valid TRC1 catalog
///   4  catalog construction from ordered or hostile TRM1 inputs
public enum PackagingFuzz: FuzzTarget {
  public static let name = "packaging"
  public static let surface = "train-release-metadata-catalog"
  public static let maximumInputBytes = 1 + trainReleaseMetadataMaximumBytes
  public static let failureVocabulary = [
    "malformed-metadata-accepted", "valid-metadata-refused", "metadata-roundtrip-differs",
    "metadata-oracle-mismatch", "metadata-fields-differ",
    "malformed-catalog-accepted", "valid-catalog-refused", "catalog-roundtrip-differs",
    "catalog-oracle-mismatch", "catalog-fields-differ",
    "sound-catalog-construction-refused", "invalid-catalog-construction-accepted",
    "catalog-construction-order-differs", "catalog-construction-binding-differs",
    "catalog-construction-not-canonical",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 5 {
    case 0:
      return fuzzEvaluateMetadataDocument(bytes.rest(), outcomeName: "metadata-document")
    case 1:
      return fuzzEvaluateCatalogDocument(bytes.rest(), outcomeName: "catalog-document")
    case 2:
      return fuzzEvaluateMetadataMutation(&bytes)
    case 3:
      return fuzzEvaluateCatalogMutation(&bytes)
    default:
      return fuzzEvaluateCatalogConstruction(&bytes)
    }
  }

  public static func seeds() -> [[UInt8]] {
    func repairedMetadata(_ mutate: (inout [UInt8]) -> Void) -> [UInt8] {
      var document = fuzzEncodedMetadata(editionCount: 2)
      mutate(&document)
      fuzzRepairTrailer(&document, trailerBytes: trainReleaseMetadataTrailerBytes)
      return document
    }
    func damagedMetadata(_ mutate: (inout [UInt8]) -> Void) -> [UInt8] {
      var document = fuzzEncodedMetadata(editionCount: 2)
      mutate(&document)
      return document
    }

    var seeds: [[UInt8]] = []
    seeds.append([0] + fuzzEncodedMetadata(editionCount: 2))
    seeds.append([0] + fuzzEncodedMetadata(editionCount: trainReleaseMetadataMaximumEditions))
    seeds.append([0] + repairedMetadata { $0[170] = 2 })
    seeds.append([0] + repairedMetadata {
      let base = trainReleaseMetadataHeaderBytes + trainReleaseMetadataRecordBytes
      for index in 0..<32 { $0[base + index] = 0 }
    })
    seeds.append([0] + repairedMetadata { $0[12] &= ~1 })
    seeds.append([0] + repairedMetadata { $0[14] = 1 })
    seeds.append([0] + damagedMetadata {
      $0[$0.count - trainReleaseMetadataTrailerBytes] ^= 1
    })
    seeds.append([0])
    seeds.append([0] + Array(fuzzEncodedMetadata(editionCount: 2).dropLast()))

    seeds.append([1] + fuzzEncodedCatalog())
    seeds.append([1] + {
      var entry = fuzzCatalogEntries()[0]
      entry.releasePrefix = "/" + String(repeating: "a", count: 510) + "/"
      return encodeTrainReleaseCatalog(TrainReleaseCatalog(entries: [entry]))
    }())
    seeds.append([1] + fuzzRootCatalogDocument())
    seeds.append([1] + fuzzNestedCatalogDocument())
    seeds.append([1] + fuzzDuplicateCatalogDocument())
    seeds.append([1] + {
      var document = fuzzEncodedCatalog()
      document[16 + 1] = 13
      fuzzRepairTrailer(&document, trailerBytes: trainReleaseCatalogTrailerBytes)
      return document
    }())
    seeds.append([1] + {
      var document = fuzzEncodedCatalog()
      document[16 + trainReleaseCatalogFixedRecordBytes + 1] = 0x2f
      fuzzRepairTrailer(&document, trailerBytes: trainReleaseCatalogTrailerBytes)
      return document
    }())
    seeds.append([1] + {
      var document = fuzzEncodedCatalog()
      document[document.count - trainReleaseCatalogTrailerBytes] ^= 1
      return document
    }())
    seeds.append([1])
    seeds.append([1] + Array(fuzzEncodedCatalog().dropLast()))

    for variant in 0..<UInt8(16) {
      for repair in [UInt8(0), UInt8(1)] {
        seeds.append([2, variant, repair, 1, 2])
        seeds.append([3, variant, repair, 1, 2])
      }
    }
    for variant in 0..<UInt8(9) {
      for selector in [UInt8(0), UInt8(1), UInt8(3)] {
        seeds.append([4, variant, selector])
      }
    }
    return seeds
  }
}

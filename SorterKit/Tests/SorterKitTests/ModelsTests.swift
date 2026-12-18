import Foundation
import Testing
@testable import SorterKit

@Suite struct ModelsPersistenceTests {
    func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil))
        return try Data(contentsOf: url)
    }

    @Test func realModelsJSONRoundTripsLosslessly() throws {
        let data = try fixture("models.json")
        let models = try JSONDecoder().decode([HeadstampModel].self, from: data)
        #expect(models.count == 3)
        #expect(models.allSatisfy { $0.headstamps.count >= 25 })
        #expect(models.allSatisfy { !$0.processingMigrated })

        let reencoded = try JSONEncoder().encode(models)
        let again = try JSONDecoder().decode([HeadstampModel].self, from: reencoded)
        // Compare every field (== on the types only compares ids).
        let a = try JSONSerialization.jsonObject(with: JSONEncoder().encode(models)) as! NSArray
        let b = try JSONSerialization.jsonObject(with: JSONEncoder().encode(again)) as! NSArray
        #expect(a == b)

        // Every key in the original file survives.
        let original = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        let encoded = try JSONSerialization.jsonObject(with: reencoded) as! [[String: Any]]
        for (o, e) in zip(original, encoded) {
            #expect(Set(o.keys).isSubset(of: Set(e.keys)))
        }
    }

    @Test func missingFieldsFallBackToDefaults() throws {
        let json = #"[{"id":"7C3B1F0E-1111-4C1D-9F00-000000000001","name":"Only name"}]"#
        let models = try JSONDecoder().decode([HeadstampModel].self, from: Data(json.utf8))
        #expect(models.first?.name == "Only name")
        #expect(models.first?.processingMode == .color)
        #expect(models.first?.headstamps.isEmpty == true)
    }

    @Test func unknownEnumValueFallsBack() throws {
        let json = #"{"processingMode":"Sepia","circleX":1012}"#
        let config = try JSONDecoder().decode(ImageProcessingConfig.self, from: Data(json.utf8))
        #expect(config.processingMode == .color)
        #expect(config.circleX == 1012)
    }

    @Test func realImageProcessingConfigDecodes() throws {
        let config = try JSONDecoder().decode(ImageProcessingConfig.self, from: fixture("imageProcessingConfig.json"))
        #expect(config.detectionMode == .automatic)
    }

    @Test func emptySettingsDecodeToDefaults() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(s.hardware == HardwareConfig())
        #expect(s.run.runMode == .highestAverage)
    }
}

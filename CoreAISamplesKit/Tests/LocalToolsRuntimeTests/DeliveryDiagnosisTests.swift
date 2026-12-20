import Foundation
import Testing

@testable import LocalToolsRuntime

@Suite(.timeLimit(.minutes(3)))
struct DeliveryDiagnosisTests {
    @Test("DD-02 Advice is limited to six fixed values and invalid model choices are rejected")
    func serviceChoices() async throws {
        let labels = ["signing", "build", "apple", "network", "implementation", "unknown"]
        for (index, label) in labels.enumerated() {
            let result = try await DeliveryDiagnosis.classify("Archive failed") { _ in index }
            #expect(result == .category(label))
        }
        for invalid in [-1, labels.count] {
            await #expect(throws: LocalToolFailure.failed) {
                try await DeliveryDiagnosis.classify("Archive failed") { _ in invalid }
            }
        }
    }

    @Test("DD-03 An unregistered JEV model cannot produce delivery advice")
    func missingModel() async throws {
        let tool = try #require(LocalTool(rawValue: "diagnoseDelivery"))
        #expect(tool.modelID == "jev-27b")
        let service = LocalToolService(
            library: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        #expect(await service.handle(tool, text: " ") == .failure(.invalid))
        #expect(await service.handle(tool, text: "Archive failed") == .failure(.unavailable))
        #expect(await service.resident == nil)
    }

    @Test(
        "DD-02 Registered JEV can classify a synthetic delivery failure locally",
        .enabled(if: ProcessInfo.processInfo.environment["COREAI_DELIVERY_LIBRARY"] != nil))
    func registeredModel() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["COREAI_DELIVERY_LIBRARY"])
        let service = LocalToolService(library: URL(filePath: path))
        let result = await service.handle(
            .diagnoseDelivery, text: "Application delivery (macos): failed. Observed stage or issue: signing.")
        guard case .category(let value) = result else {
            Issue.record("Expected a JEV recommendation, got \(result)")
            return
        }
        #expect(value == "signing")
    }
}

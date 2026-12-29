import Foundation
import Testing
@testable import Markintosh

@Test func datesAndReorderedValuesDoNotLookLikeReversals() async throws {
    let differences = try await SignChange.compare(
        "2026-03-09 Beach-17 - 7 +1 −1", "−1 +1 +03 +09 +17 +7")
    #expect(differences.isEmpty)
    let abbreviated = try await SignChange.compare("−2.50kg −14%net −2.5% −17", "+2 +2.50 +14 +2.5 +17%")
    #expect(abbreviated.isEmpty)
}

@Test func highlightsOnlyUniqueChangedSignsInDraftUTF16() async throws {
    let draft = "🦦 -2.50 +2.50 +2.50 -1,8%"
    let changes = try await SignChange.compare("−2.50 +2.50 -2.50 +1,8%", draft)
    #expect(changes == [
        SignChange(before: "−2.50", after: "+2.50", selection: nil),
        SignChange(before: "+1,8%", after: "−1,8%", selection: (draft as NSString).range(of: "-1,8%")),
    ])
}

@Test func reviewCatchesDroppedAndNewMinusSignsWithoutAssumingAPlus() async throws {
    let draft = "📄 | Coast | 12.40 | −3,60% | 7 |"
    let changes = try await SignChange.compare("| Coast | -12.40 | 3,60% | −7 |", draft)
    #expect(changes == [
        SignChange(before: "−12.40", after: "12.40", selection: (draft as NSString).range(of: "12.40")),
        SignChange(before: "3,60%", after: "−3,60%", selection: (draft as NSString).range(of: "−3,60%")),
        SignChange(before: "−7", after: "7", selection: (draft as NSString).range(of: "7")),
    ])
    let repeated = try await SignChange.compare("−2.25 2.25", "2.25 2.25")
    #expect(repeated == [SignChange(before: "−2.25", after: "2.25", selection: nil)])
}

@Test func unsignedAmountsMustBeComparableAcrossBothReadings() async throws {
    let draft = "16.2 16.2 | 2026-03-09 | Point7 | 35kg | ID-92 | 1.6% | 0.30 | 4"
    let changes = try await SignChange.compare(
        "−16.2 | −2026 −03 −09 | −7 | −35 | −92 | −1.6 | −0.3 | +4", draft)
    #expect(changes.isEmpty)
    let reordered = try await SignChange.compare("−0.2 0.2 +0.2", "+0.2 0.2 −0.2")
    #expect(reordered.isEmpty)
    let formatting = try await SignChange.compare("−1.5 1.5", "+1.5")
    #expect(formatting.isEmpty)
}

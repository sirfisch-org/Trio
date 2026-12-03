import Foundation
import Testing

@testable import Trio

/// Fork addition: tests for the step-based Treatments screen's own rules (`TreatmentsStepFlow`).
///
/// Bolus math is not re-tested here: the step flow calls the same
/// `Treatments.StateModel.calculateInsulin()` / `BolusCalculationManager` as the classic screen,
/// which `BolusCalculatorTests` covers.
@Suite("Treatments Step Flow Tests") struct TreatmentsStepFlowTests {
    typealias Flow = TreatmentsStepFlow
    typealias Step = TreatmentsStepFlow.Step

    /// Generous limits so tests only trip a limit when they mean to.
    private func entry(
        carbs: Decimal = 0,
        fat: Decimal = 0,
        protein: Decimal = 0,
        bolus: Decimal = 0,
        externalInsulin: Bool = false,
        reminderMinutes: Decimal = 0,
        maxBolus: Decimal = 10,
        maxCarbs: Decimal = 250,
        maxFat: Decimal = 100,
        maxProtein: Decimal = 100
    ) -> Flow.Entry {
        Flow.Entry(
            carbs: carbs,
            fat: fat,
            protein: protein,
            bolus: bolus,
            externalInsulin: externalInsulin,
            mealTimeReminderMinutes: reminderMinutes,
            maxBolus: maxBolus,
            maxCarbs: maxCarbs,
            maxFat: maxFat,
            maxProtein: maxProtein
        )
    }

    // MARK: - Navigation

    @Test("Steps run Meal, Bolus, Review in order") func testStepOrder() {
        #expect(Step.allCases == [.meal, .bolus, .review])
        #expect(Step.meal.next == .bolus)
        #expect(Step.bolus.next == .review)
        #expect(Step.review.next == nil)
        #expect(Step.review.isLast)
        #expect(!Step.meal.isLast)
    }

    @Test("Back goes one step at a time and stops at Meal") func testPreviousStep() {
        #expect(Step.review.previous == .bolus)
        #expect(Step.bolus.previous == .meal)
        #expect(Step.meal.previous == nil)
    }

    @Test("Every step dot can jump to every step") func testJumpAnywhere() {
        for from in Step.allCases {
            for to in Step.allCases {
                #expect(Flow.canJump(from: from, to: to))
            }
        }
    }

    // MARK: - Bolus field

    @Test("Bolus field starts empty even when a recommendation exists") func testBolusStartsEmpty() {
        #expect(Flow.initialBolus == 0)
    }

    @Test("Tapping the recommendation copies it into the bolus field") func testTapRecommendation() {
        #expect(Flow.bolusAfterTappingRecommendation(3.2) == 3.2)
        #expect(Flow.bolusAfterTappingRecommendation(0) == 0)
        #expect(Flow.bolusAfterTappingRecommendation(-1) == 0)
    }

    @Test("Recommendation is tappable only when it would change the bolus") func testCanUseRecommendation() {
        #expect(Flow.canUseRecommendation(recommended: 3, currentBolus: 0))
        #expect(Flow.canUseRecommendation(recommended: 3, currentBolus: 2))
        #expect(!Flow.canUseRecommendation(recommended: 3, currentBolus: 3))
        #expect(!Flow.canUseRecommendation(recommended: 0, currentBolus: 0))
    }

    // MARK: - Time

    @Test("Time left at Now is the time the screen opened, like the classic screen") func testSubmissionDateNow() {
        let openedAt = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Flow.submissionDate(userPickedDate: nil, screenOpenedAt: openedAt) == openedAt)
    }

    @Test("A time the user picked is kept") func testSubmissionDatePicked() {
        let picked = Date(timeIntervalSince1970: 1_700_000_000)
        let openedAt = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Flow.submissionDate(userPickedDate: picked, screenOpenedAt: openedAt) == picked)
    }

    // MARK: - Limits

    @Test("No limit issue within limits") func testWithinLimits() {
        #expect(Flow.limitIssue(for: entry(carbs: 50, fat: 10, protein: 10, bolus: 5)) == nil)
    }

    @Test("Pump bolus over Max Bolus is flagged") func testPumpBolusLimit() {
        #expect(Flow.limitIssue(for: entry(bolus: 11)) == .pumpBolus(max: 10))
    }

    @Test("External insulin uses three times Max Bolus") func testExternalBolusLimit() {
        #expect(Flow.limitIssue(for: entry(bolus: 11, externalInsulin: true)) == nil)
        #expect(Flow.limitIssue(for: entry(bolus: 31, externalInsulin: true)) == .externalBolus(max: 30))
    }

    @Test("Carb, fat and protein limits are flagged") func testMacroLimits() {
        #expect(Flow.limitIssue(for: entry(carbs: 251)) == .carbs(max: 250))
        #expect(Flow.limitIssue(for: entry(fat: 101)) == .fat(max: 100))
        #expect(Flow.limitIssue(for: entry(protein: 101)) == .protein(max: 100))
    }

    @Test("Bolus limit is reported before carb limit, like the classic screen") func testLimitOrder() {
        #expect(Flow.limitIssue(for: entry(carbs: 251, bolus: 11)) == .pumpBolus(max: 10))
    }

    // MARK: - Log button title (matches the classic screen)

    @Test("Log button title for each combination of entries") func testLogButtonTitles() {
        let enactBolus = String(localized: "Enact Bolus")
        #expect(Flow.logButtonTitle(for: entry(carbs: 45, fat: 10, bolus: 3)) == String(localized: "Log Meal and \(enactBolus)"))
        #expect(Flow.logButtonTitle(for: entry(carbs: 45, bolus: 3)) == String(localized: "Log Carbs and \(enactBolus)"))
        #expect(Flow.logButtonTitle(for: entry(protein: 20, bolus: 3)) == String(localized: "Log FPU and \(enactBolus)"))
        #expect(Flow.logButtonTitle(for: entry(bolus: 3)) == String(localized: "Enact Bolus"))
        #expect(Flow.logButtonTitle(for: entry(bolus: 3, externalInsulin: true)) == String(localized: "Log External Insulin"))
        #expect(Flow.logButtonTitle(for: entry(carbs: 45, fat: 10)) == String(localized: "Log Meal"))
        #expect(Flow.logButtonTitle(for: entry(carbs: 45)) == String(localized: "Log Carbs"))
        #expect(Flow.logButtonTitle(for: entry(fat: 10)) == String(localized: "Log FPU"))
        #expect(Flow.logButtonTitle(for: entry()) == String(localized: "Continue Without Treatment"))
        #expect(Flow.logButtonTitle(for: entry(reminderMinutes: 15)) == String(localized: "Start Meal-Time Reminder"))
    }

    @Test("Carbs entered with an empty bolus logs carbs only") func testCarbsOnlyDefault() {
        // The common case the empty bolus default exists for: carbs now, the loop doses later.
        let carbsOnly = entry(carbs: 50, bolus: Flow.initialBolus)
        #expect(!carbsOnly.hasInsulin)
        #expect(Flow.logButtonTitle(for: carbsOnly) == String(localized: "Log Carbs"))
    }

    @Test("Log button shows the limit message when a limit is exceeded") func testLogButtonLimitMessage() {
        let over = entry(bolus: 11)
        #expect(Flow.logButtonTitle(for: over) == Flow.LimitIssue.pumpBolus(max: 10).message)
    }

    // MARK: - Summary

    @Test("Summary lists only what was entered") func testSummary() {
        #expect(Flow.summary(for: entry()) == "")
        #expect(Flow.summary(for: entry(carbs: 45)).contains("45"))
        #expect(!Flow.summary(for: entry(carbs: 45)).contains("·"))

        let full = Flow.summary(for: entry(carbs: 45, fat: 20, protein: 25, bolus: 3.2))
        #expect(full.components(separatedBy: " · ").count == 4)
        #expect(full.contains((3.2 as Decimal).formatted(.insulin)))
    }

    // MARK: - Quick log from Meal step

    @Test("Carbs-only entries can be logged from the Meal step") func testQuickLog() {
        #expect(Flow.canQuickLogFromMealStep(entry(carbs: 45)))
        #expect(Flow.canQuickLogFromMealStep(entry(fat: 10)))
        #expect(!Flow.canQuickLogFromMealStep(entry()))
        #expect(!Flow.canQuickLogFromMealStep(entry(carbs: 45, bolus: 3)))
        #expect(!Flow.canQuickLogFromMealStep(entry(carbs: 251)))
    }

    // MARK: - Setting

    @Test("Step-based Treatments setting is off by default") func testSettingDefaultOff() {
        #expect(TrioSettings().useStepTreatmentsUI == false)
    }

    @Test("Step-based Treatments setting survives encode and decode") func testSettingRoundTrip() throws {
        var settings = TrioSettings()
        settings.useStepTreatmentsUI = true
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(TrioSettings.self, from: data)
        #expect(decoded.useStepTreatmentsUI == true)
    }
}

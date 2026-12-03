import Foundation

/// Fork addition: pure logic behind the step-based Treatments screen (`Treatments.StepFlowRootView`).
///
/// Kept free of SwiftUI and of `Treatments.StateModel` so it can be unit tested without the app's
/// dependency graph. Insulin math is NOT here: the step flow reuses `StateModel.calculateInsulin()`
/// (and so `BolusCalculationManager`) exactly as the classic screen does.
enum TreatmentsStepFlow {
    // MARK: - Steps

    enum Step: Int, CaseIterable, Identifiable {
        case meal
        case bolus
        case review

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .meal: return String(localized: "Meal", comment: "Treatments step flow: meal step title")
            case .bolus: return String(localized: "Bolus", comment: "Treatments step flow: bolus step title")
            case .review: return String(localized: "Review", comment: "Treatments step flow: review step title")
            }
        }

        /// The step reached with the "Next" button, or `nil` on the last step.
        var next: Step? { Step(rawValue: rawValue + 1) }

        /// The step reached with the "Back" button, or `nil` on the first step.
        var previous: Step? { Step(rawValue: rawValue - 1) }

        var isLast: Bool { next == nil }
    }

    /// Every step dot is tappable: nothing is stored until the final Log button, so jumping
    /// between steps in any direction is safe.
    static func canJump(from _: Step, to _: Step) -> Bool { true }

    // MARK: - Entry snapshot

    /// The values the step flow needs from `Treatments.StateModel`, copied out so the rules below
    /// can be tested in isolation.
    struct Entry: Equatable {
        var carbs: Decimal = 0
        var fat: Decimal = 0
        var protein: Decimal = 0
        var bolus: Decimal = 0
        var externalInsulin: Bool = false
        var mealTimeReminderMinutes: Decimal = 0

        var maxBolus: Decimal = 0
        var maxCarbs: Decimal = 0
        var maxFat: Decimal = 0
        var maxProtein: Decimal = 0

        /// Same rule as `Treatments.StateModel.maxExternal`.
        var maxExternal: Decimal { maxBolus * 3 }

        var hasInsulin: Bool { bolus > 0 }
        var hasCarbs: Bool { carbs > 0 }
        var hasFatOrProtein: Bool { fat > 0 || protein > 0 }
    }

    // MARK: - Bolus field

    /// The Bolus field always starts empty, even when a recommendation exists. Entering carbs
    /// without a bolus is common (the loop doses for them), so a recommendation is only copied
    /// into the field when the user taps it.
    static let initialBolus: Decimal = 0

    /// Value the Bolus field takes when the recommendation is tapped.
    static func bolusAfterTappingRecommendation(_ recommended: Decimal) -> Decimal {
        max(recommended, 0)
    }

    /// The recommendation button is disabled when there is nothing to copy or it is already copied.
    static func canUseRecommendation(recommended: Decimal, currentBolus: Decimal) -> Bool {
        recommended > 0 && currentBolus != recommended
    }

    // MARK: - Time

    /// Matches the classic screen so A/B comparisons between the two UIs line up: "Now" means the
    /// time the Treatments screen was opened (`StateModel.date` is set when the screen opens and is
    /// not refreshed later), and a time the user picked is kept as is.
    static func submissionDate(userPickedDate: Date?, screenOpenedAt: Date) -> Date {
        userPickedDate ?? screenOpenedAt
    }

    // MARK: - Limits

    enum LimitIssue: Equatable {
        case pumpBolus(max: Decimal)
        case externalBolus(max: Decimal)
        case carbs(max: Decimal)
        case fat(max: Decimal)
        case protein(max: Decimal)

        var message: String {
            switch self {
            case let .pumpBolus(max):
                return String(localized: "Max Bolus of \(max.formatted(.insulin)) U Exceeded")
            case let .externalBolus(max):
                return String(localized: "Max External Bolus of \(max.formatted(.insulin)) U Exceeded")
            case let .carbs(max):
                return String(localized: "Max Carbs of \(max.description) g Exceeded")
            case let .fat(max):
                return String(localized: "Max Fat of \(max.description) g Exceeded")
            case let .protein(max):
                return String(localized: "Max Protein of \(max.description) g Exceeded")
            }
        }
    }

    /// Mirrors the order of the limit checks on the classic Treatments screen.
    static func limitIssue(for entry: Entry) -> LimitIssue? {
        if !entry.externalInsulin, entry.bolus > entry.maxBolus { return .pumpBolus(max: entry.maxBolus) }
        if entry.externalInsulin, entry.bolus > entry.maxExternal { return .externalBolus(max: entry.maxExternal) }
        if entry.carbs > entry.maxCarbs { return .carbs(max: entry.maxCarbs) }
        if entry.fat > entry.maxFat { return .fat(max: entry.maxFat) }
        if entry.protein > entry.maxProtein { return .protein(max: entry.maxProtein) }
        return nil
    }

    // MARK: - Log button

    /// Title of the final button. Same wording as the classic screen's button so both UIs read
    /// the same; a limit message replaces it when a limit is exceeded.
    static func logButtonTitle(for entry: Entry) -> String {
        if let issue = limitIssue(for: entry) { return issue.message }

        let bolusString = entry.externalInsulin
            ? String(localized: "External Insulin")
            : String(localized: "Enact Bolus")

        switch (entry.hasInsulin, entry.hasCarbs, entry.hasFatOrProtein) {
        case (true, true, true):
            return String(localized: "Log Meal and \(bolusString)")
        case (true, true, false):
            return String(localized: "Log Carbs and \(bolusString)")
        case (true, false, true):
            return String(localized: "Log FPU and \(bolusString)")
        case (true, false, false):
            return entry.externalInsulin ? String(localized: "Log External Insulin") : String(localized: "Enact Bolus")
        case (false, true, true):
            return String(localized: "Log Meal")
        case (false, true, false):
            return String(localized: "Log Carbs")
        case (false, false, true):
            return String(localized: "Log FPU")
        case (false, false, false):
            return entry.mealTimeReminderMinutes > 0
                ? String(localized: "Start Meal-Time Reminder")
                : String(localized: "Continue Without Treatment")
        }
    }

    /// One-line summary under the Log button, e.g. "45 g carbs · 20 g fat · 3.2 U".
    /// Empty when nothing was entered.
    static func summary(for entry: Entry) -> String {
        var parts: [String] = []
        if entry.carbs > 0 {
            parts.append(String(localized: "\(entry.carbs.description) g carbs", comment: "Treatments step flow summary"))
        }
        if entry.fat > 0 {
            parts.append(String(localized: "\(entry.fat.description) g fat", comment: "Treatments step flow summary"))
        }
        if entry.protein > 0 {
            parts.append(String(localized: "\(entry.protein.description) g protein", comment: "Treatments step flow summary"))
        }
        if entry.bolus > 0 {
            let unit = String(localized: "U", comment: "Units for bolus amount")
            let external = entry.externalInsulin
                ? " " + String(localized: "external", comment: "Treatments step flow summary: external insulin")
                : ""
            parts.append("\(entry.bolus.formatted(.insulin)) \(unit)\(external)")
        }
        return parts.joined(separator: " · ")
    }

    /// Carbs-only users can log straight from the Meal step without visiting Bolus/Review.
    static func canQuickLogFromMealStep(_ entry: Entry) -> Bool {
        (entry.hasCarbs || entry.hasFatOrProtein) && !entry.hasInsulin && limitIssue(for: entry) == nil
    }
}

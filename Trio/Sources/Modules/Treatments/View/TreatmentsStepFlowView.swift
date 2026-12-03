import SwiftUI
import Swinject

extension Treatments {
    /// Fork addition: step-based Treatments screen (Meal → Bolus → Review).
    ///
    /// Shown instead of `Treatments.RootView` when Settings > Features > User Interface >
    /// "Step-Based Treatments" is on. It uses the same `Treatments.StateModel`, so bolus
    /// recommendations (`calculateInsulin()` / `BolusCalculationManager`), limits, meal saving and
    /// bolus delivery (`invokeTreatmentsTask()`) are shared with the classic screen. Rules specific to
    /// this screen live in `TreatmentsStepFlow` so they can be unit tested.
    ///
    /// Kept in its own file and left out of `TreatmentsRootView.swift` so upstream changes to the
    /// classic screen merge without conflicts.
    struct StepFlowRootView: BaseView {
        enum Field: Hashable {
            case carbs
            case fat
            case protein
            case bolus
        }

        typealias Step = TreatmentsStepFlow.Step

        let resolver: Resolver

        @State var state = StateModel()

        @State private var step: Step = .meal
        @State private var showFatProtein = false
        /// `nil` means "Now": the time the screen was opened, as on the classic screen.
        @State private var userPickedDate: Date?
        @State private var showPresetSheet = false
        @State private var showConfirmDialogForBolusing = false
        @State private var debounce: DispatchWorkItem?

        @FocusState private var focusedField: Field?

        @Environment(\.colorScheme) var colorScheme
        @Environment(AppState.self) var appState

        // MARK: - Formatters (same as the classic screen)

        private var formatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumIntegerDigits = 2
            formatter.maximumFractionDigits = 3
            return formatter
        }

        private var mealFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumIntegerDigits = 3
            formatter.maximumFractionDigits = 0
            return formatter
        }

        // MARK: - Derived values

        private var unitU: String { String(localized: "U", comment: "Units for bolus amount") }
        private var unitG: String { String(localized: "g", comment: "Units for carbs") }

        private var entry: TreatmentsStepFlow.Entry {
            TreatmentsStepFlow.Entry(
                carbs: state.carbs,
                fat: state.fat,
                protein: state.protein,
                bolus: state.amount,
                externalInsulin: state.externalInsulin,
                mealTimeReminderMinutes: state.mealTimeReminderMinutes,
                maxBolus: state.maxBolus,
                maxCarbs: state.maxCarbs,
                maxFat: state.maxFat,
                maxProtein: state.maxProtein
            )
        }

        private var limitExceeded: Bool {
            TreatmentsStepFlow.limitIssue(for: entry) != nil
        }

        private var bolusInProgressForEntry: Bool {
            // Same rule as the classic screen.
            (state.bolusProgress != nil || state.bolusStatus == .initiating) &&
                state.amount > 0 && !state.externalInsulin
        }

        private var disableLogButton: Bool {
            bolusInProgressForEntry || state.addButtonPressed || limitExceeded
        }

        /// Same rule as the classic screen's very-low-glucose warning.
        private var bolusWarning: (shouldConfirm: Bool, warningMessage: String, color: Color) {
            let isGlucoseVeryLow = state.currentBG < 54
            let isForecastVeryLow = state.minPredBG < 54

            guard !state.externalInsulin, state.amount > 0 else {
                return (false, "", .primary)
            }

            let warningMessage = isGlucoseVeryLow ? String(localized: "Glucose is very low.") :
                isForecastVeryLow ? String(localized: "Glucose forecast is very low.") :
                ""

            let warningColor: Color = isGlucoseVeryLow ? .red : colorScheme == .dark ? .orange : .accentColor

            let shouldConfirm = state.confirmBolus && (isGlucoseVeryLow || isForecastVeryLow)

            return (shouldConfirm, warningMessage, warningColor)
        }

        private var progressText: ProgressText {
            switch (state.amount > 0, state.carbs > 0) {
            case (true, true):
                return .updatingIOBandCOB
            case (false, true):
                return .updatingCOB
            case (true, false):
                return .updatingIOB
            default:
                return .updatingTreatments
            }
        }

        // MARK: - Body

        var body: some View {
            ZStack(alignment: .center) {
                VStack(spacing: 10) {
                    contextStrip
                    stepIndicator

                    ScrollView {
                        Group {
                            switch step {
                            case .meal:
                                mealStep
                            case .bolus:
                                bolusStep
                            case .review:
                                reviewStep
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
                .padding(.top, 6)
                .safeAreaInset(edge: .bottom) {
                    actionBar
                }
                .blur(radius: state.isAwaitingDeterminationResult ? 5 : 0)

                if state.isAwaitingDeterminationResult {
                    CustomProgressView(text: progressText.displayName)
                }
            }
            .background(appState.trioBackgroundColor(for: colorScheme))
            .blur(radius: state.showInfo ? 3 : 0)
            .navigationTitle("Treatments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        state.hideModal()
                    } label: {
                        Text("Close")
                    }
                }
            }
            .onAppear {
                configureView {
                    state.isActive = true
                    Task { @MainActor in
                        state.insulinCalculated = await state.calculateInsulin()
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if step == .meal, focusedField == nil {
                        focusedField = .carbs
                    }
                }
            }
            .onDisappear {
                state.isActive = false
                state.addButtonPressed = false
                state.cleanupTreatmentState()
            }
            .onChange(of: step) { _, newStep in
                switch newStep {
                case .meal:
                    focusedField = .carbs
                case .bolus:
                    focusedField = .bolus
                case .review:
                    focusedField = nil
                }
            }
            .sheet(isPresented: $state.showInfo) {
                PopupView(state: state)
            }
            .sheet(isPresented: $showPresetSheet, onDismiss: {
                showPresetSheet = false
                handleDebouncedInput()
            }) {
                MealPresetView(state: state)
            }
            .alert("Error while processing Treatment", isPresented: $state.showDeterminationFailureAlert) {
                Button("OK", role: .cancel) {
                    state.hideModal()
                }
            } message: {
                Text("\(state.determinationFailureMessage)")
            }
        }

        // MARK: - Header

        private var contextStrip: some View {
            HStack(spacing: 14) {
                HStack(spacing: 3) {
                    Text("Glucose").foregroundStyle(.secondary)
                    Text(state.currentBG > 0 ? state.currentBG.formatted(for: state.units) : "--").fontWeight(.semibold)
                }
                HStack(spacing: 3) {
                    Text("IOB").foregroundStyle(.secondary)
                    Text(state.iob.formatted(.insulin) + " " + unitU).fontWeight(.semibold)
                }
                HStack(spacing: 3) {
                    Text("COB").foregroundStyle(.secondary)
                    Text("\(Int(state.cob)) " + unitG).fontWeight(.semibold)
                }
            }
            .font(.footnote)
            .accessibilityElement(children: .combine)
        }

        private var stepIndicator: some View {
            HStack(spacing: 8) {
                ForEach(Step.allCases) { item in
                    if item != .meal {
                        Capsule()
                            .fill(Color.secondary.opacity(0.4))
                            .frame(width: 18, height: 1.5)
                    }
                    stepDot(item)
                }
            }
        }

        private func stepDot(_ item: Step) -> some View {
            let isCurrent = item == step
            let isDone = item.rawValue < step.rawValue

            return Button {
                go(to: item)
            } label: {
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(isCurrent ? Color.accentColor : (isDone ? Color.green.opacity(0.2) : Color.clear))
                        Circle()
                            .strokeBorder(
                                isCurrent ? Color.accentColor : (isDone ? Color.green : Color.secondary.opacity(0.5)),
                                lineWidth: 1.5
                            )
                        if isDone {
                            Image(systemName: "checkmark")
                                .font(.caption2.bold())
                                .foregroundStyle(Color.green)
                        } else {
                            Text(verbatim: "\(item.rawValue + 1)")
                                .font(.caption2.bold())
                                .foregroundStyle(isCurrent ? Color.white : Color.secondary)
                        }
                    }
                    .frame(width: 20, height: 20)

                    Text(item.title)
                        .font(.footnote)
                        .fontWeight(isCurrent ? .semibold : .regular)
                        .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!TreatmentsStepFlow.canJump(from: step, to: item))
            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        }

        // MARK: - Step 1: Meal

        private var mealStep: some View {
            VStack(spacing: 0) {
                Text("Carbs")
                    .font(.footnote)
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                    .padding(.top, 14)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    StepNumberField(
                        value: $state.carbs,
                        keyboardType: .numberPad,
                        formatter: mealFormatter,
                        alignment: .trailing,
                        textColor: .orange
                    )
                    .font(.system(size: 46, weight: .semibold, design: .rounded))
                    .fixedSize()
                    .focused($focusedField, equals: .carbs)

                    Text(unitG)
                        .font(.title2)
                        .foregroundStyle(Color.secondary)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { focusedField = .carbs }
                .padding(.vertical, 6)
                .onChange(of: state.carbs) {
                    handleDebouncedInput()
                }

                if state.useFPUconversion {
                    Divider()
                    Button {
                        withAnimation { showFatProtein.toggle() }
                        if showFatProtein { focusedField = .fat }
                    } label: {
                        HStack {
                            Text("Fat & Protein").foregroundStyle(Color.primary)
                            Spacer()
                            Text(fatProteinSummary).foregroundStyle(Color.secondary)
                            Image(systemName: showFatProtein ? "chevron.up" : "chevron.down")
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                        }
                        .padding(.horizontal)
                        .frame(minHeight: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showFatProtein {
                        Divider()
                        HStack {
                            Text("Fat")
                            StepNumberField(value: $state.fat, keyboardType: .numberPad, formatter: mealFormatter)
                                .focused($focusedField, equals: .fat)
                                .onChange(of: state.fat) { handleDebouncedInput() }
                            Text(unitG).foregroundStyle(Color.secondary)

                            Divider().frame(width: 10)

                            Text("Protein")
                            StepNumberField(value: $state.protein, keyboardType: .numberPad, formatter: mealFormatter)
                                .focused($focusedField, equals: .protein)
                                .onChange(of: state.protein) { handleDebouncedInput() }
                            Text(unitG).foregroundStyle(Color.secondary)
                        }
                        .padding(.horizontal)
                        .frame(minHeight: 46)
                    }
                }

                if state.displayPresets {
                    Divider()
                    Button {
                        showPresetSheet = true
                    } label: {
                        HStack {
                            Text("Meal Presets").foregroundStyle(Color.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                        }
                        .padding(.horizontal)
                        .frame(minHeight: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.chart))
        }

        private var fatProteinSummary: String {
            guard state.fat > 0 || state.protein > 0 else { return String(localized: "Add") }
            return "\(state.fat.description) \(unitG) · \(state.protein.description) \(unitG)"
        }

        // MARK: - Step 2: Bolus

        private var bolusStep: some View {
            let canUseRecommendation = TreatmentsStepFlow.canUseRecommendation(
                recommended: state.insulinCalculated,
                currentBolus: state.amount
            )

            return VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Text("Recommendation")
                        .textCase(.uppercase)
                        .foregroundStyle(.secondary)
                    Button {
                        state.showInfo.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel(Text("About the recommendation"))
                }
                .font(.footnote)
                .padding(.top, 14)

                Button {
                    state.amount = TreatmentsStepFlow.bolusAfterTappingRecommendation(state.insulinCalculated)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(state.insulinCalculated.formatted(.insulin))
                            .font(.system(size: 40, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.insulin)
                        Text("U", comment: "Units for bolus amount")
                            .font(.title3)
                            .foregroundStyle(Color.secondary)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color.insulin.opacity(canUseRecommendation ? 0.18 : 0.06))
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canUseRecommendation)
                .padding(.top, 6)
                .accessibilityLabel(Text(
                    "Use recommended bolus, "
                        + state.insulinCalculated.formatted(.insulin)
                        + " " + String(localized: "units", comment: "Insulin units, spoken")
                ))
                .accessibilityHint(Text("Copies the recommended amount into the bolus field"))

                Text(canUseRecommendation ? String(localized: "Tap to use as bolus") : " ")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 4)
                    .padding(.bottom, 10)

                if state.fattyMeals || state.sweetMeals {
                    Divider()
                    bolusModifiers
                        .padding(.horizontal)
                        .frame(minHeight: 44)
                }

                Divider()
                HStack {
                    Text("Bolus")
                    Spacer()
                    StepNumberField(
                        value: $state.amount,
                        keyboardType: .decimalPad,
                        formatter: formatter,
                        maxLength: 5,
                        textColor: colorScheme == .dark ? .white : .blue
                    )
                    .font(.title2.weight(.semibold))
                    .focused($focusedField, equals: .bolus)
                    .onChange(of: state.amount) {
                        Task {
                            await state.updateForecasts()
                        }
                    }
                    Text(unitU).foregroundStyle(Color.secondary)
                }
                .padding(.horizontal)
                .frame(minHeight: 54)

                Divider()
                HStack {
                    Text("External Insulin")
                    Spacer()
                    Toggle("", isOn: $state.externalInsulin).toggleStyle(CheckboxToggleStyle())
                }
                .padding(.horizontal)
                .frame(minHeight: 46)
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.chart))
        }

        /// Reduced Bolus / Super Bolus, shown only when enabled in the Bolus Calculator settings.
        /// Same behaviour as the classic screen.
        private var bolusModifiers: some View {
            HStack(spacing: 14) {
                if state.fattyMeals {
                    Toggle(isOn: $state.useFattyMealCorrectionFactor) {
                        Text("Reduced Bolus")
                    }
                    .toggleStyle(RadioButtonToggleStyle())
                    .font(.footnote)
                    .onChange(of: state.useFattyMealCorrectionFactor) {
                        Task {
                            state.insulinCalculated = await state.calculateInsulin()
                            if state.useFattyMealCorrectionFactor {
                                state.useSuperBolus = false
                            }
                        }
                    }
                }
                if state.sweetMeals {
                    Toggle(isOn: $state.useSuperBolus) {
                        Text("Super Bolus")
                    }
                    .toggleStyle(RadioButtonToggleStyle())
                    .font(.footnote)
                    .onChange(of: state.useSuperBolus) {
                        Task {
                            state.insulinCalculated = await state.calculateInsulin()
                            if state.useSuperBolus {
                                state.useFattyMealCorrectionFactor = false
                            }
                        }
                    }
                }
                Spacer()
            }
        }

        // MARK: - Step 3: Review

        private var reviewStep: some View {
            VStack(spacing: 0) {
                summaryRow(
                    icon: "fork.knife",
                    tint: .orange,
                    title: String(localized: "Carbs"),
                    subtitle: (state.fat > 0 || state.protein > 0)
                        ? String(localized: "Fat \(state.fat.description) g · Protein \(state.protein.description) g")
                        : nil,
                    value: state.carbs.description + " " + unitG,
                    isEmpty: state.carbs <= 0,
                    editStep: .meal
                )
                Divider()
                summaryRow(
                    icon: "drop.fill",
                    tint: Color.insulin,
                    title: state.externalInsulin ? String(localized: "External Insulin") : String(localized: "Bolus"),
                    subtitle: state.amount > 0
                        ? String(localized: "Recommended \(state.insulinCalculated.formatted(.insulin)) U")
                        : String(localized: "None entered"),
                    value: state.amount.formatted(.insulin) + " " + unitU,
                    isEmpty: state.amount <= 0,
                    editStep: .bolus
                )

                Divider()
                timeRow
                    .padding(.horizontal)
                    .frame(minHeight: 46)

                if state.mealTimeReminderEnabled {
                    Divider()
                    mealTimeReminderRow
                        .padding(.horizontal)
                        .frame(minHeight: 46)
                }

                Divider()
                HStack {
                    Image(systemName: "square.and.pencil").foregroundStyle(.secondary)
                    TextFieldWithToolBarString(
                        text: $state.note,
                        placeholder: String(localized: "Note..."),
                        textAlignment: .left,
                        maxLength: 25
                    )
                }
                .padding(.horizontal)
                .frame(minHeight: 46)
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.chart))
        }

        private func summaryRow(
            icon: String,
            tint: Color,
            title: String,
            subtitle: String?,
            value: String,
            isEmpty: Bool,
            editStep: Step
        ) -> some View {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.18)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(value)
                    .fontWeight(.semibold)
                    .foregroundStyle(isEmpty ? Color.secondary : Color.primary)
                Button {
                    go(to: editStep)
                } label: {
                    Text("Edit").font(.subheadline)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }

        /// "Now" until the user picks a time. Like the classic screen, "Now" is the time the screen
        /// was opened, and the picker starts from that time.
        @ViewBuilder private var timeRow: some View {
            HStack {
                Text("Time")
                Spacer()
                if let picked = userPickedDate {
                    Button { setPickedDate(picked.addingTimeInterval(-15.minutes.timeInterval)) }
                    label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("15 minutes earlier"))

                    DatePicker(
                        "Time",
                        selection: Binding(
                            get: { userPickedDate ?? Date() },
                            set: { setPickedDate($0) }
                        ),
                        displayedComponents: [.hourAndMinute]
                    )
                    .controlSize(.mini)
                    .labelsHidden()

                    Button { setPickedDate(picked.addingTimeInterval(15.minutes.timeInterval)) }
                    label: { Image(systemName: "plus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("15 minutes later"))

                    Button { setPickedDate(nil) } label: { Text("Now") }
                        .buttonStyle(.borderless)
                        .font(.subheadline)
                } else {
                    Button { setPickedDate(state.date) } label: {
                        HStack(spacing: 4) {
                            Text("Now")
                            Image(systemName: "chevron.right").font(.footnote)
                        }
                        .foregroundStyle(Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint(Text("Choose a different time"))
                }
            }
        }

        private var reminderMinutesBinding: Binding<Int> {
            Binding(
                get: { min(max(Int(truncating: state.mealTimeReminderMinutes as NSNumber), 0), 60) },
                set: { state.mealTimeReminderMinutes = Decimal($0) }
            )
        }

        /// Same behaviour as the classic screen: checking the box arms the reminder at the first
        /// preset; unchecking sets the minutes to 0, which is the "off" state.
        private var remindMeToEatBinding: Binding<Bool> {
            Binding(
                get: { state.mealTimeReminderMinutes > 0 },
                set: { isOn in
                    if isOn, state.mealTimeReminderMinutes <= 0 {
                        state.mealTimeReminderMinutes = state.mealTimeReminderPresets.first ?? 15
                        Task { await state.mealTimeReminderService.requestAuthorization() }
                    } else if !isOn {
                        state.mealTimeReminderMinutes = 0
                    }
                }
            )
        }

        @ViewBuilder private var mealTimeReminderRow: some View {
            HStack {
                Text("Remind Me to Eat")
                Spacer()
                if state.mealTimeReminderMinutes > 0 {
                    Picker("Remind Me to Eat", selection: reminderMinutesBinding) {
                        ForEach(reminderOptions, id: \.self) { minute in
                            Text("\(minute) " + String(localized: "min", comment: "Units for meal-time reminder lead time"))
                                .tag(minute)
                        }
                    }
                    .labelsHidden()
                }
                Toggle("", isOn: remindMeToEatBinding)
                    .toggleStyle(CheckboxToggleStyle())
                    .fixedSize()
            }
        }

        private var reminderOptions: [Int] {
            var options = state.mealTimeReminderPresets.map { Int(truncating: $0 as NSNumber) }
            let current = Int(truncating: state.mealTimeReminderMinutes as NSNumber)
            if current > 0, !options.contains(current) {
                options.append(current)
            }
            return options.sorted()
        }

        // MARK: - Action bar (pinned above the keyboard)

        private var actionBar: some View {
            VStack(spacing: 6) {
                if step == .review, !bolusWarning.warningMessage.isEmpty {
                    Text(bolusWarning.warningMessage)
                        .font(.subheadline)
                        .foregroundStyle(bolusWarning.color)
                }

                HStack(spacing: 10) {
                    if let previous = step.previous {
                        Button {
                            go(to: previous)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text(previous.title)
                            }
                            .modifier(SecondaryActionStyle())
                        }
                        .buttonStyle(.plain)
                    } else if TreatmentsStepFlow.canQuickLogFromMealStep(entry) {
                        Button {
                            submit()
                        } label: {
                            Text(TreatmentsStepFlow.logButtonTitle(for: entry))
                                .modifier(SecondaryActionStyle())
                        }
                        .buttonStyle(.plain)
                        .disabled(disableLogButton)
                    }

                    if let next = step.next {
                        Button {
                            go(to: next)
                        } label: {
                            HStack(spacing: 6) {
                                Text("Next: \(next.title)")
                                Image(systemName: "arrow.right")
                            }
                            .font(.headline)
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color(.systemBlue)))
                        }
                        .buttonStyle(.plain)
                    } else if bolusInProgressForEntry {
                        bolusInProgressView
                    } else {
                        logButton
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(appState.trioBackgroundColor(for: colorScheme))
        }

        private var logButton: some View {
            let summary = TreatmentsStepFlow.summary(for: entry)
            let background: Color = limitExceeded ? Color(.systemRed) :
                disableLogButton ? Color(.systemGray) : Color(.systemBlue)

            return Button {
                if bolusWarning.shouldConfirm {
                    showConfirmDialogForBolusing = true
                } else {
                    submit()
                }
            } label: {
                VStack(spacing: 2) {
                    Text(TreatmentsStepFlow.logButtonTitle(for: entry))
                        .font(.headline)
                    if !limitExceeded, !summary.isEmpty {
                        Text(summary).font(.caption)
                    }
                }
                .foregroundStyle(Color.white)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(RoundedRectangle(cornerRadius: 14).fill(background))
            }
            .buttonStyle(.plain)
            .disabled(disableLogButton)
            .glassActionSheet(
                Text(bolusWarning.warningMessage + " Bolus \(state.amount.formatted(.insulin)) U?"),
                isPresented: $showConfirmDialogForBolusing,
                actions: [
                    GlassSheetAction(
                        verbatim: bolusWarning.warningMessage
                            .isEmpty ? String(localized: "Enact Bolus") :
                            String(localized: "Ignore Warning and Enact Bolus"),
                        role: bolusWarning.warningMessage.isEmpty ? nil : .destructive
                    ) {
                        submit()
                    }
                ]
            )
        }

        private var bolusInProgressView: some View {
            HStack {
                if state.bolusStatus == .inProgress {
                    Text("Bolusing")
                    Spacer()
                    Button { state.cancelBolus() } label: {
                        Image(systemName: "xmark.app").font(.system(size: 25))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Cancel bolus")
                } else {
                    Text("Initiating…")
                    Spacer()
                    ProgressView()
                }
            }
            .padding(.horizontal)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.insulin.opacity(0.2)))
        }

        // MARK: - Actions

        private func go(to newStep: Step) {
            guard TreatmentsStepFlow.canJump(from: step, to: newStep) else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                step = newStep
            }
        }

        private func setPickedDate(_ date: Date?) {
            userPickedDate = date
            // Keep the calculator's simulation in step with the chosen time, as the classic screen does
            // (backdated carbs change COB). "Now" goes back to the screen's default date.
            state.date = date ?? state.defaultDate
            Task {
                await state.updateForecasts()
                state.insulinCalculated = await state.calculateInsulin()
            }
        }

        private func submit() {
            focusedField = nil
            state.date = TreatmentsStepFlow.submissionDate(
                userPickedDate: userPickedDate,
                screenOpenedAt: state.defaultDate
            )
            state.invokeTreatmentsTask()
        }

        /// Same debounce as the classic screen: recalculates forecasts and the recommendation
        /// after macro input settles.
        private func handleDebouncedInput() {
            debounce?.cancel()
            let work = DispatchWorkItem { [state] in
                Task {
                    await state.updateForecasts()
                    state.insulinCalculated = await state.calculateInsulin()
                }
            }
            debounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
    }

    /// Number field for the step flow. Unlike `TextFieldWithToolBar` it adds no keyboard toolbar:
    /// the step flow's own Back / Next / Log bar already sits above the keyboard, and on iOS 26 the
    /// toolbar's floating buttons overlapped that bar and took on the field's large font.
    private struct StepNumberField: View {
        @Binding var value: Decimal
        let keyboardType: UIKeyboardType
        let formatter: NumberFormatter
        let maxLength: Int?
        let alignment: TextAlignment
        let textColor: Color

        @State private var text: String = ""

        init(
            value: Binding<Decimal>,
            keyboardType: UIKeyboardType,
            formatter: NumberFormatter,
            maxLength: Int? = nil,
            alignment: TextAlignment = .trailing,
            textColor: Color = .primary
        ) {
            _value = value
            self.keyboardType = keyboardType
            self.formatter = formatter
            self.maxLength = maxLength
            self.alignment = alignment
            self.textColor = textColor
        }

        var body: some View {
            TextField("0", text: $text)
                .keyboardType(keyboardType)
                .multilineTextAlignment(alignment)
                .foregroundStyle(textColor)
                .onAppear { text = display(value) }
                .onChange(of: text) { _, newText in
                    if let maxLength, newText.count > maxLength {
                        text = String(newText.prefix(maxLength))
                        return
                    }
                    if newText.isEmpty {
                        value = 0
                    } else if let parsed = Decimal(string: newText, locale: formatter.locale) {
                        value = parsed
                    }
                }
                .onChange(of: value) { _, newValue in
                    // Changes made elsewhere, e.g. tapping the recommendation or picking a preset
                    let shown = text.isEmpty ? 0 : Decimal(string: text, locale: formatter.locale)
                    if shown != newValue {
                        text = display(newValue)
                    }
                }
        }

        private func display(_ value: Decimal) -> String {
            value == 0 ? "" : (formatter.string(from: value as NSNumber) ?? "")
        }
    }

    private struct SecondaryActionStyle: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.body.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 16)
                .frame(minHeight: 50)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemFill)))
        }
    }
}

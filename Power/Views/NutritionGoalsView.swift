import SwiftUI
import SwiftData

/// Calculates daily calorie and macro goals from the person's stats, activity and goal.
/// Results update live while answering; Save stores them for the Nutrition tab.
struct NutritionGoalsView: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \BodyMeasurement.date, order: .reverse) private var measurements: [BodyMeasurement]
    @AppStorage(WeightUnit.storageKey) private var unit: WeightUnit = .kg
    @AppStorage(BodyType.storageKey) private var bodyType: BodyType = .man
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .system
    @State private var profile = NutritionProfile()
    @State private var loaded = false
    @State private var readingHealth = false
    /// Hand-entered goals, used instead of the calculated ones while "Set my own" is on.
    @State private var useCustom = false
    /// The number field being typed in, so it can be highlighted and the keyboard closed.
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case height, weight, bodyFat, calories, protein, carbohydrates, fat
    }
    @State private var custom = NutritionTargets(calories: 2000, protein: 150, carbohydrates: 200, fat: 65)

    private var calculated: NutritionTargets { NutritionCalculator.targets(profile) }
    private var result: NutritionTargets { useCustom ? custom : calculated }

    var body: some View {
        Form {
            Section {
                NutritionTargetsSummary(targets: result, profile: profile, isCustom: useCustom)
            }

            if let note = NutritionCalculator.safetyNote(profile) {
                Section {
                    Label(note, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }

            aboutYouSection
            activitySection
            goalSection
            customSection

            Section {
                EmptyView()
            } footer: {
                Text("These goals are estimates from standard formulas. Log your food and weigh yourself a few times a week: after 2–3 weeks Power compares both and suggests a corrected goal.")
            }
        }
        .navigationTitle("Nutrition Goals")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
            }
            // The number keyboard has no return key, so add a way to close it.
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedField = nil }
                    .fontWeight(.semibold)
            }
        }
        .onAppear(perform: loadDefaults)
    }

    // MARK: Sections

    private var aboutYouSection: some View {
        Section("About you") {
            if HealthSync.shared.isAvailable {
                Button {
                    Task { await fillFromHealth() }
                } label: {
                    HStack {
                        Label("Fill in from Apple Health", systemImage: "heart.text.square")
                        if readingHealth {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(readingHealth)
            }
            Picker("Sex", selection: $profile.sex) {
                ForEach(NutritionProfile.Sex.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            // Stored as a birth year so age stays right in later years; + means older.
            Stepper(value: Binding(get: { profile.age }, set: { profile.birthYear = currentYear - $0 }), in: 13...100) {
                LabeledContent("Age", value: "\(profile.age)")
            }
            heightRow
            numberRow(String(localized: "Weight"), value: weightBinding, unit: unit.rawValue, field: .weight)
            numberRow(String(localized: "Body fat (optional)"), unit: "%", field: .bodyFat) {
                TextField("–", value: $profile.bodyFatPercent, format: .number.precision(.fractionLength(0...1)))
            }
            if let estimate {
                bodyFatEstimateRow(estimate)
            }
        }
    }

    /// Body fat estimated from height, weight and any recent tape measurements.
    private var estimate: BodyFatEstimator.Estimate? {
        BodyFatEstimator.estimate(profile, tape: BodyFatEstimator.TapeMeasurements(measurements))
    }

    private func bodyFatEstimateRow(_ estimate: BodyFatEstimator.Estimate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Estimated body fat", systemImage: "wand.and.stars")
                Spacer()
                Text("\(estimate.percent.formatted(.number.precision(.fractionLength(0...1))))%")
                    .font(.headline)
                    .monospacedDigit()
            }
            Text(estimate.method.title)
                .font(.caption)
                .foregroundStyle(.secondary)
            // Only tape-measure estimates improve the calorie calculation.
            if estimate.method.isGoodForCalculation, profile.bodyFatPercent != estimate.percent {
                Button("Use Estimate") {
                    withAnimation { profile.bodyFatPercent = estimate.percent }
                }
                .buttonStyle(.bordered)
                .tint(theme.accent)
            }
            if estimate.method != .navy {
                NavigationLink {
                    BodyMeasurementsView()
                } label: {
                    Text(profile.sex == .female
                         ? "For a better estimate, add your waist, neck and hips in Body measurements."
                         : "For a better estimate, add your waist and neck in Body measurements.")
                        .font(.caption)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var activitySection: some View {
        Section {
            Picker("Daily activity", selection: $profile.activity) {
                ForEach(NutritionProfile.Activity.allCases) { activity in
                    VStack(alignment: .leading) {
                        Text(activity.title)
                        Text(activity.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(activity)
                }
            }
            .pickerStyle(.inline)
            Stepper(value: $profile.trainingDaysPerWeek, in: 0...7) {
                LabeledContent("Workouts per week", value: "\(profile.trainingDaysPerWeek)")
            }
        } header: {
            Text("Activity outside the gym")
        }
    }

    private var goalSection: some View {
        Section {
            Picker("Goal", selection: $profile.goal) {
                ForEach(NutritionProfile.Goal.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if profile.goal != .maintain {
                Picker("Pace", selection: $profile.pace) {
                    ForEach(NutritionProfile.Pace.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        } header: {
            Text("Goal")
        } footer: {
            Text(paceDescription)
        }
    }

    private var customSection: some View {
        Section {
            Toggle("Set my own goals", isOn: $useCustom.animation())
                .onChange(of: useCustom) { _, isOn in
                    guard isOn else { return }
                    // Start from the calculated numbers so only what's different needs typing,
                    // and open the calories field once its row has appeared.
                    custom = calculated
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        focusedField = .calories
                    }
                }
            if useCustom {
                numberRow(String(localized: "Calories"), value: intBinding(\.calories), unit: "kcal", field: .calories)
                numberRow(String(localized: "Protein"), value: intBinding(\.protein), unit: "g", field: .protein)
                numberRow(String(localized: "Carbohydrates"), value: intBinding(\.carbohydrates), unit: "g", field: .carbohydrates)
                numberRow(String(localized: "Fat"), value: intBinding(\.fat), unit: "g", field: .fat)
            }
        } footer: {
            if useCustom {
                Text("Tap a number to change it. Protein, carbs and fat add up to \(macroCalories) kcal.")
            }
        }
    }

    /// Calories from the hand-entered macros: 4 kcal per gram of protein and carbs, 9 per gram of fat.
    private var macroCalories: Int {
        custom.protein * 4 + custom.carbohydrates * 4 + custom.fat * 9
    }

    // MARK: Rows

    private var currentYear: Int { Calendar.current.component(.year, from: .now) }

    /// Height in cm, or in feet and inches for people using pounds.
    @ViewBuilder
    private var heightRow: some View {
        if unit == .lb {
            let totalInches = Int((profile.heightCm / 2.54).rounded())
            Stepper(value: Binding(get: { totalInches }, set: { profile.heightCm = Double($0) * 2.54 }), in: 48...96) {
                LabeledContent("Height", value: "\(totalInches / 12)′ \(totalInches % 12)″")
            }
        } else {
            numberRow(String(localized: "Height"), value: $profile.heightCm, unit: "cm", field: .height)
        }
    }

    private var weightBinding: Binding<Double> {
        Binding {
            (unit.fromKg(profile.weightKg) * 10).rounded() / 10
        } set: {
            profile.weightKg = unit.toKg($0)
        }
    }

    private func intBinding(_ keyPath: WritableKeyPath<NutritionTargets, Int>) -> Binding<Double> {
        Binding { Double(custom[keyPath: keyPath]) } set: { custom[keyPath: keyPath] = max(Int($0), 0) }
    }

    private func numberRow(_ title: String, value: Binding<Double>, unit: String, field: Field) -> some View {
        numberRow(title, unit: unit, field: field) {
            TextField("0", value: value, format: .number.precision(.fractionLength(0...1)))
        }
    }

    /// A row with an obviously editable number: a filled box (outlined while typing)
    /// with the unit next to it. Tapping anywhere on the row starts typing.
    private func numberRow<Input: View>(_ title: String, unit: String, field: Field,
                                        @ViewBuilder input: () -> Input) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                input()
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: field)
                    .frame(width: 72)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemFill)))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(focusedField == field ? theme.accent : .clear, lineWidth: 1.5)
                    }
                Text(unit)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 30, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { focusedField = field }
    }

    /// E.g. "About 0.5 kg less per week." in the person's weight unit.
    private var paceDescription: String {
        let perWeekKg = NutritionCalculator.goalAdjustment(profile) * 7 / NutritionCalculator.kcalPerKg
        let amount = unit.format(kg: abs(perWeekKg)) + " " + unit.rawValue
        switch profile.goal {
        case .maintain: return String(localized: "Eat about what you burn to keep your weight steady.")
        case .loseFat: return String(localized: "About \(amount) less per week. Slower keeps more muscle and energy for training.")
        case .buildMuscle: return String(localized: "About \(amount) more per week. A small surplus builds muscle with little extra fat.")
        }
    }

    // MARK: Loading and saving

    /// Saved answers, or a first guess from what Power already knows: body type, the
    /// latest bodyweight and body fat, and the training goal and days from the plan builder.
    private func loadDefaults() {
        guard !loaded else { return }
        loaded = true
        if let saved = NutritionProfile.load() {
            profile = saved
        } else {
            profile.sex = bodyType == .woman ? .female : .male
            if let training = TrainingProfile.load() {
                profile.goal = NutritionProfile.Goal(training.goal)
                profile.trainingDaysPerWeek = training.daysPerWeek
            }
        }
        // The latest measurements are always the best starting point.
        if let weight = measurements.first(where: { $0.kind == .bodyweight }) {
            profile.weightKg = weight.value
        }
        if profile.bodyFatPercent == nil, let fat = measurements.first(where: { $0.kind == .bodyFat }) {
            profile.bodyFatPercent = fat.value
        }
        // Goals typed in by hand or adjusted by a check-in open as "Set my own goals".
        if let stored = NutritionTargets.load(), UserDefaults.standard.bool(forKey: NutritionTargets.Keys.isCustom) {
            custom = stored
            useCustom = true
        }
    }

    private func fillFromHealth() async {
        readingHealth = true
        let health = await HealthSync.shared.readCharacteristics()
        if let year = health.birthYear { profile.birthYear = year }
        if let sex = health.sex { profile.sex = sex }
        if let height = health.heightCm { profile.heightCm = height.rounded() }
        if let weight = health.weightKg { profile.weightKg = weight }
        readingHealth = false
    }

    private func save() {
        profile.save()
        result.save(isCustom: useCustom)
        dismiss()
    }
}

// MARK: - Results

/// The calculated goals with a one-line explanation of where they come from.
struct NutritionTargetsSummary: View {
    let targets: NutritionTargets
    let profile: NutritionProfile
    var isCustom = false
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .system

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(targets.calories, format: .number)
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .foregroundStyle(theme.accent)
                    .contentTransition(.numericText())
                Text("kcal per day")
                    .foregroundStyle(.secondary)
            }
            HStack {
                macro(String(localized: "Protein"), targets.protein, .blue)
                macro(String(localized: "Carbs"), targets.carbohydrates, .orange)
                macro(String(localized: "Fat"), targets.fat, .purple)
            }
            if isCustom {
                Text("Your own goals.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .animation(.snappy, value: targets)
    }

    /// "You burn about 1,780 kcal at rest and 2,490 kcal on a normal day. +250 kcal to build muscle."
    private var explanation: String {
        let resting = Int(NutritionCalculator.restingBurn(profile))
        let maintenance = Int(NutritionCalculator.maintenance(profile))
        let adjustment = Int(NutritionCalculator.goalAdjustment(profile))
        let base = String(localized: "You burn about \(resting) kcal at rest and \(maintenance) kcal on a normal day.")
        switch profile.goal {
        case .maintain: return base
        case .loseFat: return base + " " + String(localized: "\(abs(adjustment)) kcal less to lose fat.")
        case .buildMuscle: return base + " " + String(localized: "\(adjustment) kcal more to build muscle.")
        }
    }

    private func macro(_ title: String, _ grams: Int, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(grams) g")
                .font(.headline)
                .foregroundStyle(color)
                .contentTransition(.numericText())
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Nutrition tab

/// Shown on the Nutrition tab until goals are set up.
struct NutritionGoalsBanner: View {
    let onSetUp: () -> Void

    var body: some View {
        Button {
            onSetUp()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "target")
                    .font(.title2.bold())
                    .frame(width: 48, height: 48)
                    .background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Get your personal goals")
                        .font(.headline)
                    Text("Calories and macros calculated from your body, activity and goal.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.bold())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
    }
}

/// Suggests a corrected calorie goal from the last weeks of logged food and weigh-ins.
struct CalorieCheckInCard: View {
    let checkIn: CalorieCheckIn
    let currentGoal: Int
    let onApply: () -> Void
    let onDismiss: () -> Void
    @AppStorage(WeightUnit.storageKey) private var unit: WeightUnit = .kg
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .system

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Goal check-in", systemImage: "chart.line.uptrend.xyaxis")
                .font(.headline)
                .foregroundStyle(theme.accent)
            Text(summary)
                .font(.subheadline)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(currentGoal, format: .number)
                    .strikethrough()
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(checkIn.suggestedCalories) kcal")
                    .font(.title3.bold())
            }
            HStack {
                Button("Use New Goal") { onApply() }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)
                Button("Not Now") { onDismiss() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 6)
    }

    /// "Over 14 logged days you ate 2,450 kcal a day and lost 0.3 kg a week, so you burn about 2,780 kcal."
    private var summary: String {
        let change = unit.format(kg: abs(checkIn.weeklyWeightChange)) + " " + unit.rawValue
        let intake = Int(checkIn.averageIntake)
        let burn = Int(checkIn.estimatedMaintenance)
        if abs(checkIn.weeklyWeightChange) < 0.05 {
            return String(localized: "Over \(checkIn.loggedDays) logged days you ate about \(intake) kcal a day and your weight stayed steady, so you burn about \(burn) kcal a day.")
        }
        return checkIn.weeklyWeightChange < 0
            ? String(localized: "Over \(checkIn.loggedDays) logged days you ate about \(intake) kcal a day and lost \(change) a week, so you burn about \(burn) kcal a day.")
            : String(localized: "Over \(checkIn.loggedDays) logged days you ate about \(intake) kcal a day and gained \(change) a week, so you burn about \(burn) kcal a day.")
    }
}

#Preview {
    NavigationStack {
        NutritionGoalsView()
    }
    .modelContainer(for: BodyMeasurement.self, inMemory: true)
}

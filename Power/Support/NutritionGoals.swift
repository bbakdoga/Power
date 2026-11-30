import Foundation

// MARK: - Answers

/// What the person told Power for their nutrition goals. Stored in UserDefaults.
struct NutritionProfile: Codable, Equatable {
    enum Sex: String, Codable, CaseIterable, Identifiable {
        case male, female
        var id: String { rawValue }
        var title: String {
            switch self {
            case .male: return String(localized: "Male")
            case .female: return String(localized: "Female")
            }
        }
    }

    /// Activity outside of training.
    enum Activity: String, Codable, CaseIterable, Identifiable {
        case sedentary, onFeet, physical
        var id: String { rawValue }
        var title: String {
            switch self {
            case .sedentary: return String(localized: "Mostly sitting")
            case .onFeet: return String(localized: "On my feet a lot")
            case .physical: return String(localized: "Physical job")
            }
        }
        var detail: String {
            switch self {
            case .sedentary: return String(localized: "Desk job, few steps")
            case .onFeet: return String(localized: "Teacher, retail, lots of walking")
            case .physical: return String(localized: "Construction, warehouse, hard manual work")
            }
        }
        /// Activity factor before training is added.
        var baseFactor: Double {
            switch self {
            case .sedentary: return 1.2
            case .onFeet: return 1.3
            case .physical: return 1.45
            }
        }
    }

    enum Goal: String, Codable, CaseIterable, Identifiable {
        case loseFat, maintain, buildMuscle
        var id: String { rawValue }
        var title: String {
            switch self {
            case .loseFat: return String(localized: "Lose fat")
            case .maintain: return String(localized: "Maintain weight")
            case .buildMuscle: return String(localized: "Build muscle")
            }
        }

        /// The nutrition goal that fits a training goal from the plan builder.
        init(_ training: TrainingProfile.Goal) {
            switch training {
            case .fatLoss: self = .loseFat
            case .muscle: self = .buildMuscle
            case .strength, .fitness: self = .maintain
            }
        }
    }

    enum Pace: String, Codable, CaseIterable, Identifiable {
        case slow, medium, fast
        var id: String { rawValue }
        var title: String {
            switch self {
            case .slow: return String(localized: "Slow")
            case .medium: return String(localized: "Medium")
            case .fast: return String(localized: "Fast")
            }
        }
    }

    var sex: Sex = .male
    var birthYear = 1995
    var heightCm = 175.0
    var weightKg = 75.0
    /// Optional; when known, resting burn is based on lean mass, which is more accurate.
    var bodyFatPercent: Double?
    var activity: Activity = .sedentary
    var trainingDaysPerWeek = 3
    var goal: Goal = .maintain
    var pace: Pace = .medium

    static let storageKey = "nutritionProfile"

    var age: Int {
        Calendar.current.component(.year, from: .now) - birthYear
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    static func load() -> NutritionProfile? {
        UserDefaults.standard.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(NutritionProfile.self, from: $0) }
    }
}

// MARK: - Targets

/// Daily goals for calories and macros. Stored as separate numbers so the Nutrition tab
/// can read them with @AppStorage.
struct NutritionTargets: Equatable {
    var calories: Int
    var protein: Int
    var carbohydrates: Int
    var fat: Int

    enum Keys {
        /// Existing key: the calorie goal before goals could be calculated.
        static let calories = "dailyCalorieGoal"
        static let protein = "dailyProteinGoal"
        static let carbohydrates = "dailyCarbGoal"
        static let fat = "dailyFatGoal"
        /// When the adaptive check-in was last applied or dismissed.
        static let checkInHandled = "calorieCheckInHandled"
        /// True when the goals were typed in or come from a check-in, not the formula.
        static let isCustom = "nutritionGoalsAreCustom"
    }

    /// The saved goals, or nil before goals were ever set up.
    static func load() -> NutritionTargets? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Keys.protein) != nil else { return nil }
        return NutritionTargets(calories: defaults.integer(forKey: Keys.calories),
                                protein: defaults.integer(forKey: Keys.protein),
                                carbohydrates: defaults.integer(forKey: Keys.carbohydrates),
                                fat: defaults.integer(forKey: Keys.fat))
    }

    func save(isCustom: Bool) {
        let defaults = UserDefaults.standard
        defaults.set(isCustom, forKey: Keys.isCustom)
        defaults.set(calories, forKey: Keys.calories)
        defaults.set(protein, forKey: Keys.protein)
        defaults.set(carbohydrates, forKey: Keys.carbohydrates)
        defaults.set(fat, forKey: Keys.fat)
    }
}

/// Turns the answers into daily targets with standard sports-nutrition formulas.
enum NutritionCalculator {
    /// Energy in one kilogram of body weight change, roughly the same for fat loss and gain.
    static let kcalPerKg = 7700.0

    /// Calories burned at complete rest. Katch-McArdle when body fat is known (better for
    /// people who lift), otherwise Mifflin-St Jeor.
    static func restingBurn(_ profile: NutritionProfile) -> Double {
        if let bodyFat = profile.bodyFatPercent, (3...60).contains(bodyFat) {
            let leanMass = profile.weightKg * (1 - bodyFat / 100)
            return 370 + 21.6 * leanMass
        }
        let base = 10 * profile.weightKg + 6.25 * profile.heightCm - 5 * Double(profile.age)
        return base + (profile.sex == .male ? 5 : -161)
    }

    /// Daily activity plus about 0.05 for each weekly training day, e.g. a desk job and
    /// 4 workouts a week gives 1.4.
    static func activityFactor(_ profile: NutritionProfile) -> Double {
        profile.activity.baseFactor + 0.05 * Double(min(max(profile.trainingDaysPerWeek, 0), 7))
    }

    /// Calories to keep weight stable.
    static func maintenance(_ profile: NutritionProfile) -> Double {
        restingBurn(profile) * activityFactor(profile)
    }

    /// Daily calories added (gain) or removed (loss) for the goal and pace.
    static func goalAdjustment(_ profile: NutritionProfile) -> Double {
        switch (profile.goal, profile.pace) {
        case (.maintain, _): return 0
        case (.loseFat, .slow): return -250
        case (.loseFat, .medium): return -500
        case (.loseFat, .fast): return -750
        // Muscle grows slowly, so a small surplus keeps fat gain low.
        case (.buildMuscle, .slow): return 150
        case (.buildMuscle, .medium): return 250
        case (.buildMuscle, .fast): return 350
        }
    }

    /// The lowest daily goal Power suggests: not below resting burn, and not below a
    /// common safe minimum.
    static func minimumCalories(_ profile: NutritionProfile) -> Double {
        max(restingBurn(profile), profile.sex == .male ? 1500 : 1200)
    }

    /// Daily targets from a calorie goal: protein by bodyweight and goal, fat about a
    /// quarter of calories, and carbohydrates for the rest.
    static func targets(_ profile: NutritionProfile, calories: Double? = nil) -> NutritionTargets {
        var kcal = calories ?? (maintenance(profile) + goalAdjustment(profile))
        if profile.goal != .buildMuscle { kcal = max(kcal, minimumCalories(profile)) }
        kcal = (kcal / 10).rounded() * 10

        // Protein per kg: highest while losing fat, to keep muscle. For very heavy people,
        // count weight only up to a BMI of 27 so protein stays realistic.
        let gramsPerKg: Double = switch profile.goal {
        case .loseFat: 2.0
        case .buildMuscle: 1.8
        case .maintain: 1.6
        }
        let heightM = profile.heightCm / 100
        let proteinWeight = min(profile.weightKg, 27 * heightM * heightM)
        let protein = gramsPerKg * proteinWeight
        let fat = max(0.25 * kcal / 9, 0.6 * profile.weightKg)
        let carbohydrates = max((kcal - protein * 4 - fat * 9) / 4, 0)

        func round5(_ value: Double) -> Int { Int((value / 5).rounded() * 5) }
        return NutritionTargets(calories: Int(kcal), protein: round5(protein),
                                carbohydrates: round5(carbohydrates), fat: round5(fat))
    }

    /// Why Power suggests a different goal, or nil when the person is fine to go ahead.
    static func safetyNote(_ profile: NutritionProfile) -> String? {
        if profile.age < 18 {
            return String(localized: "You're under 18. Your body is still growing, so talk to a doctor or dietitian before eating less than you burn.")
        }
        if profile.goal == .loseFat {
            let bmi = profile.weightKg / pow(profile.heightCm / 100, 2)
            if bmi < 18.5 {
                return String(localized: "Your weight is already below the healthy range for your height. Losing more isn't recommended; talk to a doctor.")
            }
        }
        return nil
    }
}

// MARK: - Adaptive check-in

/// Learns the person's real calorie burn from what they logged and how their weight
/// changed over the last weeks, then suggests a corrected calorie goal.
///
/// If you ate 2,500 kcal a day on average and lost 0.25 kg a week, you really burn about
/// 2,500 + 0.25 × 7,700 / 7 ≈ 2,775 kcal a day, whatever the formula said.
struct CalorieCheckIn: Equatable {
    let averageIntake: Double
    /// Weight trend in kg per week (negative = losing).
    let weeklyWeightChange: Double
    let estimatedMaintenance: Double
    let suggestedCalories: Int
    let loggedDays: Int

    /// Days looked at, ending yesterday (today isn't complete yet).
    static let windowDays = 21
    /// Enough logged days and weigh-ins to trust the estimate.
    static let minimumLoggedDays = 10
    static let minimumWeighIns = 4
    static let minimumWeighInSpanDays = 10.0

    /// A check-in, or nil when there isn't enough data or the goal is already right.
    static func evaluate(entries: [NutritionEntry], weights: [BodyMeasurement],
                         profile: NutritionProfile, currentGoal: Int, now: Date = .now) -> CalorieCheckIn? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -windowDays, to: today) else { return nil }

        // Days count only if they look fully logged: at least 40% of the goal. A day with
        // just a snack logged would make it look like you eat far less than you do.
        let byDay = Dictionary(grouping: entries.filter { $0.date >= start && $0.date < today }) {
            calendar.startOfDay(for: $0.date)
        }
        let dailyTotals = byDay.values
            .map { $0.reduce(0) { $0 + $1.calories } }
            .filter { $0 >= 0.4 * Double(currentGoal) }
        guard dailyTotals.count >= minimumLoggedDays else { return nil }
        let averageIntake = dailyTotals.reduce(0, +) / Double(dailyTotals.count)

        let weighIns = weights
            .filter { $0.kind == .bodyweight && $0.date >= start && $0.date < now }
            .sorted { $0.date < $1.date }
        guard weighIns.count >= minimumWeighIns,
              let first = weighIns.first, let last = weighIns.last,
              last.date.timeIntervalSince(first.date) / 86_400 >= minimumWeighInSpanDays,
              let perDay = trendPerDay(weighIns) else { return nil }

        let maintenance = averageIntake - perDay * NutritionCalculator.kcalPerKg
        let suggested = NutritionCalculator.targets(profile, calories: maintenance + NutritionCalculator.goalAdjustment(profile)).calories
        // Only worth bothering about if it changes the goal noticeably.
        guard abs(suggested - currentGoal) >= 100 else { return nil }
        return CalorieCheckIn(averageIntake: averageIntake, weeklyWeightChange: perDay * 7,
                              estimatedMaintenance: maintenance, suggestedCalories: suggested,
                              loggedDays: dailyTotals.count)
    }

    /// Weight change per day as the slope of a straight line through all weigh-ins, so
    /// day-to-day water swings even out instead of one high or low reading deciding.
    static func trendPerDay(_ weighIns: [BodyMeasurement]) -> Double? {
        guard let origin = weighIns.first?.date else { return nil }
        let points = weighIns.map { ($0.date.timeIntervalSince(origin) / 86_400, $0.value) }
        let n = Double(points.count)
        let meanX = points.map(\.0).reduce(0, +) / n
        let meanY = points.map(\.1).reduce(0, +) / n
        let spread = points.map { ($0.0 - meanX) * ($0.0 - meanX) }.reduce(0, +)
        guard spread > 0 else { return nil }
        return points.map { ($0.0 - meanX) * ($0.1 - meanY) }.reduce(0, +) / spread
    }
}

// MARK: - Body fat estimate

/// Estimates body fat from what Power knows, using the most accurate method the data
/// allows: tape measurements first, then height and weight alone.
enum BodyFatEstimator {
    enum Method {
        /// US Navy formula: height, waist and neck (and hips for women). About ±3–4%.
        case navy
        /// Relative fat mass: height and waist. Better than BMI, a bit less exact than Navy.
        case waistToHeight
        /// From BMI, age and sex. Rough: muscular people come out too high.
        case bmi

        var title: String {
            switch self {
            case .navy: return String(localized: "US Navy formula (waist and neck)")
            case .waistToHeight: return String(localized: "Waist-to-height formula")
            case .bmi: return String(localized: "From BMI (rough)")
            }
        }

        /// Tape-measure methods are good enough to use for calorie calculation. The BMI
        /// method is built from the same height and weight, so it adds nothing there.
        var isGoodForCalculation: Bool { self != .bmi }
    }

    struct Estimate: Equatable {
        let percent: Double
        let method: Method
    }

    /// Latest tape measurements in centimetres, if taken in the last 90 days.
    struct TapeMeasurements {
        var waist: Double?
        var neck: Double?
        var hips: Double?

        init(_ measurements: [BodyMeasurement], now: Date = .now) {
            let cutoff = now.addingTimeInterval(-90 * 86_400)
            func latest(_ kind: BodyMeasurementKind) -> Double? {
                measurements.filter { $0.kind == kind && $0.date >= cutoff }.max { $0.date < $1.date }?.value
            }
            waist = latest(.waist)
            neck = latest(.neck)
            hips = latest(.hips)
        }

        init(waist: Double? = nil, neck: Double? = nil, hips: Double? = nil) {
            self.waist = waist
            self.neck = neck
            self.hips = hips
        }
    }

    static func estimate(_ profile: NutritionProfile, tape: TapeMeasurements) -> Estimate? {
        let height = profile.heightCm
        guard height > 100 else { return nil }
        let isMale = profile.sex == .male

        // Each method returns nil when it lacks data or the numbers don't make sense, and
        // the next, rougher method is tried.
        if let percent = navy(tape, height: height, isMale: isMale), let result = clamped(percent, .navy) {
            return result
        }

        // Relative fat mass (Woolcott & Bergman, 2018).
        if let waist = tape.waist, waist > 40 {
            let percent = (isMale ? 64 : 76) - 20 * (height / waist)
            if let result = clamped(percent, .waistToHeight) { return result }
        }

        // Deurenberg, from BMI.
        let bmi = profile.weightKg / pow(height / 100, 2)
        let percent = 1.20 * bmi + 0.23 * Double(profile.age) - 10.8 * (isMale ? 1 : 0) - 5.4
        return clamped(percent, .bmi)
    }

    /// US Navy formula (Hodgdon & Beckett) in centimetres. Women need hips as well.
    private static func navy(_ tape: TapeMeasurements, height: Double, isMale: Bool) -> Double? {
        guard let waist = tape.waist, let neck = tape.neck else { return nil }
        if isMale {
            guard waist > neck else { return nil }
            return 495 / (1.0324 - 0.19077 * log10(waist - neck) + 0.15456 * log10(height)) - 450
        }
        guard let hips = tape.hips, waist + hips > neck else { return nil }
        return 495 / (1.29579 - 0.35004 * log10(waist + hips - neck) + 0.22100 * log10(height)) - 450
    }

    /// Rounded to half a percent; nil for results no human body has (bad measurements).
    private static func clamped(_ percent: Double, _ method: Method) -> Estimate? {
        guard percent.isFinite, (3...60).contains(percent) else { return nil }
        return Estimate(percent: (percent * 2).rounded() / 2, method: method)
    }
}

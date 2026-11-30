import Foundation
import SwiftData

// All properties have defaults and every relationship is optional so the
// store can later be synced with iCloud (CloudKit) without a migration.

enum AppSchema {
    static let models: [any PersistentModel.Type] = [
        Exercise.self,
        Workout.self,
        WorkoutExercise.self,
        WorkoutSet.self,
        Routine.self,
        RoutineExercise.self,
        TrainingProgram.self,
        BodyMeasurement.self,
        NutritionEntry.self,
        ScannedProduct.self,
    ]
}

@Model
final class Exercise {
    var name: String = ""
    var muscleGroupRaw: String = MuscleGroup.other.rawValue
    var equipmentRaw: String = Equipment.other.rawValue
    var isCustom: Bool = false
    /// Rest timer length started after each completed set. 0 turns it off.
    var restSeconds: Int = 90
    var notes: String = ""
    /// Weight unit for this exercise only (e.g. lb for a machine labeled in pounds);
    /// nil follows the app setting. Weights are still stored in kilograms.
    var unitRaw: String?
    /// What a set records: weight × reps, time, distance + time, or weight + distance.
    var trackingRaw: String = TrackingType.weightReps.rawValue
    /// The user's own picture for this exercise (a photo or a generated drawing), as JPEG.
    /// Stored outside the database file and synced to iCloud as an asset.
    @Attribute(.externalStorage) var imageData: Data?

    @Relationship(deleteRule: .nullify, inverse: \WorkoutExercise.exercise)
    var workoutEntries: [WorkoutExercise]? = []

    @Relationship(deleteRule: .nullify, inverse: \RoutineExercise.exercise)
    var routineEntries: [RoutineExercise]? = []

    init(name: String, muscleGroup: MuscleGroup, equipment: Equipment, isCustom: Bool = false, restSeconds: Int = 90) {
        self.name = name
        self.muscleGroupRaw = muscleGroup.rawValue
        self.equipmentRaw = equipment.rawValue
        self.isCustom = isCustom
        self.restSeconds = restSeconds
    }

    var muscleGroup: MuscleGroup {
        get { MuscleGroup(rawValue: muscleGroupRaw) ?? .other }
        set { muscleGroupRaw = newValue.rawValue }
    }

    var equipment: Equipment {
        get { Equipment(rawValue: equipmentRaw) ?? .other }
        set { equipmentRaw = newValue.rawValue }
    }

    var tracking: TrackingType {
        get { TrackingType(rawValue: trackingRaw) ?? .weightReps }
        set { trackingRaw = newValue.rawValue }
    }

    var subtitle: String { "\(muscleGroup.title) · \(equipment.title)" }

    /// The unit to show this exercise's weights in.
    func unit(default appUnit: WeightUnit) -> WeightUnit {
        unitRaw.flatMap(WeightUnit.init(rawValue:)) ?? appUnit
    }

    /// Entries of this exercise in finished workouts, newest first.
    var completedEntries: [WorkoutExercise] {
        (workoutEntries ?? [])
            .filter { $0.workout?.endDate != nil }
            .sorted { ($0.workout?.startDate ?? .distantPast) > ($1.workout?.startDate ?? .distantPast) }
    }

    /// Every completed working set (warm-ups excluded) across all finished workouts.
    var completedWorkingSets: [WorkoutSet] {
        completedEntries.flatMap(\.completedSets).filter { $0.setType != .warmup }
    }
}

@Model
final class Workout {
    var name: String = "Workout"
    var startDate: Date = Date.now
    /// nil while the workout is in progress.
    var endDate: Date?
    /// False when the user finishes without adding the workout to History.
    /// The completed data remains available for statistics and personal records.
    var isSavedToHistory: Bool = true
    var notes: String = ""
    /// The routine this workout was started from, if any. Lets a program know where
    /// you are in its rotation, even after a routine is renamed.
    var routine: Routine?

    @Relationship(deleteRule: .cascade, inverse: \WorkoutExercise.workout)
    var exercises: [WorkoutExercise]? = []

    init(name: String, startDate: Date = .now) {
        self.name = name
        self.startDate = startDate
    }

    var sortedExercises: [WorkoutExercise] {
        (exercises ?? []).sorted { $0.order < $1.order }
    }

    /// Letter for each superset in this workout ("A", "B", …), in exercise order.
    var supersetLetters: [String: String] {
        var letters: [String: String] = [:]
        for id in sortedExercises.compactMap(\.supersetID) where letters[id] == nil {
            letters[id] = String(UnicodeScalar(UInt8(65 + letters.count % 26)))
        }
        return letters
    }

    var duration: TimeInterval {
        (endDate ?? .now).timeIntervalSince(startDate)
    }

    var totalVolumeKg: Double {
        sortedExercises.reduce(0) { $0 + $1.volumeKg }
    }

    var completedSetCount: Int {
        sortedExercises.reduce(0) { $0 + $1.completedSets.count }
    }
}

@Model
final class WorkoutExercise {
    var order: Int = 0
    var notes: String = ""
    /// Exercises sharing an ID are done back to back as a superset; nil when standalone.
    var supersetID: String?
    var exercise: Exercise?
    var workout: Workout?

    @Relationship(deleteRule: .cascade, inverse: \WorkoutSet.workoutExercise)
    var sets: [WorkoutSet]? = []

    init(order: Int) {
        self.order = order
    }

    var sortedSets: [WorkoutSet] {
        (sets ?? []).sorted { $0.order < $1.order }
    }

    var completedSets: [WorkoutSet] {
        sortedSets.filter(\.isDone)
    }

    /// Weight × reps of completed working sets, in kilograms.
    var volumeKg: Double {
        completedSets
            .filter { $0.setType != .warmup }
            .reduce(0) { $0 + $1.weightKg * Double($1.reps) }
    }

    var bestEstimatedOneRepMaxKg: Double {
        completedSets
            .filter { $0.setType != .warmup }
            .map(\.estimatedOneRepMaxKg)
            .max() ?? 0
    }
}

@Model
final class WorkoutSet {
    var order: Int = 0
    /// Always stored in kilograms; converted for display.
    var weightKg: Double = 0
    var reps: Int = 0
    /// For timed exercises (plank, cardio).
    var durationSeconds: Double = 0
    /// For distance exercises (running, carries).
    var distanceMeters: Double = 0
    var setTypeRaw: String = SetType.normal.rawValue
    var isDone: Bool = false
    var completedAt: Date?
    var workoutExercise: WorkoutExercise?

    init(order: Int, weightKg: Double = 0, reps: Int = 0) {
        self.order = order
        self.weightKg = weightKg
        self.reps = reps
    }

    var setType: SetType {
        get { SetType(rawValue: setTypeRaw) ?? .normal }
        set { setTypeRaw = newValue.rawValue }
    }

    var estimatedOneRepMaxKg: Double {
        OneRepMax.epley(weight: weightKg, reps: reps)
    }

    /// Something was entered for this set (reps, time or distance).
    var hasData: Bool {
        reps > 0 || durationSeconds > 0 || distanceMeters > 0
    }

    /// Copies the logged values (not the done state) from another set.
    func copyValues(from other: WorkoutSet) {
        weightKg = other.weightKg
        reps = other.reps
        durationSeconds = other.durationSeconds
        distanceMeters = other.distanceMeters
    }

    /// "80 kg × 8", "1:30", "5.2 km · 28:10", "60 kg · 40 m".
    func summary(_ tracking: TrackingType, unit: WeightUnit) -> String {
        switch tracking {
        case .weightReps:
            return "\(unit.format(kg: weightKg)) \(unit.rawValue) × \(reps)"
        case .duration:
            return durationSeconds.clockString
        case .distanceDuration:
            return "\(Distance.format(meters: distanceMeters, scale: .long, unit: unit)) · \(durationSeconds.clockString)"
        case .weightDistance:
            return "\(unit.format(kg: weightKg)) \(unit.rawValue) · \(Distance.format(meters: distanceMeters, scale: .short, unit: unit))"
        }
    }
}

@Model
final class Routine {
    var name: String = "New Routine"
    var notes: String = ""
    var createdAt: Date = Date.now
    /// The program this routine belongs to; nil for routines made by hand.
    var program: TrainingProgram?
    /// Position in the program's rotation.
    var programOrder: Int = 0

    @Relationship(deleteRule: .cascade, inverse: \RoutineExercise.routine)
    var exercises: [RoutineExercise]? = []

    /// Workouts started from this routine. They stay in History if the routine is deleted.
    @Relationship(deleteRule: .nullify, inverse: \Workout.routine)
    var workouts: [Workout]? = []

    init(name: String) {
        self.name = name
    }

    var sortedExercises: [RoutineExercise] {
        (exercises ?? []).sorted { $0.order < $1.order }
    }

    var summary: String {
        let names = sortedExercises.compactMap { $0.exercise?.name }
        return names.isEmpty ? "No exercises yet" : names.joined(separator: ", ")
    }
}

/// Routines that belong together, trained in order and repeated: e.g. a plan from the
/// plan builder or "Train like a pro". One program can be the main one, shown with
/// "Up next" at the top of the Workout tab.
@Model
final class TrainingProgram {
    var name: String = "Program"
    var summary: String = ""
    var daysPerWeek: Int = 3
    var createdAt: Date = Date.now
    /// Shown at the top of the Workout tab. Only one program is main at a time.
    var isMain: Bool = false

    /// Deleting a program deletes its routines; their workouts stay in History.
    @Relationship(deleteRule: .cascade, inverse: \Routine.program)
    var routines: [Routine]? = []

    init(name: String, summary: String = "", daysPerWeek: Int = 3) {
        self.name = name
        self.summary = summary
        self.daysPerWeek = daysPerWeek
    }

    var sortedRoutines: [Routine] {
        (routines ?? []).sorted { $0.programOrder < $1.programOrder }
    }

    /// Finished workouts started from this program's routines, newest first.
    var finishedWorkouts: [Workout] {
        (routines ?? [])
            .flatMap { $0.workouts ?? [] }
            .filter { $0.endDate != nil }
            .sorted { ($0.endDate ?? .distantPast) > ($1.endDate ?? .distantPast) }
    }

    /// The routine after the one trained last, starting over after the last routine.
    var nextRoutine: Routine? {
        let ordered = sortedRoutines
        guard let last = finishedWorkouts.first?.routine,
              let index = ordered.firstIndex(of: last) else { return ordered.first }
        return ordered[(index + 1) % ordered.count]
    }

    /// Workouts from this program finished in the current week.
    var workoutsThisWeek: Int {
        guard let week = Calendar.current.dateInterval(of: .weekOfYear, for: .now) else { return 0 }
        return finishedWorkouts.filter { week.contains($0.endDate ?? .distantPast) }.count
    }

    /// Makes this the main program and every other program a regular one.
    func makeMain(in context: ModelContext) {
        let programs = (try? context.fetch(FetchDescriptor<TrainingProgram>())) ?? []
        for program in programs { program.isMain = program == self }
        let oldGoal = UserDefaults.standard.object(forKey: Profile.weeklyGoalKey) as? Int ?? 3
        UserDefaults.standard.set(daysPerWeek, forKey: Profile.weeklyGoalKey)
        WeeklyGoalHistory.change(from: oldGoal, to: daysPerWeek)
    }
}

@Model
final class RoutineExercise {
    var order: Int = 0
    var targetSets: Int = 3
    var targetReps: Int = 10
    /// Same meaning as `WorkoutExercise.supersetID`; copied when a workout starts.
    var supersetID: String?
    var exercise: Exercise?
    var routine: Routine?

    init(order: Int, targetSets: Int = 3, targetReps: Int = 10) {
        self.order = order
        self.targetSets = targetSets
        self.targetReps = targetReps
    }
}

@Model
final class BodyMeasurement {
    var date: Date = Date.now
    var kindRaw: String = BodyMeasurementKind.bodyweight.rawValue
    /// Kilograms for bodyweight, percent for body fat, centimetres otherwise.
    var value: Double = 0

    init(date: Date = .now, kind: BodyMeasurementKind, value: Double) {
        self.date = date
        self.kindRaw = kind.rawValue
        self.value = value
    }

    var kind: BodyMeasurementKind {
        get { BodyMeasurementKind(rawValue: kindRaw) ?? .bodyweight }
        set { kindRaw = newValue.rawValue }
    }
}

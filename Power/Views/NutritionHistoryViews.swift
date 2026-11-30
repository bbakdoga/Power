import SwiftUI
import Charts
import SwiftData

// MARK: - Logging to a chosen day

extension EnvironmentValues {
    /// The day new food entries are logged to: today, unless a past day is selected on
    /// the Nutrition tab.
    @Entry var nutritionLogDay: Date = .now
}

enum NutritionLog {
    /// Time stamp for a new entry: now for today, otherwise the chosen day at the current
    /// time of day, so entries keep a sensible order within that day.
    static func timestamp(for day: Date) -> Date {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return .now }
        let time = calendar.dateComponents([.hour, .minute, .second], from: .now)
        return calendar.date(bySettingHour: time.hour ?? 12, minute: time.minute ?? 0,
                             second: time.second ?? 0, of: day) ?? day
    }

    /// "Today", "Yesterday" or e.g. "Mon, 24 Nov".
    static func title(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        return day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}

/// Calories and macros added up over some entries.
struct NutritionTotals {
    var calories = 0.0
    var protein = 0.0
    var carbohydrates = 0.0
    var fat = 0.0

    init(_ entries: [NutritionEntry] = []) {
        for entry in entries {
            calories += entry.calories
            protein += entry.proteinGrams
            carbohydrates += entry.carbohydrateGrams
            fat += entry.fatGrams
        }
    }
}

extension Array where Element == NutritionEntry {
    func on(_ day: Date) -> [NutritionEntry] {
        filter { Calendar.current.isDate($0.date, inSameDayAs: day) }
    }
}

// MARK: - Week strip

/// The selected day's week: one button per day with a calorie ring, and arrows to move
/// between weeks. Future days can't be picked.
struct NutritionWeekStrip: View {
    let entries: [NutritionEntry]
    let goal: Int
    @Binding var selectedDay: Date
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .system

    private var calendar: Calendar { .current }

    private var week: [Date] {
        guard let interval = calendar.dateInterval(of: .weekOfYear, for: selectedDay) else { return [selectedDay] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
    }

    private var isCurrentWeek: Bool {
        calendar.isDate(selectedDay, equalTo: .now, toGranularity: .weekOfYear)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button {
                    moveWeek(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .accessibilityLabel("Previous week")
                Spacer()
                Text(isCurrentWeek ? String(localized: "This week") : weekTitle)
                    .font(.headline)
                Spacer()
                Button {
                    moveWeek(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(isCurrentWeek)
                .accessibilityLabel("Next week")
            }
            .buttonStyle(.borderless)

            HStack(spacing: 4) {
                ForEach(week, id: \.self) { day in
                    dayButton(day)
                }
            }

            if !calendar.isDateInToday(selectedDay) {
                Button("Back to Today") {
                    withAnimation(.snappy) { selectedDay = calendar.startOfDay(for: .now) }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
        .sensoryFeedback(.selection, trigger: selectedDay)
    }

    private var weekTitle: String {
        guard let first = week.first, let last = week.last else { return "" }
        return "\(first.formatted(.dateTime.day().month(.abbreviated))) – \(last.formatted(.dateTime.day().month(.abbreviated)))"
    }

    private func dayButton(_ day: Date) -> some View {
        let isSelected = calendar.isDate(day, inSameDayAs: selectedDay)
        let isFuture = day > .now && !calendar.isDateInToday(day)
        let calories = NutritionTotals(entries.on(day)).calories
        let progress = goal > 0 ? min(calories / Double(goal), 1) : 0

        return Button {
            withAnimation(.snappy) { selectedDay = day }
        } label: {
            VStack(spacing: 6) {
                Text(day, format: .dateTime.weekday(.narrow))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                ZStack {
                    Circle()
                        .stroke(isSelected ? AnyShapeStyle(.white.opacity(0.35)) : AnyShapeStyle(.quaternary), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(theme.accent),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(day, format: .dateTime.day())
                        .font(.footnote.bold())
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                }
                .frame(width: 34, height: 34)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 14).fill(isSelected ? AnyShapeStyle(theme.accent) : AnyShapeStyle(.clear)))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(isFuture)
        .opacity(isFuture ? 0.35 : 1)
        .accessibilityLabel("\(NutritionLog.title(for: day)), \(Int(calories)) kcal")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Jumps a week back or forward, staying on the same weekday but never past today.
    private func moveWeek(by weeks: Int) {
        guard let day = calendar.date(byAdding: .weekOfYear, value: weeks, to: selectedDay) else { return }
        withAnimation(.snappy) { selectedDay = min(day, calendar.startOfDay(for: .now)) }
    }
}

// MARK: - Trends

/// Calories over the last 7 or 30 days, or per week over 3 months, with the goal line
/// and averages. Tapping a day's bar opens that day.
struct NutritionTrendsCard: View {
    let entries: [NutritionEntry]
    let goal: Int
    @Binding var selectedDay: Date
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .system
    @State private var range = Range.week
    @State private var chartSelection: Date?

    enum Range: String, CaseIterable, Identifiable {
        case week, month, quarter
        var id: String { rawValue }
        var title: String {
            switch self {
            case .week: return String(localized: "7 days")
            case .month: return String(localized: "30 days")
            case .quarter: return String(localized: "3 months")
            }
        }
    }

    /// One bar: a day, or a week shown as its average logged day.
    private struct Bar: Identifiable {
        let date: Date
        let calories: Double
        var id: Date { date }
    }

    private var calendar: Calendar { .current }
    private var today: Date { calendar.startOfDay(for: .now) }

    /// Days in the range, oldest first, ending today.
    private var days: [Date] {
        let count = range == .week ? 7 : range == .month ? 30 : 84
        return (0..<count).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
    }

    private var dailyTotals: [(day: Date, totals: NutritionTotals)] {
        let inRange = entries.filter { $0.date >= (days.first ?? today) }
        let byDay = Dictionary(grouping: inRange) { calendar.startOfDay(for: $0.date) }
        return days.map { ($0, NutritionTotals(byDay[$0] ?? [])) }
    }

    private var loggedDays: [NutritionTotals] {
        dailyTotals.map(\.totals).filter { $0.calories > 0 }
    }

    private var bars: [Bar] {
        let totals = dailyTotals
        guard range == .quarter else { return totals.map { Bar(date: $0.day, calories: $0.totals.calories) } }
        // Average over the days actually logged, so a forgotten day doesn't drag a week down.
        let weeks = Dictionary(grouping: totals) { calendar.dateInterval(of: .weekOfYear, for: $0.day)?.start ?? $0.day }
        return weeks.map { start, days in
            let logged = days.map(\.totals.calories).filter { $0 > 0 }
            return Bar(date: start, calories: logged.isEmpty ? 0 : logged.reduce(0, +) / Double(logged.count))
        }
        .sorted { $0.date < $1.date }
    }

    private func average(_ value: KeyPath<NutritionTotals, Double>) -> Double {
        let logged = loggedDays
        guard !logged.isEmpty else { return 0 }
        return logged.map { $0[keyPath: value] }.reduce(0, +) / Double(logged.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Trends")
                    .font(.headline)
                Spacer()
                Picker("Range", selection: $range) {
                    ForEach(Range.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 230)
            }

            if loggedDays.isEmpty {
                Text("Log food for a few days to see your trends here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                chart
                HStack {
                    stat(String(localized: "Avg. per day"), value: average(\.calories), unit: "kcal")
                    stat(String(localized: "Protein"), value: average(\.protein), unit: "g")
                    stat(String(localized: "Carbs"), value: average(\.carbohydrates), unit: "g")
                    stat(String(localized: "Fat"), value: average(\.fat), unit: "g")
                }
                Text("\(loggedDays.count) of \(days.count) days logged · averages count logged days only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
        .onChange(of: chartSelection) { _, date in
            // Bars are days except in the 3-month view, where they're weeks.
            guard let date, range != .quarter else { return }
            let day = calendar.startOfDay(for: date)
            if day <= today { withAnimation(.snappy) { selectedDay = day } }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(bars) { bar in
                BarMark(x: .value("Date", bar.date, unit: range == .quarter ? .weekOfYear : .day),
                        y: .value("Calories", bar.calories))
                    .foregroundStyle(isHighlighted(bar) ? AnyShapeStyle(theme.accent) : AnyShapeStyle(theme.accent.opacity(0.45)))
                    .cornerRadius(3)
            }
            if goal > 0 {
                RuleMark(y: .value("Goal", goal))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(.secondary)
                    .annotation(position: .top, alignment: .leading) {
                        Text("Goal \(goal)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .chartXSelection(value: $chartSelection)
        .chartXAxis {
            switch range {
            case .week:
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
                }
            case .month:
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            case .quarter:
                AxisMarks(values: .stride(by: .month)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated))
                }
            }
        }
        .frame(height: 180)
        .accessibilityLabel("Calories per \(range == .quarter ? String(localized: "week") : String(localized: "day"))")
    }

    private func isHighlighted(_ bar: Bar) -> Bool {
        range == .quarter
            ? calendar.isDate(bar.date, equalTo: selectedDay, toGranularity: .weekOfYear)
            : calendar.isDate(bar.date, inSameDayAs: selectedDay)
    }

    private func stat(_ title: String, value: Double, unit: String) -> some View {
        VStack(spacing: 2) {
            Text(value, format: .number.precision(.fractionLength(0)))
                .font(.headline)
                .monospacedDigit()
            Text(verbatim: "\(title) (\(unit))")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }
}

#Preview("Nutrition history") {
    let container = try! ModelContainer(for: NutritionEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    // Three weeks of sample meals, with a couple of days not logged.
    for daysAgo in 0..<21 where daysAgo % 6 != 4 {
        let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: .now)!
        for (name, kcal) in [("Oatmeal", 380.0), ("Chicken & rice", 720.0), ("Salmon", 610.0 + Double(daysAgo * 17 % 400))] {
            container.mainContext.insert(NutritionEntry(date: day, name: name, grams: 300, calories: kcal,
                                                        proteinGrams: kcal / 14, carbohydrateGrams: kcal / 9,
                                                        fatGrams: kcal / 30, source: .manual))
        }
    }
    return NutritionView().modelContainer(container)
}

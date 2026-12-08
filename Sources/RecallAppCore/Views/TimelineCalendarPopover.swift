import SwiftUI
import RecallKit

/// A spacious month grid, kept separate from the timeline's day-filtering logic.
package struct TimelineCalendarPopover: View {
    package let selectedDay: Date
    /// Days before this one cannot be chosen (an end date cannot precede its start date).
    package let earliestDay: Date?
    /// Nil permits future dates, for reminder scheduling. Browsing still defaults to today.
    package let latestDay: Date?
    /// Nil leaves shared date pickers unmarked; an empty set means no saved daily reviews.
    private let reviewDays: Set<Date>?
    /// Optional set of days that have eligible captures. When provided, only unreviewed days
    /// that actually have records show the warning marker; empty days remain neutral.
    private let recordedDays: Set<Date>?
    let selectDay: (Date) -> Void
    @State private var displayedMonth: Date
    @Environment(\.dismiss) private var dismiss

    package init(selectedDay: Date, earliestDay: Date? = nil, latestDay: Date? = .now, reviewDays: Set<Date>? = nil, recordedDays: Set<Date>? = nil, selectDay: @escaping (Date) -> Void) {
        self.selectedDay = selectedDay
        self.earliestDay = earliestDay.map { Calendar.current.startOfDay(for: $0) }
        self.latestDay = latestDay.map { Calendar.current.startOfDay(for: $0) }
        self.reviewDays = reviewDays.map { Set($0.map { Calendar.current.startOfDay(for: $0) }) }
        self.recordedDays = recordedDays.map { Set($0.map { Calendar.current.startOfDay(for: $0) }) }
        self.selectDay = selectDay
        _displayedMonth = State(initialValue: Calendar.current.dateInterval(of: .month, for: selectedDay)?.start ?? selectedDay)
    }

    private var calendar: Calendar { Calendar.current }
    private var today: Date { calendar.startOfDay(for: .now) }
    private enum ReviewStatus: Hashable {
        case saved, missing
        var title: String {
            RecallLocalization.both(
                self == .saved ? "已有回顾" : "有记录待生成",
                self == .saved ? "Review saved" : "Records awaiting review"
            )
        }
        @MainActor var color: Color { self == .saved ? RecallPalette.accent : RecallPalette.warning }
    }
    private func reviewStatus(on day: Date) -> ReviewStatus? {
        let day = calendar.startOfDay(for: day)
        guard let reviewDays, day <= today,
              earliestDay.map({ day >= $0 }) ?? true, latestDay.map({ day <= $0 }) ?? true else { return nil }
        if reviewDays.contains(day) { return .saved }
        if let recordedDays {
            return recordedDays.contains(day) ? .missing : nil
        }
        return .missing
    }
    private var monthTitle: String {
        displayedMonth.formatted(.dateTime.locale(RecallLocalization.locale).year().month(.wide))
    }
    private var weekdaySymbols: [String] {
        var localizedCalendar = calendar
        localizedCalendar.locale = RecallLocalization.locale
        return RecallLocalization.isEnglish ? localizedCalendar.shortStandaloneWeekdaySymbols : localizedCalendar.veryShortStandaloneWeekdaySymbols
    }
    private var days: [Date] {
        let first = calendar.dateInterval(of: .month, for: displayedMonth)?.start ?? displayedMonth
        let leadingDays = calendar.component(.weekday, from: first) - 1
        guard let start = calendar.date(byAdding: .day, value: -leadingDays, to: first) else { return [] }
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
    private var canMoveForward: Bool {
        guard let next = calendar.date(byAdding: .month, value: 1, to: displayedMonth) else { return false }
        return latestDay.map { next <= $0 } ?? true
    }
    private var canMoveBack: Bool {
        guard let earliestDay else { return true }
        let firstOfEarliest = calendar.dateInterval(of: .month, for: earliestDay)?.start ?? earliestDay
        return displayedMonth > firstOfEarliest
    }

    package var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                Text(monthTitle)
                    .font(.system(size: 20, weight: .medium))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                monthButton(offset: -1, symbol: "chevron.up", title: RecallLocalization.both("上个月", "Previous month"))
                    .disabled(!canMoveBack)
                monthButton(offset: 1, symbol: "chevron.down", title: RecallLocalization.both("下个月", "Next month"))
                    .disabled(!canMoveForward)
            }
            .padding(.horizontal, 8)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 4) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, label in
                    Text(label)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(RecallPalette.secondary)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .accessibilityHidden(true)
                }
                ForEach(days, id: \.self) { day in
                    dayButton(day)
                }
            }
            if reviewDays != nil {
                HStack(spacing: 18) {
                    ForEach([ReviewStatus.saved, .missing], id: \.self) { status in
                        HStack(spacing: 6) {
                            reviewMarker(status)
                            Text(status == .missing && recordedDays == nil
                                 ? RecallLocalization.both("暂无回顾", "No review")
                                 : status.title)
                                .foregroundStyle(RecallPalette.secondary)
                        }
                    }
                }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
            }
        }
        .padding(16)
        .frame(width: 336)
        .background(RecallPalette.background)
        .onExitCommand { dismiss() }
    }

    private func monthButton(offset: Int, symbol: String, title: String) -> some View {
        Button {
            if let month = calendar.date(byAdding: .month, value: offset, to: displayedMonth) {
                displayedMonth = month
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(RecallPalette.secondary)
                .frame(width: 28, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private func dayButton(_ day: Date) -> some View {
        let isSelected = calendar.isDate(day, inSameDayAs: selectedDay)
        let isToday = calendar.isDate(day, inSameDayAs: today)
        let isCurrentMonth = calendar.isDate(day, equalTo: displayedMonth, toGranularity: .month)
        let isTooLate = latestDay.map { day > $0 } ?? false
        let isTooEarly = earliestDay.map { calendar.startOfDay(for: day) < $0 } ?? false
        let status = reviewStatus(on: day)
        let dayColor = isCurrentMonth && !isTooLate && !isTooEarly ? (status?.color ?? RecallPalette.text) : RecallPalette.secondary.opacity(0.6)
        let dayLabel = day.formatted(.dateTime.locale(RecallLocalization.locale).year().month(.wide).day().weekday(.wide))
        let description = ([dayLabel] + (status.map { [$0.title] } ?? [])).joined(separator: " · ")
        let accessibilityStatus = [isSelected ? RecallLocalization.both("已选择", "Selected") : nil,
                                   isToday ? RecallLocalization.both("今天", "Today") : nil, status?.title].compactMap { $0 }.joined(separator: " · ")
        return Button {
            selectDay(day)
            dismiss()
        } label: {
            Text("\(calendar.component(.day, from: day))")
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isSelected ? RecallPalette.onAccent : dayColor)
                .frame(width: 34, height: 34)
                .background(isSelected ? RecallPalette.accent : (status == .missing && isCurrentMonth ? RecallPalette.warning.opacity(0.06) : Color.clear), in: Circle())
                .overlay {
                    if isToday && !isSelected {
                        Circle().stroke(RecallPalette.accent.opacity(0.65), lineWidth: 1)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let status { reviewMarker(status).offset(y: 6).accessibilityHidden(true) }
                }
                .frame(maxWidth: .infinity, minHeight: reviewDays == nil ? 38 : 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isTooLate || isTooEarly)
        .accessibilityLabel(dayLabel)
        .accessibilityValue(accessibilityStatus)
        .help(description)
    }
    private func reviewMarker(_ status: ReviewStatus) -> some View {
        Circle().fill(status == .saved ? status.color : Color.clear)
            .overlay(Circle().stroke(status.color, lineWidth: 1.5)).frame(width: 6, height: 6)
    }
}


/// A date field that opens the same month grid as the timeline, replacing the system stepper field.
struct CalendarDateField: View {
    let title: String
    @Binding var date: Date
    var earliest: Date? = nil
    @State private var isOpen = false

    package var body: some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(RecallPalette.text)
            Button { isOpen.toggle() } label: {
                HStack(spacing: 8) {
                    Text(date.formatted(.dateTime.year().month().day())).fontWeight(.medium)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(RecallPalette.secondary)
                }
            }
            .buttonStyle(.bordered)
            .help("选择\(title)")
            .accessibilityLabel(title)
            .accessibilityValue(date.formatted(date: .complete, time: .omitted))
            .popover(isPresented: $isOpen, arrowEdge: .top) {
                TimelineCalendarPopover(selectedDay: date, earliestDay: earliest) { day in
                    date = Calendar.current.startOfDay(for: day)
                    isOpen = false
                }
            }
        }
        .fixedSize()
    }
}

import SwiftUI
import RecallKit

/// Chooses a day in Recall's month grid and lets the user edit the clock time separately.
struct CalendarDateTimeField: View {
    let title: String
    @Binding var date: Date
    var earliestDay: Date? = nil
    var alignsControl = false
    @State private var showsCalendar = false

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(alignsControl ? .system(size: 15, weight: .medium) : .body)
                .foregroundStyle(alignsControl ? RecallPalette.text : Color.primary)
            if alignsControl { Spacer(minLength: 12) }
            dateButton
            .popover(isPresented: $showsCalendar) {
                TimelineCalendarPopover(selectedDay: date, earliestDay: earliestDay, latestDay: nil) { day in
                    date = Self.moving(date, to: day)
                    showsCalendar = false
                }
            }
            let timeLabel = RecallLocalization.both("\(title) · 时刻", "\(title), time")
            DatePicker(timeLabel, selection: $date, displayedComponents: .hourAndMinute)
                .datePickerStyle(.field).labelsHidden().fixedSize()
                .accessibilityLabel(timeLabel)
            if !alignsControl { Spacer(minLength: 0) }
        }
        .padding(.vertical, alignsControl ? 16 : 0)
        .frame(minHeight: alignsControl ? 56 : nil, alignment: .center)
    }

    private var dateButton: some View {
        let day = date.formatted(.dateTime.locale(RecallLocalization.locale).year().month(.abbreviated).day())
        return Group {
            if alignsControl {
                Button { showsCalendar.toggle() } label: { SettingsCapsuleChrome(title: day) }
                    .buttonStyle(.plain)
            } else {
                Button { showsCalendar.toggle() } label: {
                    Label(day, systemImage: "calendar").foregroundStyle(RecallPalette.accent)
                }
                .buttonStyle(.bordered)
            }
        }
        .accessibilityLabel(RecallLocalization.both("\(title) · 日期", "\(title), date"))
        .accessibilityValue(date.formatted(.dateTime.locale(RecallLocalization.locale).year().month(.wide).day()))
    }

    static func moving(_ date: Date, to day: Date, calendar: Calendar = .current) -> Date {
        let clock = calendar.dateComponents([.hour, .minute], from: date)
        return calendar.date(bySettingHour: clock.hour ?? 9, minute: clock.minute ?? 0, second: 0, of: day) ?? day
    }
}

struct ReminderCalendarPreview: View {
    var body: some View {
        TimelineCalendarPopover(selectedDay: Calendar.current.date(byAdding: .month, value: 1, to: .now)!, earliestDay: .now, latestDay: nil) { _ in }
    }
}

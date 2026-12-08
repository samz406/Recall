import SwiftUI
import RecallKit

/// Chooses a day in Recall's month grid and lets the user edit the clock time separately.
package struct CalendarDateTimeField: View {
    let title: String
    @Binding var date: Date
    var earliestDay: Date? = nil
    var alignsControl = false
    /// Date and time share one height, fill and border so both read as buttons.
    var matchedControls = false
    @State private var showsCalendar = false
    @State private var showsTime = false

    package var body: some View {
        if matchedControls { matchedBody } else { legacyBody }
    }

    private var legacyBody: some View {
        HStack(spacing: 12) {
            if !title.isEmpty {
                Text(title)
                    .font(alignsControl ? .system(size: 15, weight: .medium) : .body)
                    .foregroundStyle(alignsControl ? RecallPalette.text : Color.primary)
            }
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

    private var matchedBody: some View {
        HStack(spacing: 8) {
            if !title.isEmpty {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(RecallPalette.text)
                Spacer(minLength: 12)
            }
            matchedButton(dayLabel, systemImage: "calendar") { showsCalendar.toggle() }
                .popover(isPresented: $showsCalendar) {
                    TimelineCalendarPopover(selectedDay: date, earliestDay: earliestDay, latestDay: nil) { day in
                        date = Self.moving(date, to: day)
                        showsCalendar = false
                    }
                }
                .accessibilityLabel(RecallLocalization.both(title.isEmpty ? "日期" : "\(title) · 日期", title.isEmpty ? "Date" : "\(title), date"))
                .accessibilityValue(date.formatted(.dateTime.locale(RecallLocalization.locale).year().month(.wide).day()))
            matchedButton(clockLabel, systemImage: "clock") { showsTime.toggle() }
                .popover(isPresented: $showsTime) {
                    DatePicker(timeAccessibilityLabel, selection: $date, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.stepperField)
                        .labelsHidden()
                        .padding(12)
                }
                .accessibilityLabel(timeAccessibilityLabel)
        }
    }

    private var dayLabel: String {
        date.formatted(.dateTime.locale(RecallLocalization.locale).year().month(.abbreviated).day())
    }

    private var clockLabel: String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private var timeAccessibilityLabel: String {
        RecallLocalization.both(title.isEmpty ? "时刻" : "\(title) · 时刻", title.isEmpty ? "Time" : "\(title), time")
    }

    private func matchedButton(_ label: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage).font(.system(size: 12, weight: .medium)).foregroundStyle(RecallPalette.accent)
                Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(RecallPalette.text).lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(RecallPalette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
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

    package static func moving(_ date: Date, to day: Date, calendar: Calendar = .current) -> Date {
        let clock = calendar.dateComponents([.hour, .minute], from: date)
        return calendar.date(bySettingHour: clock.hour ?? 9, minute: clock.minute ?? 0, second: 0, of: day) ?? day
    }
}

struct ReminderCalendarPreview: View {
    var body: some View {
        TimelineCalendarPopover(selectedDay: Calendar.current.date(byAdding: .month, value: 1, to: .now)!, earliestDay: .now, latestDay: nil) { _ in }
    }
}

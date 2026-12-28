import SwiftUI

/// Chooses the date a podcast's auto add to Up Next is paused until
struct AutoAddPauseView: View {
    @EnvironmentObject private var theme: Theme
    @Environment(\.dismiss) private var dismiss

    @State private var date: Date

    private let earliestDate: Date
    private let isPaused: Bool
    private let onChange: (Date?) -> Void

    /// - Parameter onChange: Called with the start of the chosen day, or `nil` to end the pause
    init(pausedUntil: Date?, now: Date = Date(), calendar: Calendar = .current, onChange: @escaping (Date?) -> Void) {
        let today = calendar.startOfDay(for: now)
        earliestDate = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        isPaused = pausedUntil != nil
        self.onChange = onChange
        _date = State(initialValue: pausedUntil ?? calendar.date(byAdding: .day, value: 7, to: today) ?? now)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    DatePicker(L10n.settingsAutoAddPauseUntil, selection: $date, in: earliestDate..., displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .labelsHidden()

                    Text(L10n.settingsAutoAddPauseUntilDescription)
                        .font(.footnote)
                        .foregroundStyle(AppTheme.color(for: .primaryText02, theme: theme))
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if isPaused {
                        Button(L10n.settingsAutoAddPauseResumeNow) {
                            save(nil)
                        }
                    }
                }
                .padding(.horizontal)
            }
            .background(AppTheme.color(for: .primaryUi01, theme: theme))
            .navigationTitle(L10n.settingsAutoAddPauseUntil)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.cancel) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.done) {
                        save(Calendar.current.startOfDay(for: date))
                    }
                }
            }
        }
        .tint(AppTheme.color(for: .primaryInteractive01, theme: theme))
    }

    private func save(_ date: Date?) {
        onChange(date)
        dismiss()
    }
}

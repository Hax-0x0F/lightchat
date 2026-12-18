import SwiftUI

/// The row between messages that are far apart in time: the time, and the day
/// when it is a new day (HIG, Typography: caption text for secondary
/// information; the day in the semibold weight of the same style).
struct TimeHeader: View {
    let date: Date
    let withDay: Bool

    var body: some View {
        HStack(spacing: 4) {
            if withDay {
                Text(date.dayLabel()).fontWeight(.semibold)
            }
            Text(date.timeLabel)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.top, withDay ? 20 : 12)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }
}

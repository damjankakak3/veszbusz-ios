import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// Grey rows in the shape of what is coming, instead of a wheel on an empty page.
struct PlaceholderRows<Row: View>: View {
    private let label: String
    private let count: Int
    private let row: (Int) -> Row
    @State private var isDim = false
    @Environment(\.accessibilityReduceMotion) private var isStill

    init(_ label: String, count: Int = 8, @ViewBuilder row: @escaping (Int) -> Row) {
        self.label = label
        self.count = count
        self.row = row
    }

    var body: some View {
        ForEach(0..<count, id: \.self) { index in
            row(index)
                .redacted(reason: .placeholder)
                .opacity(isDim ? 0.45 : 1)
                .animation(isStill ? nil : .easeInOut(duration: 0.8).repeatForever(), value: isDim)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                // One row speaks for all of them.
                .accessibilityHidden(index > 0)
        }
        .onAppear { isDim = !isStill }
    }
}

/// A line's badge, two lines of text and something at the end: most lists of the app.
struct PlaceholderLabel: View {
    let index: Int
    var hasBadge = true
    var hasEnd = true

    var body: some View {
        HStack(spacing: 12) {
            if hasBadge { block(width: 50, height: 26, radius: 9) }
            VStack(alignment: .leading, spacing: 7) {
                block(width: [170, 130, 190, 150][index % 4], height: 15)
                block(width: [90, 120, 70, 105][index % 4], height: 11)
            }
            Spacer(minLength: 0)
            if hasEnd { block(width: 52, height: 18) }
        }
        .padding(.vertical, 5)
    }

    private func block(width: Double, height: Double, radius: Double = 5) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.quaternary).frame(width: width, height: height)
    }
}

/// A whole page of them.
struct PlaceholderPage: View {
    let label: String
    var hasBadge = true
    var hasEnd = true

    var body: some View {
        List { PlaceholderRows(label, count: 10) { PlaceholderLabel(index: $0, hasBadge: hasBadge, hasEnd: hasEnd) } }
            .compactPage()
            .scrollDisabled(true)
    }
}

/// The colour of a map before its streets.
struct EmptyMap: View {
    var body: some View { Rectangle().fill(Color(.tertiarySystemFill)).frame(height: 230).accessibilityHidden(true) }
}

/// A map in a list. Starting one holds the phone up for a moment, and all that moves would stop with it:
/// it comes when the page stands still.
struct ListMap<Content: View>: View {
    /// Kept by the page, so a map scrolled away and back is there at once.
    @Binding var isOpen: Bool
    @ViewBuilder let map: Content
    /// The map is in, unseen until it has started.
    @State private var isStarting = false

    var body: some View {
        ZStack {
            EmptyMap()
            if isOpen || isStarting { map.opacity(isOpen ? 1 : 0) }
        }
        .frame(height: 230)
        .listRowInsets(EdgeInsets())
        .task {
            guard !isOpen else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            isStarting = true
            // The first map of all takes longest. It is done when short naps last no longer than they should.
            var calm = 0
            for _ in 0..<20 where calm < 3 {
                let start = ContinuousClock.now
                try? await Task.sleep(for: .milliseconds(80))
                calm = ContinuousClock.now - start < .milliseconds(110) ? calm + 1 : 0
            }
            if !Task.isCancelled { withAnimation(.smooth(duration: 0.35)) { isOpen = true } }
        }
    }
}

/// A trip that is still loading: the vehicle's state and the stops, over the map's place if it has one.
struct PlaceholderTrip: View {
    let label: String
    let color: String
    var hasMap = false
    var hasStatus = true

    var body: some View {
        List {
            if hasMap { EmptyMap().listRowInsets(EdgeInsets()) }
            if hasStatus { PlaceholderRows(label, count: 1) { PlaceholderLabel(index: $0, hasBadge: false, hasEnd: false) } }
            Section {
                PlaceholderRows(label, count: 12) { index in
                    TimelineRow(
                        stop: TimelineStop(id: index, name: ["Blaha Lujza tér M", "Astoria M", "Uránia"][index % 3], mark: .upcoming, time: Date()),
                        color: color, isFirst: index == 0, isLast: false
                    )
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 16))
            } header: {
                Text("Megállók").textCase(nil)
            }
        }
        .compactPage()
        .timelineList()
        .scrollDisabled(true)
    }
}

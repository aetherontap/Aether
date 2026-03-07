import ActivityKit
import WidgetKit
import SwiftUI

struct AgentButlerLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentButlerWidgetAttributes.self) { context in
            // Lock Screen / Banner UI
            lockScreenView(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                // Expanded Dynamic Island
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: "person.3.fill")
                            .font(.caption)
                        Text("Butler")
                            .font(.caption.bold())
                    }
                    .foregroundStyle(.secondary)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.pendingCount)")
                        .font(.title2.bold())
                        .foregroundStyle(.green)
                }

                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.topActionTitle)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text("Tap to review")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(context.state.lastUpdated.formatted(.relative(presentation: .named)))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            } compactLeading: {
                Image(systemName: "person.3.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            } compactTrailing: {
                Text("\(context.state.pendingCount)")
                    .font(.caption.bold())
                    .foregroundStyle(.green)
            } minimal: {
                Text("\(context.state.pendingCount)")
                    .font(.caption.bold())
                    .foregroundStyle(.green)
            }
        }
    }

    @ViewBuilder
    private func lockScreenView(context: ActivityViewContext<AgentButlerWidgetAttributes>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "person.3.fill")
                    .font(.caption)
                Text("AgentButler")
                    .font(.subheadline.bold())
                Spacer()
                Text("\(context.state.pendingCount) action\(context.state.pendingCount == 1 ? "" : "s") ready")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !context.state.topActionTitle.isEmpty {
                HStack(spacing: 8) {
                    Circle()
                        .fill(.green)
                        .frame(width: 8, height: 8)
                    Text(context.state.topActionTitle)
                        .font(.subheadline)
                        .lineLimit(1)
                }
            }
        }
        .padding()
    }
}

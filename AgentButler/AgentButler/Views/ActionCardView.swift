import SwiftUI

struct ActionCardView: View {
    let card: ActionCard
    let showAgentTrace: Bool
    let hapticFeedback: Bool
    let onApprove: () -> Void
    let onEdit: () -> Void
    let onReject: () -> Void

    @State private var showTrace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header row
            HStack(alignment: .top, spacing: 12) {
                if let systemImage = card.thumbnailSystemImage {
                    Image(systemName: systemImage)
                        .font(.title2)
                        .foregroundStyle(card.sourceService.color)
                        .frame(width: 44, height: 44)
                        .background(card.sourceService.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(card.title)
                        .font(.headline)
                        .lineLimit(2)

                    Text(card.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }

            // Agent trace (expandable, gated by settings)
            if showAgentTrace, !card.agentTrace.isEmpty {
                DisclosureGroup(isExpanded: $showTrace) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(card.agentTrace) { step in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: step.agentRole.icon)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(step.agentRole.rawValue)
                                        .font(.caption.bold())
                                        .foregroundStyle(.secondary)
                                    Text(step.result)
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "brain.head.profile")
                            .font(.caption2)
                        Text("Team thinking")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                }
            }

            // Source and time
            HStack {
                Label(card.sourceService.rawValue, systemImage: card.sourceService.icon)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Text(card.createdAt.formatted(.relative(presentation: .named)))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            // Action buttons
            HStack(spacing: 12) {
                Button {
                    if hapticFeedback {
                        UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    }
                    onReject()
                } label: {
                    Label("Reject", systemImage: "xmark")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(.red)

                Button {
                    if hapticFeedback {
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    onEdit()
                } label: {
                    Label("Edit", systemImage: "pencil")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(.orange)

                Button {
                    if hapticFeedback {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                    onApprove()
                } label: {
                    Label("Approve", systemImage: "checkmark")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
            }
        }
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
    }
}

#Preview {
    ActionCardView(
        card: ActionCard.sampleCards[0],
        showAgentTrace: true,
        hapticFeedback: true,
        onApprove: {},
        onEdit: {},
        onReject: {}
    )
    .padding()
}

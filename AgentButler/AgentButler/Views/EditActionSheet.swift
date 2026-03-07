import SwiftUI

struct EditActionSheet: View {
    let card: ActionCard
    let onSend: (ActionCard) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editedContent: String

    init(card: ActionCard, onSend: @escaping (ActionCard) -> Void) {
        self.card = card
        self.onSend = onSend
        self._editedContent = State(initialValue: card.proposedAction.preFilledContent ?? "")
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                // Card info
                HStack(spacing: 12) {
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
                        Text(card.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal)

                // Metadata
                if !card.proposedAction.metadata.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(card.proposedAction.metadata.sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                            HStack {
                                Text(key.capitalized)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(value)
                                    .font(.caption)
                            }
                        }
                    }
                    .padding()
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                }

                // Editable content
                if card.proposedAction.preFilledContent != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Message")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal)

                        TextEditor(text: $editedContent)
                            .font(.body)
                            .padding(12)
                            .frame(minHeight: 150)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal)
                    }
                }

                Spacer()
            }
            .padding(.top)
            .navigationTitle("Edit Action")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        var updatedCard = card
                        updatedCard.status = .edited
                        updatedCard.proposedAction.preFilledContent = editedContent
                        onSend(updatedCard)
                        dismiss()
                    }
                    .bold()
                }
            }
        }
    }
}

#Preview {
    EditActionSheet(card: ActionCard.sampleCards[1]) { _ in }
}

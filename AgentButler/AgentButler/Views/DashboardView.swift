import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var appState: AppState
    @State private var showingEditSheet = false
    @State private var editingCard: ActionCard?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    headerSection
                    cardsList
                }
                .padding(.horizontal)
                .padding(.bottom, 32)
            }
            .refreshable {
                await appState.runFullScan()
            }
            .navigationTitle("AgentButler")
            .navigationBarTitleDisplayMode(.large)
            .sheet(item: $editingCard) { card in
                EditActionSheet(card: card) { updatedCard in
                    Task {
                        await appState.approveCard(updatedCard)
                    }
                }
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your Agent Team")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text("Watching \(appState.connectedServices.count) services")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if appState.isScanning {
                    ProgressView()
                        .controlSize(.regular)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                }
            }

            if !appState.connectedServices.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(appState.connectedServices).sorted(by: { $0.rawValue < $1.rawValue })) { service in
                            ServiceChip(service: service)
                        }
                    }
                }
            }

            if let lastScan = appState.lastScanDate {
                Text("Last scan: \(lastScan.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Cards List

    private var cardsList: some View {
        LazyVStack(spacing: 16) {
            if appState.actionCards.isEmpty {
                emptyState
            } else {
                ForEach(appState.actionCards.filter { $0.status == .pending }) { card in
                    ActionCardView(
                        card: card,
                        showAgentTrace: appState.settings.showAgentTrace,
                        hapticFeedback: appState.settings.hapticFeedback,
                        onApprove: {
                            Task { await appState.approveCard(card) }
                        },
                        onEdit: {
                            editingCard = card
                        },
                        onReject: {
                            appState.rejectCard(card)
                        }
                    )
                    .transition(.asymmetric(
                        insertion: .scale.combined(with: .opacity),
                        removal: .slide.combined(with: .opacity)
                    ))
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)
            Text("All caught up!")
                .font(.title2.bold())
            Text("Your agent team is monitoring your services.\nPull down to scan again.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 60)
    }
}

// MARK: - Service Chip

struct ServiceChip: View {
    let service: ServiceType

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: service.icon)
                .font(.caption2)
            Text(service.rawValue)
                .font(.caption2.weight(.medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(service.color.opacity(0.15), in: Capsule())
        .foregroundStyle(service.color)
    }
}

#Preview {
    DashboardView()
        .environmentObject(AppState())
}

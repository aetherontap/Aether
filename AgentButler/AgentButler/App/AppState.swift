import SwiftUI
import Combine

@MainActor
final class AppState: ObservableObject {
    @Published var actionCards: [ActionCard] = []
    @Published var connectedServices: Set<ServiceType> = []
    @Published var isScanning = false
    @Published var lastScanDate: Date?
    @Published var settings = AppSettings() {
        didSet {
            guard !isLoadingState else { return }
            persistState()
        }
    }

    private let agentOrchestrator = AgentOrchestrator()
    private var isLoadingState = false

    init() {
        loadPersistedState()
        loadBackgroundCards()
        #if DEBUG
        if actionCards.isEmpty {
            loadSampleCards()
        }
        #endif
    }

    func refreshIfNeeded() async {
        guard !isScanning, settings.autoScanOnOpen else { return }
        await runFullScan()
    }

    func runFullScan() async {
        isScanning = true
        defer {
            isScanning = false
            lastScanDate = Date()
        }

        let newCards = await agentOrchestrator.runFullScan(
            services: connectedServices
        )
        withAnimation(.spring(duration: 0.4)) {
            for card in newCards {
                if !actionCards.contains(where: { $0.id == card.id }) {
                    actionCards.insert(card, at: 0)
                }
            }
        }
        await updateLiveActivity()
    }

    func approveCard(_ card: ActionCard) async {
        let cardId = card.id
        if let index = actionCards.firstIndex(where: { $0.id == cardId }) {
            actionCards[index].status = .approved
        }

        await agentOrchestrator.executeAction(for: card)

        withAnimation {
            actionCards.removeAll { $0.id == cardId }
        }
        await updateLiveActivity()
    }

    func rejectCard(_ card: ActionCard) {
        withAnimation {
            actionCards.removeAll { $0.id == card.id }
        }
        Task { await updateLiveActivity() }
    }

    func connectService(_ service: ServiceType) {
        connectedServices.insert(service)
        persistState()
    }

    func disconnectService(_ service: ServiceType) {
        connectedServices.remove(service)
        persistState()
    }

    private func loadPersistedState() {
        isLoadingState = true
        defer { isLoadingState = false }

        if let data = UserDefaults.standard.data(forKey: "connectedServices"),
           let services = try? JSONDecoder().decode(Set<ServiceType>.self, from: data) {
            connectedServices = services
        }
        if let data = UserDefaults.standard.data(forKey: "appSettings"),
           let saved = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = saved
        }
    }

    private func persistState() {
        if let data = try? JSONEncoder().encode(connectedServices) {
            UserDefaults.standard.set(data, forKey: "connectedServices")
        }
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: "appSettings")
        }
    }

    private func loadBackgroundCards() {
        let bgCards = BackgroundTaskManager.loadPendingCards()
        for card in bgCards where !actionCards.contains(where: { $0.id == card.id }) {
            actionCards.insert(card, at: 0)
        }
        BackgroundTaskManager.clearPendingCards()
    }

    private func loadSampleCards() {
        actionCards = ActionCard.sampleCards
    }

    // MARK: - Live Activity

    private func updateLiveActivity() async {
        let pending = actionCards.filter { $0.status == .pending }
        if pending.isEmpty {
            await LiveActivityManager.shared.endActivity()
        } else {
            let top = pending[0]
            await LiveActivityManager.shared.updateActivity(
                pendingCount: pending.count,
                topAction: top.title,
                service: top.sourceService.rawValue
            )
        }
    }
}

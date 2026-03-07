import SwiftUI
import Combine

@MainActor
final class AppState: ObservableObject {
    @Published var actionCards: [ActionCard] = []
    @Published var connectedServices: Set<ServiceType> = []
    @Published var isScanning = false
    @Published var lastScanDate: Date?
    @Published var settings = AppSettings() {
        didSet { persistState() }
    }

    private let agentOrchestrator = AgentOrchestrator()

    init() {
        loadPersistedState()
        loadSampleCards()
    }

    func refreshIfNeeded() async {
        guard !isScanning else { return }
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
    }

    func approveCard(_ card: ActionCard) async {
        // Capture the card ID before the suspension point, then re-lookup after.
        // The index may shift while executeAction is awaited.
        let cardId = card.id
        if let index = actionCards.firstIndex(where: { $0.id == cardId }) {
            actionCards[index].status = .approved
        }

        await agentOrchestrator.executeAction(for: card)

        withAnimation {
            actionCards.removeAll { $0.id == cardId }
        }
    }

    func rejectCard(_ card: ActionCard) {
        withAnimation {
            actionCards.removeAll { $0.id == card.id }
        }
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

    private func loadSampleCards() {
        actionCards = ActionCard.sampleCards
    }
}

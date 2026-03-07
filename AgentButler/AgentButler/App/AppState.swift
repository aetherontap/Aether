import SwiftUI
import Combine

@MainActor
final class AppState: ObservableObject {
    @Published var actionCards: [ActionCard] = []
    @Published var connectedServices: Set<ServiceType> = []
    @Published var isScanning = false
    @Published var lastScanDate: Date?
    @Published var settings = AppSettings()

    private let agentOrchestrator = AgentOrchestrator()
    private let keychainManager = KeychainManager.shared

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
        guard let index = actionCards.firstIndex(where: { $0.id == card.id }) else { return }
        actionCards[index].status = .approved
        await agentOrchestrator.executeAction(for: card)
        withAnimation {
            actionCards.remove(at: index)
        }
    }

    func rejectCard(_ card: ActionCard) {
        guard let index = actionCards.firstIndex(where: { $0.id == card.id }) else { return }
        withAnimation {
            actionCards[index].status = .rejected
            actionCards.remove(at: index)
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

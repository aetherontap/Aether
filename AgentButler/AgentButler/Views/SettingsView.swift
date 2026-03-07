import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var showingOAuthSheet = false
    @State private var oauthService: ServiceType?

    var body: some View {
        NavigationStack {
            List {
                servicesSection
                proactiveSection
                preferencesSection
                aboutSection
            }
            .navigationTitle("Settings")
            .sheet(item: $oauthService) { service in
                OAuthConnectSheet(service: service) { success in
                    if success {
                        appState.connectService(service)
                    }
                    oauthService = nil
                }
            }
        }
    }

    // MARK: - Services

    private var servicesSection: some View {
        Section {
            ForEach(ServiceType.allCases) { service in
                ServiceRow(
                    service: service,
                    isConnected: appState.connectedServices.contains(service),
                    onToggle: { connect in
                        if connect {
                            if service.requiresOAuth {
                                oauthService = service
                            } else {
                                appState.connectService(service)
                            }
                        } else {
                            appState.disconnectService(service)
                        }
                    }
                )
            }
        } header: {
            Text("Connected Services")
        } footer: {
            Text("All data processing happens on-device. Only Plaid requires a network connection for transaction syncing.")
        }
    }

    // MARK: - Proactive

    private var proactiveSection: some View {
        Section("Proactive Modes") {
            Toggle(isOn: $appState.settings.morningReviewEnabled) {
                Label("Morning Review", systemImage: "sunrise.fill")
            }

            if appState.settings.morningReviewEnabled {
                DatePicker(
                    "Review Time",
                    selection: $appState.settings.morningReviewTime,
                    displayedComponents: .hourAndMinute
                )
            }

            Toggle(isOn: $appState.settings.newNotificationScan) {
                Label("Scan New Notifications", systemImage: "bell.badge.fill")
            }

            Toggle(isOn: $appState.settings.autoScanOnOpen) {
                Label("Scan on App Open", systemImage: "arrow.clockwise")
            }
        }
    }

    // MARK: - Preferences

    private var preferencesSection: some View {
        Section("Preferences") {
            Toggle(isOn: $appState.settings.hapticFeedback) {
                Label("Haptic Feedback", systemImage: "hand.tap.fill")
            }

            Toggle(isOn: $appState.settings.showAgentTrace) {
                Label("Show Agent Trace", systemImage: "brain.head.profile")
            }
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section("About") {
            HStack {
                Text("Version")
                Spacer()
                Text("1.0.0")
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("Model")
                Spacer()
                Text("On-Device 3B")
                    .foregroundStyle(.secondary)
            }

            Label("Privacy Policy", systemImage: "hand.raised.fill")
                .foregroundStyle(.blue)
        }
    }
}

// MARK: - Service Row

struct ServiceRow: View {
    let service: ServiceType
    let isConnected: Bool
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: service.icon)
                .font(.title3)
                .foregroundStyle(service.color)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(service.rawValue)
                    .font(.body)
                Text(service.connectionDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { isConnected },
                set: { onToggle($0) }
            ))
            .labelsHidden()
        }
        .padding(.vertical, 2)
    }
}

#Preview {
    SettingsView()
        .environmentObject(AppState())
}

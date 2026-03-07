import SwiftUI
import AuthenticationServices

struct OAuthConnectSheet: View {
    let service: ServiceType
    let onComplete: (Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isAuthenticating = false
    @State private var authTask: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                Image(systemName: service.icon)
                    .font(.system(size: 56))
                    .foregroundStyle(service.color)

                VStack(spacing: 8) {
                    Text("Connect \(service.rawValue)")
                        .font(.title2.bold())

                    Text(service.connectionDescription)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                VStack(alignment: .leading, spacing: 12) {
                    PermissionRow(icon: "lock.shield.fill", text: "Read-only access")
                    PermissionRow(icon: "iphone", text: "Processed on-device")
                    PermissionRow(icon: "trash.fill", text: "Disconnect anytime")
                }
                .padding()
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 24)

                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Spacer()

                Button {
                    startOAuth()
                } label: {
                    if isAuthenticating {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    } else {
                        Text("Connect \(service.rawValue)")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(service.color)
                .disabled(isAuthenticating)
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        authTask?.cancel()
                        authTask = nil
                        onComplete(false)
                        dismiss()
                    }
                }
            }
        }
    }

    private func startOAuth() {
        isAuthenticating = true

        // In production, this would use ASWebAuthenticationSession
        // For MVP, we simulate the OAuth flow
        authTask = Task {
            do {
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                // Task was cancelled (user tapped Cancel)
                return
            }
            guard !Task.isCancelled else { return }
            isAuthenticating = false
            onComplete(true)
            dismiss()
        }
    }
}

struct PermissionRow: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body)
                .foregroundStyle(.green)
                .frame(width: 24)
            Text(text)
                .font(.subheadline)
        }
    }
}

#Preview {
    OAuthConnectSheet(service: .gmail) { _ in }
}

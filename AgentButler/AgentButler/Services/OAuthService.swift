import Foundation
import AuthenticationServices

/// Handles OAuth authentication flows for Gmail, Outlook, and Plaid.
/// Uses ASWebAuthenticationSession for secure, in-app browser authentication.
@MainActor
final class OAuthService: NSObject, ObservableObject {

    /// Retained to prevent deallocation during auth flow.
    private var activeSession: ASWebAuthenticationSession?

    enum OAuthProvider {
        case google
        case microsoft
        case plaid

        var authorizationURL: String {
            switch self {
            case .google:
                return "https://accounts.google.com/o/oauth2/v2/auth"
            case .microsoft:
                return "https://login.microsoftonline.com/common/oauth2/v2/authorize"
            case .plaid:
                return "" // Plaid uses its own SDK, not direct OAuth
            }
        }

        var tokenURL: String {
            switch self {
            case .google:
                return "https://oauth2.googleapis.com/token"
            case .microsoft:
                return "https://login.microsoftonline.com/common/oauth2/v2/token"
            case .plaid:
                return ""
            }
        }

        var scopes: [String] {
            switch self {
            case .google:
                return ["https://www.googleapis.com/auth/gmail.readonly",
                        "https://www.googleapis.com/auth/gmail.compose"]
            case .microsoft:
                return ["https://graph.microsoft.com/Mail.ReadWrite"]
            case .plaid:
                return []
            }
        }

        var callbackScheme: String {
            return "agentbutler"
        }
    }

    // MARK: - Public

    func authenticate(provider: OAuthProvider) async throws -> String {
        // In production, replace these with your actual OAuth client IDs.
        // These are placeholders that need to be configured in your developer console.
        let clientId = "YOUR_\(provider)_CLIENT_ID"
        let redirectURI = "\(provider.callbackScheme)://oauth/callback"
        let scopes = provider.scopes.joined(separator: " ")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""

        let authURL = "\(provider.authorizationURL)?client_id=\(clientId)&redirect_uri=\(redirectURI)&response_type=code&scope=\(scopes)"

        guard let url = URL(string: authURL) else {
            throw OAuthError.invalidURL
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: provider.callbackScheme
            ) { [weak self] callbackURL, error in
                self?.activeSession = nil
                if let error {
                    continuation.resume(throwing: error)
                } else if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else {
                    continuation.resume(throwing: OAuthError.noCallback)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            // Retain session to prevent deallocation before callback fires
            self.activeSession = session
            session.start()
        }

        // Extract authorization code from callback
        guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value else {
            throw OAuthError.noAuthCode
        }

        // Exchange code for token
        let token = try await exchangeCodeForToken(
            code: code,
            provider: provider,
            redirectURI: redirectURI,
            clientId: clientId
        )

        return token
    }

    // MARK: - Token Exchange

    private func exchangeCodeForToken(
        code: String,
        provider: OAuthProvider,
        redirectURI: String,
        clientId: String
    ) async throws -> String {
        guard let url = URL(string: provider.tokenURL) else {
            throw OAuthError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        // Use URLComponents for proper application/x-www-form-urlencoded encoding
        var bodyComponents = URLComponents()
        bodyComponents.queryItems = [
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "client_id", value: clientId)
        ]
        // Form encoding requires spaces as +, not %20
        request.httpBody = bodyComponents.percentEncodedQuery?
            .replacingOccurrences(of: "%20", with: "+")
            .data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)

        // Check HTTP status before parsing
        if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
            throw OAuthError.tokenParseFailed
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String else {
            throw OAuthError.tokenParseFailed
        }

        // Store access token securely
        switch provider {
        case .google:
            KeychainManager.shared.save(key: KeychainManager.Key.gmailToken, string: accessToken)
        case .microsoft:
            KeychainManager.shared.save(key: KeychainManager.Key.outlookToken, string: accessToken)
        case .plaid:
            KeychainManager.shared.save(key: KeychainManager.Key.plaidAccessToken, string: accessToken)
        }

        // Store refresh token securely
        if let refreshToken = json["refresh_token"] as? String {
            switch provider {
            case .google:
                KeychainManager.shared.save(key: KeychainManager.Key.gmailRefreshToken, string: refreshToken)
            case .microsoft:
                KeychainManager.shared.save(key: KeychainManager.Key.outlookRefreshToken, string: refreshToken)
            case .plaid:
                break
            }
        }

        return accessToken
    }

    // MARK: - Errors

    enum OAuthError: LocalizedError {
        case invalidURL
        case noCallback
        case noAuthCode
        case tokenParseFailed

        var errorDescription: String? {
            switch self {
            case .invalidURL: return "Invalid authentication URL"
            case .noCallback: return "No response from authentication"
            case .noAuthCode: return "No authorization code received"
            case .tokenParseFailed: return "Failed to parse access token"
            }
        }
    }
}

// MARK: - ASWebAuthenticationPresentationContextProviding

extension OAuthService: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              let window = scene.keyWindow else {
            return ASPresentationAnchor()
        }
        return window
    }
}

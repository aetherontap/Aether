import Foundation

/// Stub for Plaid integration. In production, use the official Plaid iOS SDK
/// (https://github.com/nicklawls/plaid-ios-sdk or the official LinkKit).
///
/// To integrate:
/// 1. Add `pod 'Plaid'` or the SPM package to your project
/// 2. Configure your Plaid client_id and secret in the Plaid dashboard
/// 3. Use LinkKit to present the Plaid Link flow
/// 4. Store the access_token in Keychain via KeychainManager
/// 5. Use the access_token to fetch transactions via Plaid API
actor PlaidService {

    struct Transaction: Codable, Sendable {
        let id: String
        let name: String
        let amount: Double
        let date: String
        let category: [String]
        let pending: Bool
    }

    // MARK: - Fetch Transactions

    /// Fetches recent transactions. Requires a valid Plaid access token stored in Keychain.
    func getRecentTransactions(days: Int = 7) async throws -> [Transaction] {
        guard let accessToken = KeychainManager.shared.readString(key: KeychainManager.Key.plaidAccessToken) else {
            throw PlaidError.notConnected
        }

        // In production, call Plaid's /transactions/get endpoint
        // This is a stub that returns empty until Plaid is connected
        _ = accessToken
        return []
    }

    /// Detects upcoming bills from transaction patterns.
    func detectUpcomingBills() async throws -> [Transaction] {
        let transactions = try await getRecentTransactions(days: 90)

        // In production, analyze recurring transactions to predict upcoming bills
        // Look for patterns: same merchant, similar amounts, regular intervals
        _ = transactions
        return []
    }

    // MARK: - Errors

    enum PlaidError: LocalizedError {
        case notConnected
        case tokenExpired
        case apiError(String)

        var errorDescription: String? {
            switch self {
            case .notConnected: return "Plaid is not connected. Go to Settings to connect your bank."
            case .tokenExpired: return "Bank connection expired. Please reconnect in Settings."
            case .apiError(let msg): return "Plaid error: \(msg)"
            }
        }
    }
}

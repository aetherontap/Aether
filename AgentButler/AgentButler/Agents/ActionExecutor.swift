import Foundation
import UIKit
import UserNotifications

/// Executes approved actions by opening deep links, sending data, or dispatching to the appropriate service.
final class ActionExecutor: Sendable {

    func execute(_ action: ProposedAction) async {
        switch action.actionType {
        case .sendEmail:
            await executeEmailAction(action)
        case .openWhatsApp:
            await executeWhatsAppAction(action)
        case .addToCart:
            await executeAmazonAction(action)
        case .payBill:
            await executeBillPayAction(action)
        case .fileExpense:
            await executeExpenseAction(action)
        case .createEvent:
            await executeCalendarAction(action)
        case .saveToFiles:
            await executeSaveAction(action)
        }
    }

    // MARK: - Email

    private func executeEmailAction(_ action: ProposedAction) async {
        let subject = action.metadata["subject"] ?? ""
        let to = action.metadata["to"] ?? ""
        let body = action.preFilledContent ?? ""

        let queryString = Self.encodeQueryParams([
            "to": to, "subject": subject, "body": body
        ])

        let gmailURL = "googlegmail:///co?\(queryString)"
        let mailtoURL = "mailto:\(Self.percentEncode(to))?\(Self.encodeQueryParams(["subject": subject, "body": body]))"

        if await !openURL(gmailURL) {
            await openURL(mailtoURL)
        }
    }

    // MARK: - WhatsApp

    private func executeWhatsAppAction(_ action: ProposedAction) async {
        let text = action.preFilledContent ?? ""
        var params = ["text": text]
        if let phone = action.metadata["phone"], !phone.isEmpty {
            params["phone"] = phone
        }
        let urlString = "whatsapp://send?\(Self.encodeQueryParams(params))"
        await openURL(urlString)
    }

    // MARK: - Amazon

    private func executeAmazonAction(_ action: ProposedAction) async {
        if let product = action.metadata["product"] {
            let query = Self.encodeQueryParams(["k": product])
            let urlString = "com.amazon.mobile.shopping://www.amazon.com/s?\(query)"
            let webFallback = "https://www.amazon.com/s?\(query)"
            if await !openURL(urlString) {
                await openURL(webFallback)
            }
        }
    }

    // MARK: - Bill Pay

    private func executeBillPayAction(_ action: ProposedAction) async {
        // Open the banking app deep link if provided, otherwise open the payee website or bank app
        if let deepLink = action.deepLinkURL, !deepLink.isEmpty {
            await openURL(deepLink)
        } else {
            // Fallback: try to open the system Settings for bank accounts, or Safari with a generic bill pay search
            let payee = action.metadata["payee"] ?? "bill"
            let query = Self.encodeQueryParams(["q": "\(payee) pay bill online"])
            let searchURL = "https://www.google.com/search?\(query)"
            await openURL(searchURL)
        }
    }

    // MARK: - Expense

    private func executeExpenseAction(_ action: ProposedAction) async {
        // Save expense data and notify user
        // In production, this would integrate with expense tracking apps
        let expense: [String: Any] = Dictionary(uniqueKeysWithValues: action.metadata.map { ($0.key, $0.value as Any) })
        await MainActor.run {
            // Copy expense summary to clipboard so the user has confirmation
            let vendor = action.metadata["vendor"] ?? "Unknown"
            let amount = action.metadata["amount"] ?? "0"
            let category = action.metadata["category"] ?? "General"
            UIPasteboard.general.string = "Expense: \(vendor) – $\(amount) [\(category)]"

            NotificationCenter.default.post(
                name: .expenseFiled,
                object: nil,
                userInfo: expense
            )
        }

        // Also send a local notification to confirm filing
        let content = UNMutableNotificationContent()
        content.title = "Expense Filed"
        content.body = "\(action.metadata["vendor"] ?? "Receipt") – $\(action.metadata["amount"] ?? "0") filed as \(action.metadata["category"] ?? "General")"
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Calendar

    private func executeCalendarAction(_ action: ProposedAction) async {
        // In production, use EventKit to create the event
        // For MVP, open Calendar app
        await openURL("calshow://")
    }

    // MARK: - Save to Files

    private func executeSaveAction(_ action: ProposedAction) async {
        // In production, use UIDocumentPickerViewController
        // For MVP, copy content to clipboard
        if let content = action.preFilledContent {
            await MainActor.run {
                UIPasteboard.general.string = content
            }
        }
    }

    // MARK: - URL Encoding

    /// Properly encodes query parameter values, escaping &, =, +, and other reserved characters.
    private static let queryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#")
        return allowed
    }()

    private static func percentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? ""
    }

    private static func encodeQueryParams(_ params: [String: String]) -> String {
        params.map { key, value in
            "\(percentEncode(key))=\(percentEncode(value))"
        }.joined(separator: "&")
    }

    // MARK: - URL Opening

    @discardableResult
    @MainActor
    private func openURL(_ urlString: String) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        if UIApplication.shared.canOpenURL(url) {
            await UIApplication.shared.open(url)
            return true
        }
        return false
    }
}

// MARK: - Notification Names

extension Notification.Name {
    static let expenseFiled = Notification.Name("com.agentbutler.expenseFiled")
}

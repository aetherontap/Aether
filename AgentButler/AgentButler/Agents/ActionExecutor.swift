import Foundation
import UIKit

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
        guard let subject = action.metadata["subject"],
              let to = action.metadata["to"] else { return }

        let body = action.preFilledContent ?? ""
        let encodedSubject = subject.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let encodedBody = body.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let encodedTo = to.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""

        // Try Gmail first, then mailto
        let gmailURL = "googlegmail:///co?to=\(encodedTo)&subject=\(encodedSubject)&body=\(encodedBody)"
        let mailtoURL = "mailto:\(encodedTo)?subject=\(encodedSubject)&body=\(encodedBody)"

        if await !openURL(gmailURL) {
            await openURL(mailtoURL)
        }
    }

    // MARK: - WhatsApp

    private func executeWhatsAppAction(_ action: ProposedAction) async {
        let text = action.preFilledContent ?? ""
        let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let urlString = "whatsapp://send?text=\(encoded)"
        await openURL(urlString)
    }

    // MARK: - Amazon

    private func executeAmazonAction(_ action: ProposedAction) async {
        if let product = action.metadata["product"] {
            let encoded = product.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            let urlString = "com.amazon.mobile.shopping://www.amazon.com/s?k=\(encoded)"
            let webFallback = "https://www.amazon.com/s?k=\(encoded)"
            if await !openURL(urlString) {
                await openURL(webFallback)
            }
        }
    }

    // MARK: - Bill Pay

    private func executeBillPayAction(_ action: ProposedAction) async {
        // Open the banking app or fall back to a web URL
        // In production, this would use Plaid's payment initiation
        if let deepLink = action.deepLinkURL {
            await openURL(deepLink)
        }
    }

    // MARK: - Expense

    private func executeExpenseAction(_ action: ProposedAction) async {
        // Save expense data to local storage / export
        // In production, this would integrate with expense tracking apps
        let expense: [String: Any] = Dictionary(uniqueKeysWithValues: action.metadata.map { ($0.key, $0.value as Any) })
        await MainActor.run {
            NotificationCenter.default.post(
                name: .expenseFiled,
                object: nil,
                userInfo: expense
            )
        }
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

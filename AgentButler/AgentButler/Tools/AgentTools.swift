import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Agent Tool Definitions
// These tools are callable by the Foundation Models agent via tool_use.
// Each tool maps to a real service integration or device capability.

/// Tool registry that maps tool names to their implementations.
enum AgentToolRegistry {

    struct ToolDefinition: Sendable {
        let name: String
        let description: String
        let parameters: [String: String]
        let handler: @Sendable ([String: String]) async -> String
    }

    static let allTools: [ToolDefinition] = [
        sendGmailReply,
        sendOutlookReply,
        openWhatsAppWithPreFilledMessage,
        amazonSearchAndAddToCart,
        plaidGetRecentTransactions,
        proposeBillPay,
        analyzeReceiptPhoto,
        createCalendarEvent,
        fileToNotesOrFiles
    ]

    /// Safely encode a dictionary to JSON, avoiding injection via string interpolation.
    private static func jsonResponse(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"status\":\"error\"}"
        }
        return str
    }

    // MARK: - Email Tools

    static let sendGmailReply = ToolDefinition(
        name: "sendGmailReply",
        description: "Draft and queue a Gmail reply. Opens Gmail app with pre-filled content for user confirmation.",
        parameters: [
            "to": "Recipient email address",
            "subject": "Email subject line",
            "body": "Email body text"
        ],
        handler: { params in
            jsonResponse([
                "status": "ready",
                "action": "sendEmail",
                "to": params["to"] ?? "",
                "subject": params["subject"] ?? "",
                "bodyPreview": String((params["body"] ?? "").prefix(100))
            ])
        }
    )

    static let sendOutlookReply = ToolDefinition(
        name: "sendOutlookReply",
        description: "Draft and queue an Outlook reply. Opens Outlook app with pre-filled content.",
        parameters: [
            "to": "Recipient email address",
            "subject": "Email subject line",
            "body": "Email body text"
        ],
        handler: { params in
            jsonResponse([
                "status": "ready",
                "action": "sendEmail",
                "provider": "outlook",
                "to": params["to"] ?? "",
                "subject": params["subject"] ?? ""
            ])
        }
    )

    // MARK: - WhatsApp

    static let openWhatsAppWithPreFilledMessage = ToolDefinition(
        name: "openWhatsAppWithPreFilledMessage",
        description: "Open WhatsApp with a pre-filled message for a contact.",
        parameters: [
            "contact": "Contact name or phone number",
            "message": "Pre-filled message text"
        ],
        handler: { params in
            jsonResponse([
                "status": "ready",
                "action": "openWhatsApp",
                "contact": params["contact"] ?? "",
                "messagePreview": String((params["message"] ?? "").prefix(100))
            ])
        }
    )

    // MARK: - Amazon

    static let amazonSearchAndAddToCart = ToolDefinition(
        name: "amazonSearchAndAddToCart",
        description: "Search Amazon for a product and prepare an add-to-cart deep link.",
        parameters: [
            "query": "Product search query",
            "maxPrice": "Maximum price filter (optional)"
        ],
        handler: { params in
            let query = params["query"] ?? ""
            let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
            return jsonResponse([
                "status": "ready",
                "action": "addToCart",
                "query": query,
                "deepLink": "com.amazon.mobile.shopping://www.amazon.com/s?k=\(encoded)"
            ])
        }
    )

    // MARK: - Plaid / Banking

    static let plaidGetRecentTransactions = ToolDefinition(
        name: "plaidGetRecentTransactions",
        description: "Fetch recent bank transactions via Plaid (read-only). Returns categorized transactions.",
        parameters: [
            "days": "Number of days to look back (default: 7)",
            "category": "Filter by category (optional)"
        ],
        handler: { params in
            let days = Int(params["days"] ?? "7") ?? 7
            return jsonResponse([
                "status": "ready",
                "action": "getTransactions",
                "days": days,
                "note": "Requires Plaid connection in Settings"
            ])
        }
    )

    static let proposeBillPay = ToolDefinition(
        name: "proposeBillPay",
        description: "Propose a bill payment based on detected upcoming bills.",
        parameters: [
            "payee": "Name of the payee/biller",
            "amount": "Payment amount",
            "dueDate": "Due date (ISO 8601)"
        ],
        handler: { params in
            jsonResponse([
                "status": "ready",
                "action": "payBill",
                "payee": params["payee"] ?? "",
                "amount": params["amount"] ?? "0"
            ])
        }
    )

    // MARK: - Receipt / Vision

    static let analyzeReceiptPhoto = ToolDefinition(
        name: "analyzeReceiptPhoto",
        description: "Analyze a receipt photo using Vision framework. Extracts vendor, amount, date, and items.",
        parameters: [
            "photoIdentifier": "Photos library asset identifier"
        ],
        handler: { _ in
            jsonResponse([
                "status": "ready",
                "action": "analyzeReceipt",
                "note": "Will use Vision OCR + on-device model for categorization"
            ])
        }
    )

    // MARK: - Calendar

    static let createCalendarEvent = ToolDefinition(
        name: "createCalendarEvent",
        description: "Create a calendar event using EventKit.",
        parameters: [
            "title": "Event title",
            "startDate": "Start date/time (ISO 8601)",
            "endDate": "End date/time (ISO 8601)",
            "location": "Location (optional)",
            "notes": "Event notes (optional)"
        ],
        handler: { params in
            jsonResponse([
                "status": "ready",
                "action": "createEvent",
                "title": params["title"] ?? "",
                "startDate": params["startDate"] ?? ""
            ])
        }
    )

    // MARK: - Files

    static let fileToNotesOrFiles = ToolDefinition(
        name: "fileToNotesOrFiles",
        description: "Save content to Notes app or Files app.",
        parameters: [
            "title": "Document title",
            "content": "Content to save",
            "destination": "notes or files"
        ],
        handler: { params in
            jsonResponse([
                "status": "ready",
                "action": "saveToFiles",
                "title": params["title"] ?? "",
                "destination": params["destination"] ?? "files"
            ])
        }
    )
}

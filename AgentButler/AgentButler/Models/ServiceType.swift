import Foundation
import SwiftUI

enum ServiceType: String, Codable, CaseIterable, Identifiable, Sendable {
    case gmail = "Gmail"
    case outlook = "Outlook"
    case whatsApp = "WhatsApp"
    case amazon = "Amazon"
    case bank = "Bank (Plaid)"
    case photos = "Photos"
    case calendar = "Calendar"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .gmail: return "envelope.fill"
        case .outlook: return "envelope.badge.fill"
        case .whatsApp: return "message.fill"
        case .amazon: return "cart.fill"
        case .bank: return "banknote.fill"
        case .photos: return "photo.fill"
        case .calendar: return "calendar"
        }
    }

    var color: Color {
        switch self {
        case .gmail: return .red
        case .outlook: return .blue
        case .whatsApp: return .green
        case .amazon: return .orange
        case .bank: return .purple
        case .photos: return .pink
        case .calendar: return .teal
        }
    }

    var connectionDescription: String {
        switch self {
        case .gmail: return "Connect via Google OAuth to read and draft emails"
        case .outlook: return "Connect via Microsoft OAuth to read and draft emails"
        case .whatsApp: return "Enable deep links to open WhatsApp with pre-filled messages"
        case .amazon: return "Enable deep links to Amazon for reorder suggestions"
        case .bank: return "Connect via Plaid for read-only transaction monitoring"
        case .photos: return "Access Photos library to scan receipts"
        case .calendar: return "Read and create calendar events"
        }
    }

    var requiresOAuth: Bool {
        switch self {
        case .gmail, .outlook, .bank: return true
        case .whatsApp, .amazon, .photos, .calendar: return false
        }
    }
}

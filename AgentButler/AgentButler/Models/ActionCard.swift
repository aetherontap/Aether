import Foundation

struct ActionCard: Identifiable, Codable, Sendable {
    let id: UUID
    let type: CardType
    let title: String
    let summary: String
    let detail: String?
    let sourceService: ServiceType
    let thumbnailSystemImage: String?
    var proposedAction: ProposedAction
    let agentTrace: [AgentStep]
    let createdAt: Date
    var status: CardStatus

    init(
        id: UUID = UUID(),
        type: CardType,
        title: String,
        summary: String,
        detail: String? = nil,
        sourceService: ServiceType,
        thumbnailSystemImage: String? = nil,
        proposedAction: ProposedAction,
        agentTrace: [AgentStep] = [],
        createdAt: Date = Date(),
        status: CardStatus = .pending
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.summary = summary
        self.detail = detail
        self.sourceService = sourceService
        self.thumbnailSystemImage = thumbnailSystemImage
        self.proposedAction = proposedAction
        self.agentTrace = agentTrace
        self.createdAt = createdAt
        self.status = status
    }
}

enum CardType: String, Codable, Sendable {
    case emailReply
    case whatsAppReply
    case amazonReorder
    case billPayment
    case expenseFiling
    case calendarEvent
    case fileOrganize
}

enum CardStatus: String, Codable, Sendable {
    case pending
    case approved
    case rejected
    case edited
}

struct ProposedAction: Codable, Sendable {
    let actionType: ActionType
    var preFilledContent: String?
    let deepLinkURL: String?
    var metadata: [String: String]

    init(
        actionType: ActionType,
        preFilledContent: String? = nil,
        deepLinkURL: String? = nil,
        metadata: [String: String] = [:]
    ) {
        self.actionType = actionType
        self.preFilledContent = preFilledContent
        self.deepLinkURL = deepLinkURL
        self.metadata = metadata
    }
}

enum ActionType: String, Codable, Sendable {
    case sendEmail
    case openWhatsApp
    case addToCart
    case payBill
    case fileExpense
    case createEvent
    case saveToFiles
}

struct AgentStep: Identifiable, Codable, Sendable {
    let id: UUID
    let agentRole: AgentRole
    let action: String
    let result: String
    let timestamp: Date

    init(
        id: UUID = UUID(),
        agentRole: AgentRole,
        action: String,
        result: String,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.agentRole = agentRole
        self.action = action
        self.result = result
        self.timestamp = timestamp
    }
}

enum AgentRole: String, Codable, Sendable {
    case planner = "Planner"
    case researcher = "Researcher"
    case executor = "Executor"
    case reviewer = "Reviewer"

    var icon: String {
        switch self {
        case .planner: return "brain.head.profile"
        case .researcher: return "magnifyingglass"
        case .executor: return "bolt.fill"
        case .reviewer: return "checkmark.shield.fill"
        }
    }
}

// MARK: - Sample Data

extension ActionCard {
    static let sampleCards: [ActionCard] = [
        ActionCard(
            type: .amazonReorder,
            title: "Reorder kitchen roll on Amazon",
            summary: "$12.49 – arrives tomorrow. Last ordered 3 weeks ago, typical reorder cycle is 2-3 weeks.",
            sourceService: .amazon,
            thumbnailSystemImage: "cart.fill",
            proposedAction: ProposedAction(
                actionType: .addToCart,
                deepLinkURL: "com.amazon.mobile.shopping://",
                metadata: ["product": "Kitchen Roll 12-pack", "price": "12.49"]
            ),
            agentTrace: [
                AgentStep(agentRole: .planner, action: "Detected reorder pattern", result: "Kitchen roll purchased every 2-3 weeks"),
                AgentStep(agentRole: .researcher, action: "Checked Amazon order history", result: "Last order: 22 days ago"),
                AgentStep(agentRole: .executor, action: "Prepared reorder deep link", result: "Ready to add to cart"),
                AgentStep(agentRole: .reviewer, action: "Verified price and availability", result: "Price unchanged, Prime delivery available")
            ]
        ),
        ActionCard(
            type: .emailReply,
            title: "Reply to Sarah – meeting reschedule",
            summary: "Sarah asked to move Thursday's sync to Friday 2pm. Your Friday 2pm is free.",
            sourceService: .gmail,
            thumbnailSystemImage: "envelope.fill",
            proposedAction: ProposedAction(
                actionType: .sendEmail,
                preFilledContent: "Hi Sarah,\n\nFriday at 2pm works great for me. See you then!\n\nBest",
                metadata: ["to": "sarah@example.com", "subject": "Re: Thursday sync"]
            ),
            agentTrace: [
                AgentStep(agentRole: .planner, action: "Detected scheduling email", result: "Reschedule request identified"),
                AgentStep(agentRole: .researcher, action: "Checked calendar for Friday 2pm", result: "Slot is available"),
                AgentStep(agentRole: .executor, action: "Drafted reply", result: "Confirmation email ready"),
                AgentStep(agentRole: .reviewer, action: "Verified tone and accuracy", result: "Reply is appropriate")
            ]
        ),
        ActionCard(
            type: .whatsAppReply,
            title: "Reply to Mom – dinner plans",
            summary: "Mom asked about dinner Sunday. Based on your calendar, you're free Sunday evening.",
            sourceService: .whatsApp,
            thumbnailSystemImage: "message.fill",
            proposedAction: ProposedAction(
                actionType: .openWhatsApp,
                preFilledContent: "Sounds great! I'm free Sunday evening. What time works for you?",
                deepLinkURL: "whatsapp://send?text=",
                metadata: ["contact": "Mom"]
            ),
            agentTrace: [
                AgentStep(agentRole: .planner, action: "Detected social message needing reply", result: "Dinner invitation from Mom"),
                AgentStep(agentRole: .researcher, action: "Checked Sunday evening availability", result: "No conflicts found"),
                AgentStep(agentRole: .executor, action: "Composed reply", result: "Friendly confirmation ready")
            ]
        ),
        ActionCard(
            type: .expenseFiling,
            title: "File lunch receipt – $34.50",
            summary: "Receipt photo detected: Blue Bottle Coffee, business lunch. Categorized as Meals & Entertainment.",
            sourceService: .photos,
            thumbnailSystemImage: "doc.text.viewfinder",
            proposedAction: ProposedAction(
                actionType: .fileExpense,
                metadata: ["amount": "34.50", "vendor": "Blue Bottle Coffee", "category": "Meals & Entertainment"]
            ),
            agentTrace: [
                AgentStep(agentRole: .planner, action: "New receipt photo detected", result: "Initiating OCR and categorization"),
                AgentStep(agentRole: .researcher, action: "Extracted receipt data via Vision", result: "$34.50 at Blue Bottle Coffee"),
                AgentStep(agentRole: .executor, action: "Categorized expense", result: "Meals & Entertainment"),
                AgentStep(agentRole: .reviewer, action: "Cross-checked with bank transaction", result: "Matching charge found")
            ]
        ),
        ActionCard(
            type: .billPayment,
            title: "Pay electricity bill – $142.30",
            summary: "Con Edison bill due in 3 days. Amount is within normal range ($130-$160).",
            sourceService: .bank,
            thumbnailSystemImage: "banknote.fill",
            proposedAction: ProposedAction(
                actionType: .payBill,
                metadata: ["payee": "Con Edison", "amount": "142.30", "dueDate": "2026-03-10"]
            ),
            agentTrace: [
                AgentStep(agentRole: .planner, action: "Upcoming bill detected", result: "Electricity bill due soon"),
                AgentStep(agentRole: .researcher, action: "Analyzed billing history", result: "Amount within normal range"),
                AgentStep(agentRole: .executor, action: "Prepared payment", result: "Ready to initiate via bank app"),
                AgentStep(agentRole: .reviewer, action: "Verified sufficient funds", result: "Account balance sufficient")
            ]
        )
    ]
}

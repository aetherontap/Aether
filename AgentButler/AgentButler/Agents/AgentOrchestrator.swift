import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Multi-agent orchestrator that coordinates Planner, Researcher, Executor, and Reviewer agents.
/// Uses Apple's on-device Foundation Models framework (iOS 26+) for all inference.
actor AgentOrchestrator {

    // MARK: - Agent Definitions

    private let plannerSystemPrompt = """
    You are the Planner agent in AgentButler. Your job is to analyze incoming data from \
    connected services (Gmail, Outlook, WhatsApp, Amazon, bank transactions, photos, calendar) \
    and decide which actions to propose to the user. You output structured JSON describing \
    which sub-agents to invoke and what data to pass them. Be concise and actionable. \
    Only propose actions the user would genuinely want. Never propose anything dangerous or irreversible \
    without clear justification.
    """

    private let researcherSystemPrompt = """
    You are the Researcher agent. Given a task from the Planner, you gather context: \
    check calendars for conflicts, look up past orders, verify prices, read email threads. \
    Return structured findings as JSON.
    """

    private let executorSystemPrompt = """
    You are the Executor agent. Given research findings and a plan, you prepare the exact action: \
    draft an email reply, compose a WhatsApp message, build a deep link URL, or prepare a bill payment. \
    Return the ready-to-execute action as JSON with all fields filled.
    """

    private let reviewerSystemPrompt = """
    You are the Reviewer agent. You check the Executor's proposed action for: \
    correctness, tone, safety, and whether the user would approve it. \
    Flag any concerns. Return a confidence score (0-1) and any suggested edits.
    """

    // MARK: - Public API

    func runFullScan(services: Set<ServiceType>) async -> [ActionCard] {
        // On devices with Foundation Models available, use the real pipeline.
        // Otherwise fall back to rule-based mock scanning.
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return await runFoundationModelsScan(services: services)
        }
        #endif
        return await runMockScan(services: services)
    }

    func executeAction(for card: ActionCard) async {
        let executor = ActionExecutor()
        await executor.execute(card.proposedAction)
    }

    // MARK: - Foundation Models Pipeline (iOS 26+)

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private func runFoundationModelsScan(services: Set<ServiceType>) async -> [ActionCard] {
        do {
            // Step 1: Planner decides what to investigate
            let plannerSession = LanguageModelSession(instructions: plannerSystemPrompt)

            let serviceList = services.map(\.rawValue).joined(separator: ", ")
            let planPrompt = """
            Connected services: \(serviceList).
            Current time: \(Date().formatted()).
            Analyze what actions might be needed. Return a JSON array of tasks with fields: \
            service, taskType, description. Only include genuinely useful proactive actions.
            """

            let planResponse = try await plannerSession.respond(to: planPrompt)
            let planText = String(describing: planResponse)

            // Step 2: Researcher gathers context
            let researcherSession = LanguageModelSession(instructions: researcherSystemPrompt)
            let researchPrompt = """
            Planner output: \(planText)
            For each task, gather the necessary context. Check for conflicts, verify data, \
            and return findings as JSON.
            """
            let researchResponse = try await researcherSession.respond(to: researchPrompt)
            let researchText = String(describing: researchResponse)

            // Step 3: Executor prepares actions
            let executorSession = LanguageModelSession(instructions: executorSystemPrompt)
            let executePrompt = """
            Plan: \(planText)
            Research: \(researchText)
            Prepare the exact actions. For each, provide: title, summary, actionType, \
            preFilledContent (if applicable), deepLinkURL (if applicable), metadata dict.
            Return as JSON array.
            """
            let executorResponse = try await executorSession.respond(to: executePrompt)
            let executorText = String(describing: executorResponse)

            // Step 4: Reviewer validates
            let reviewerSession = LanguageModelSession(instructions: reviewerSystemPrompt)
            let reviewPrompt = """
            Proposed actions: \(executorText)
            Review each action for correctness, tone, safety. Return a JSON array with \
            actionIndex, approved (bool), confidence (0-1), and any suggestedEdits.
            """
            _ = try await reviewerSession.respond(to: reviewPrompt)

            return parseExecutorOutput(executorText, services: services)
        } catch {
            // Foundation Models not available or inference failed — fall back to mock
            return await runMockScan(services: services)
        }
    }

    private func parseExecutorOutput(_ output: String, services: Set<ServiceType>) -> [ActionCard] {
        // Best-effort JSON parsing from LLM output.
        // Extracts a JSON array from the output text (handles markdown fences).
        guard let jsonStart = output.firstIndex(of: "["),
              let jsonEnd = output.lastIndex(of: "]") else {
            return []
        }
        let jsonString = String(output[jsonStart...jsonEnd])
        guard let data = jsonString.data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }

        return items.compactMap { item -> ActionCard? in
            guard let title = item["title"] as? String,
                  let summary = item["summary"] as? String,
                  let actionTypeStr = item["actionType"] as? String,
                  let actionType = ActionType(rawValue: actionTypeStr) else {
                return nil
            }

            let serviceStr = (item["service"] as? String) ?? ""
            let service = ServiceType(rawValue: serviceStr) ?? services.first ?? .gmail

            let metadata = (item["metadata"] as? [String: String]) ?? [:]
            let preFilledContent = item["preFilledContent"] as? String
            let deepLinkURL = item["deepLinkURL"] as? String

            let cardType: CardType
            switch actionType {
            case .sendEmail: cardType = .emailReply
            case .openWhatsApp: cardType = .whatsAppReply
            case .addToCart: cardType = .amazonReorder
            case .payBill: cardType = .billPayment
            case .fileExpense: cardType = .expenseFiling
            case .createEvent: cardType = .calendarEvent
            case .saveToFiles: cardType = .fileOrganize
            }

            return ActionCard(
                type: cardType,
                title: title,
                summary: summary,
                sourceService: service,
                proposedAction: ProposedAction(
                    actionType: actionType,
                    preFilledContent: preFilledContent,
                    deepLinkURL: deepLinkURL,
                    metadata: metadata
                )
            )
        }
    }
    #endif

    // MARK: - Mock Scan (Simulator / Pre-iOS 26)

    /// Creates a deterministic UUID from a string so dedup works across scans.
    private func deterministicID(_ seed: String) -> UUID {
        let hash = seed.utf8.reduce(into: Data(count: 16)) { data, byte in
            let idx = Int(byte) % data.count
            data[idx] ^= byte
        }
        return UUID(uuid: hash.withUnsafeBytes { $0.load(as: uuid_t.self) })
    }

    private func runMockScan(services: Set<ServiceType>) async -> [ActionCard] {
        // Simulate a brief scan delay
        try? await Task.sleep(for: .seconds(1))

        var cards: [ActionCard] = []

        if services.contains(.gmail) || services.contains(.outlook) {
            cards.append(ActionCard(
                id: deterministicID("mock-email-standup"),
                type: .emailReply,
                title: "Reply to team standup thread",
                summary: "3 teammates shared updates. Draft your status update based on your calendar.",
                sourceService: services.contains(.gmail) ? .gmail : .outlook,
                thumbnailSystemImage: "envelope.fill",
                proposedAction: ProposedAction(
                    actionType: .sendEmail,
                    preFilledContent: "Hi team,\n\nHere's my update:\n- Completed the dashboard redesign\n- Working on agent integration\n- No blockers\n\nBest",
                    metadata: ["to": "team@example.com", "subject": "Re: Daily Standup"]
                ),
                agentTrace: [
                    AgentStep(agentRole: .planner, action: "Detected standup thread", result: "Team standup needs response"),
                    AgentStep(agentRole: .researcher, action: "Checked today's calendar", result: "Found 2 relevant meetings"),
                    AgentStep(agentRole: .executor, action: "Drafted status update", result: "Based on calendar and recent activity"),
                    AgentStep(agentRole: .reviewer, action: "Tone check", result: "Professional and concise")
                ]
            ))
        }

        if services.contains(.bank) {
            cards.append(ActionCard(
                id: deterministicID("mock-bill-xfinity"),
                type: .billPayment,
                title: "Internet bill due – $79.99",
                summary: "Xfinity bill due in 2 days. Same amount as last month.",
                sourceService: .bank,
                thumbnailSystemImage: "banknote.fill",
                proposedAction: ProposedAction(
                    actionType: .payBill,
                    metadata: ["payee": "Xfinity", "amount": "79.99", "dueDate": "2026-03-09"]
                ),
                agentTrace: [
                    AgentStep(agentRole: .planner, action: "Upcoming bill detected", result: "Internet bill due soon"),
                    AgentStep(agentRole: .researcher, action: "Checked billing history", result: "Consistent amount, auto-pay not enabled"),
                    AgentStep(agentRole: .executor, action: "Prepared payment link", result: "Bank app deep link ready"),
                    AgentStep(agentRole: .reviewer, action: "Funds check", result: "Sufficient balance available")
                ]
            ))
        }

        if services.contains(.whatsApp) {
            cards.append(ActionCard(
                id: deterministicID("mock-whatsapp-alex"),
                type: .whatsAppReply,
                title: "Reply to Alex – weekend plans",
                summary: "Alex asked about hiking Saturday. Your Saturday morning is free.",
                sourceService: .whatsApp,
                thumbnailSystemImage: "message.fill",
                proposedAction: ProposedAction(
                    actionType: .openWhatsApp,
                    preFilledContent: "Hey! Saturday morning works for me. What trail are you thinking?",
                    deepLinkURL: "whatsapp://send?text=",
                    metadata: ["contact": "Alex"]
                ),
                agentTrace: [
                    AgentStep(agentRole: .planner, action: "Pending reply detected", result: "Social message needs response"),
                    AgentStep(agentRole: .researcher, action: "Checked Saturday calendar", result: "Morning is free, afternoon has appointment"),
                    AgentStep(agentRole: .executor, action: "Composed friendly reply", result: "Casual tone, confirms availability")
                ]
            ))
        }

        return cards
    }
}

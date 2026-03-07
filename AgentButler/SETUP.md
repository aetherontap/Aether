# AgentButler — iOS Setup Guide

## Prerequisites

- **Xcode 16+** (for iOS 18.1+ SDK)
- **iPhone 15 Pro or later** (for on-device Foundation Models)
- **iOS 18.1+** on device (Foundation Models framework)
- **Apple Developer Account** (for device testing and entitlements)

## Quick Start (5 minutes)

### 1. Open in Xcode

Since this project uses a flat Swift file structure (not a generated `.xcodeproj`), the
easiest way to get started is to create a new Xcode project and add these files:

```
1. Open Xcode → File → New → Project
2. Choose "App" under iOS
3. Product Name: AgentButler
4. Team: Your development team
5. Organization Identifier: com.agentbutler
6. Interface: SwiftUI
7. Language: Swift
8. Storage: None
9. Uncheck "Include Tests" for now
```

### 2. Add Source Files

```
1. Delete the auto-generated ContentView.swift
2. Drag the entire AgentButler/ folder contents into your Xcode project:
   - App/ (AgentButlerApp.swift, AppState.swift, ContentView.swift)
   - Models/ (ActionCard.swift, ServiceType.swift, AppSettings.swift)
   - Views/ (DashboardView.swift, ActionCardView.swift, EditActionSheet.swift, SettingsView.swift, OAuthConnectSheet.swift)
   - Agents/ (AgentOrchestrator.swift, ActionExecutor.swift)
   - Tools/ (AgentTools.swift, ReceiptAnalyzer.swift, AppIntents.swift)
   - Services/ (KeychainManager.swift, OAuthService.swift, BackgroundTaskManager.swift, CalendarService.swift, NotificationService.swift, PlaidService.swift, PhotosService.swift)
   - Widgets/ (AgentButlerWidgetAttributes.swift, LiveActivityManager.swift)
   - Extensions/ (Date+Helpers.swift)
3. Make sure "Copy items if needed" is checked
4. Select your main app target
```

### 3. Add Widget Extension

```
1. File → New → Target → Widget Extension
2. Name: AgentButlerWidgets
3. Check "Include Live Activity"
4. Replace generated files with:
   - AgentButlerWidgetBundle.swift
   - AgentButlerLiveActivity.swift
5. Add AgentButlerWidgetAttributes.swift to BOTH the app and widget targets
```

### 4. Configure Info.plist

Replace your Info.plist with the provided one, or add these keys:

- `NSSupportsLiveActivities`: YES
- `UIBackgroundModes`: fetch, processing
- `BGTaskSchedulerPermittedIdentifiers`: com.agentbutler.dailyreview, com.agentbutler.agentscan
- `NSPhotoLibraryUsageDescription`: (receipt scanning)
- `NSCalendarsFullAccessUsageDescription`: (calendar events)

### 5. Configure Entitlements

Add to your `.entitlements` file:
- Keychain Sharing: com.agentbutler.app
- Associated Domains (optional): applinks:agentbutler.app

### 6. Build Settings

```
Deployment Target: iOS 18.1
Swift Language Version: Swift 6.0
```

### 7. Run on Device

```
1. Connect your iPhone 15 Pro or later
2. Select your device as the run destination
3. Build and Run (⌘R)
```

## Testing the MVP

### What Works Immediately

The app launches with **5 sample action cards** demonstrating all card types:

1. **Amazon Reorder** — Kitchen roll suggestion with pricing
2. **Email Reply** — Meeting reschedule with calendar check
3. **WhatsApp Reply** — Social message with availability
4. **Expense Filing** — Receipt photo categorization
5. **Bill Payment** — Upcoming electricity bill

You can:
- Tap **Approve** to execute (opens relevant app via deep link)
- Tap **Edit** to modify the proposed content
- Tap **Reject** to dismiss
- Expand **"Team thinking"** to see the agent trace
- **Pull to refresh** to trigger a new agent scan
- Go to **Settings** to toggle service connections

### Testing OAuth (Gmail)

To test real Gmail integration:

1. Go to [Google Cloud Console](https://console.cloud.google.com)
2. Create a project and enable Gmail API
3. Create OAuth 2.0 credentials (iOS app type)
4. Set bundle ID: `com.agentbutler.app`
5. Set redirect URI: `agentbutler://oauth/callback`
6. Replace `YOUR_google_CLIENT_ID` in `OAuthService.swift`
7. Add URL scheme `agentbutler` in Xcode → Info → URL Types

### Testing Siri Shortcuts

After first launch, these Siri phrases become available:
- "Run daily review in AgentButler"
- "Check pending actions in AgentButler"
- "Scan receipts with AgentButler"

### Testing Foundation Models (iOS 26+)

The on-device Foundation Models framework (3B parameter model) requires:
- iPhone 15 Pro or later
- iOS 26 beta or later
- The `FoundationModels` framework import

Until iOS 26 ships, the app uses the mock scan pipeline which returns realistic sample cards.
When running on iOS 26+, the real multi-agent pipeline activates automatically:
Planner → Researcher → Executor → Reviewer

### Testing Live Activities

1. Build and run on device
2. The app starts a Live Activity showing pending action count
3. Check Dynamic Island (iPhone 14 Pro+) and Lock Screen
4. Approve/reject cards to see the count update

## Architecture

```
AgentButlerApp
├── App/
│   ├── AgentButlerApp.swift      — @main entry, background task registration
│   ├── AppState.swift            — Central state management (@MainActor)
│   └── ContentView.swift         — Tab container (Dashboard + Settings)
├── Models/
│   ├── ActionCard.swift          — Card model with agent trace, sample data
│   ├── ServiceType.swift         — Connected service definitions
│   └── AppSettings.swift         — User preference model
├── Views/
│   ├── DashboardView.swift       — Main scrollable card feed
│   ├── ActionCardView.swift      — Individual approval card
│   ├── EditActionSheet.swift     — Sheet for editing proposed actions
│   ├── SettingsView.swift        — Service toggles and preferences
│   └── OAuthConnectSheet.swift   — OAuth connection flow UI
├── Agents/
│   ├── AgentOrchestrator.swift   — Multi-agent pipeline (Planner→Researcher→Executor→Reviewer)
│   └── ActionExecutor.swift      — Executes approved actions via deep links
├── Tools/
│   ├── AgentTools.swift          — Tool registry for Foundation Models tool calling
│   ├── ReceiptAnalyzer.swift     — Vision OCR + receipt parsing
│   └── AppIntents.swift          — Siri Shortcuts integration
├── Services/
│   ├── KeychainManager.swift     — Secure credential storage
│   ├── OAuthService.swift        — OAuth 2.0 flows (Google, Microsoft)
│   ├── BackgroundTaskManager.swift — BGTaskScheduler for proactive scans
│   ├── CalendarService.swift     — EventKit integration
│   ├── NotificationService.swift — UNNotification management
│   ├── PlaidService.swift        — Bank transaction stub (add Plaid SDK)
│   └── PhotosService.swift       — Photos library access
├── Widgets/
│   ├── AgentButlerWidgetAttributes.swift — Live Activity data model
│   └── LiveActivityManager.swift        — Activity lifecycle management
└── Extensions/
    └── Date+Helpers.swift        — Date formatting utilities
```

## Next Steps

After the MVP is running, iterate with:
- "Add Plaid" — Install LinkKit SDK, implement real transaction fetching
- "Improve card UI" — Custom card designs per service type
- "Add Gmail API" — Real email reading and drafting
- "Add WhatsApp Business API" — Read incoming messages (requires Business account)
- "Add receipt ML" — Train a CoreML model for better receipt categorization

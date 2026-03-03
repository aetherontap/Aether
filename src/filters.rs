// witness/src/filters.rs
//
// App-Specific Filters — excludes noisy background processes from the stream.
//
// macOS runs dozens of background apps that surface in the Accessibility tree
// but produce zero value for an LLM agent: WindowServer, SystemUIServer,
// Dock, Spotlight, ControlCenter, etc. Streaming these wastes tokens and
// floods the bus with noise.
//
// Design:
//   - DENY list: always excluded, even if they somehow gain focus.
//   - ALLOW list: optional whitelist mode. When non-empty, ONLY these
//     apps pass through. When empty, everything except the deny list passes.
//   - Matching is case-insensitive substring against the AXTitle of the
//     focused application.
//
// Configuration:
//   - Environment variables override the compiled-in defaults:
//     AETHER_ALLOW="Chrome,Firefox,Code"  (comma-separated, REPLACES built-in)
//     AETHER_ALLOW_EXTRA="MyApp,OtherApp" (comma-separated, APPENDS to active allow list)
//     AETHER_DENY="MyNoisyApp,AnotherOne" (appended to built-in deny list)
//   - AETHER_SENSITIVE=1 enables sensitive mode (omits value/description attrs)
//   - Config file at ~/.config/aether/config.toml (optional, future)

use std::sync::OnceLock;

/// Default deny list — background macOS processes with noisy or empty trees.
const BUILTIN_DENY: &[&str] = &[
    // macOS system processes
    "SystemUIServer",
    "WindowServer",
    "Window Server",
    "System Events",
    "System Preferences", // replaced by System Settings, but old name still appears
    "Dock",
    "Spotlight",
    "ControlCenter",
    "Control Center",
    "NotificationCenter",
    "Notification Center",
    "loginwindow",
    "AirPlayUIAgent",
    "TextInputMenuAgent",
    "CoreServicesUIAgent",
    "universalAccessAuthWarn",
    "UserNotificationCenter",
    "Stacks",
    "talagent",
    "WiFiAgent",
    "pbs",                // pasteboard server
    "com.apple.hiservices-xpcservice",
    "ViewBridgeAuxiliary",
    "ScreenSaverEngine",
];

/// Default allow list — high-value targets for LLM context.
/// When non-empty, only these apps are streamed.
/// When empty (the default), all apps pass except those on the deny list.
///
/// Entries are matched as case-insensitive substrings, so "Chrome"
/// matches "Google Chrome", "Chrome Canary", etc.
const BUILTIN_ALLOW: &[&str] = &[
    // Browsers
    "Chrome",
    "Firefox",
    "Safari",
    "Arc",
    "Brave",
    "Edge",
    // Dev tools
    "Code",         // VS Code, Cursor (both contain "Code")
    "Cursor",
    "Terminal",
    "iTerm",
    "Alacritty",
    "Kitty",
    "Warp",
    "Xcode",
    "IntelliJ",
    "WebStorm",
    "PyCharm",
    "Android Studio",
    // Communication
    "Slack",
    "Discord",
    "Teams",
    "Zoom",
    "Messages",
    "Mail",
    // Productivity
    "Notion",
    "Obsidian",
    "Figma",
    "Linear",
    "Notes",
    "Pages",
    "Numbers",
    "Keynote",
    "Preview",
    "Finder",
    "Calendar",
];

/// Resolved filter configuration — built once from env + defaults.
struct FilterConfig {
    deny: Vec<String>,
    allow: Vec<String>,
}

fn config() -> &'static FilterConfig {
    static CFG: OnceLock<FilterConfig> = OnceLock::new();
    CFG.get_or_init(|| {
        // Start with built-in deny list.
        let mut deny: Vec<String> = BUILTIN_DENY.iter().map(|s| s.to_string()).collect();

        // AETHER_DENY appends to the built-in deny list.
        if let Ok(extra) = std::env::var("AETHER_DENY") {
            for entry in extra.split(',') {
                let trimmed = entry.trim();
                if !trimmed.is_empty() {
                    deny.push(trimmed.to_string());
                }
            }
        }

        // AETHER_ALLOW overrides the built-in allow list entirely.
        // AETHER_ALLOW_EXTRA appends to whichever list is active.
        let mut allow = if let Ok(val) = std::env::var("AETHER_ALLOW") {
            if val.trim().is_empty() || val.trim() == "*" {
                // Empty or "*" means allow all (pass-through mode).
                Vec::new()
            } else {
                val.split(',')
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty())
                    .collect()
            }
        } else {
            BUILTIN_ALLOW.iter().map(|s| s.to_string()).collect()
        };

        // AETHER_ALLOW_EXTRA appends to the resolved allow list (built-in or
        // AETHER_ALLOW). This lets users add custom apps without wiping the
        // default list.
        if let Ok(extra) = std::env::var("AETHER_ALLOW_EXTRA") {
            for entry in extra.split(',') {
                let trimmed = entry.trim();
                if !trimmed.is_empty() {
                    allow.push(trimmed.to_string());
                }
            }
        }

        FilterConfig { deny, allow }
    })
}

/// Read sensitive-mode flag from environment.
/// Returns true if AETHER_SENSITIVE is set to "1", "true", or "yes".
pub fn is_sensitive_from_env() -> bool {
    std::env::var("AETHER_SENSITIVE")
        .map(|v| matches!(v.as_str(), "1" | "true" | "yes"))
        .unwrap_or(false)
}

/// Filter verdict.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    /// App should be witnessed and streamed.
    Allow,
    /// App is noise — skip this frame entirely.
    Deny,
}

/// Determine whether an app should be included in the stream.
///
/// Logic:
///   1. If the app name matches any deny-list entry (case-insensitive) → Deny.
///   2. If the allow list is non-empty and the app name matches none of it → Deny.
///   3. Otherwise → Allow.
#[must_use]
pub fn filter_app(app_name: &str) -> Verdict {
    let cfg = config();
    let name_lower = app_name.to_ascii_lowercase();

    // Check deny list first — these are always blocked.
    for denied in &cfg.deny {
        if name_lower.contains(&denied.to_ascii_lowercase()) {
            return Verdict::Deny;
        }
    }

    // If allow list is populated, the app must match at least one entry.
    if !cfg.allow.is_empty() {
        let matched = cfg.allow
            .iter()
            .any(|allowed| name_lower.contains(&allowed.to_ascii_lowercase()));

        if !matched {
            return Verdict::Deny;
        }
    }

    Verdict::Allow
}

/// Return the currently active allow and deny lists (for doctor/debug output).
pub fn active_lists() -> (&'static [String], &'static [String]) {
    let cfg = config();
    (&cfg.allow, &cfg.deny)
}

#[cfg(test)]
mod tests {
    use super::*;

    // Note: tests use the env-resolved config. To test overrides, set env
    // vars before running. These tests validate the built-in lists.

    #[test]
    fn allows_chrome() {
        assert_eq!(filter_app("Google Chrome"), Verdict::Allow);
    }

    #[test]
    fn allows_vscode() {
        assert_eq!(filter_app("Code"), Verdict::Allow);
        assert_eq!(filter_app("Visual Studio Code"), Verdict::Allow);
    }

    #[test]
    fn allows_cursor() {
        assert_eq!(filter_app("Cursor"), Verdict::Allow);
    }

    #[test]
    fn allows_slack() {
        assert_eq!(filter_app("Slack"), Verdict::Allow);
    }

    #[test]
    fn allows_terminal() {
        assert_eq!(filter_app("Terminal"), Verdict::Allow);
    }

    #[test]
    fn allows_iterm() {
        assert_eq!(filter_app("iTerm2"), Verdict::Allow);
    }

    #[test]
    fn denies_window_server() {
        assert_eq!(filter_app("WindowServer"), Verdict::Deny);
        assert_eq!(filter_app("Window Server"), Verdict::Deny);
    }

    #[test]
    fn denies_system_events() {
        assert_eq!(filter_app("System Events"), Verdict::Deny);
    }

    #[test]
    fn denies_dock() {
        assert_eq!(filter_app("Dock"), Verdict::Deny);
    }

    #[test]
    fn denies_control_center() {
        assert_eq!(filter_app("ControlCenter"), Verdict::Deny);
        assert_eq!(filter_app("Control Center"), Verdict::Deny);
    }

    #[test]
    fn denies_notification_center() {
        assert_eq!(filter_app("NotificationCenter"), Verdict::Deny);
    }

    #[test]
    fn denies_unknown_background_app() {
        // Not on allow list, not on deny list — but allow list is non-empty,
        // so anything not on it is denied.
        assert_eq!(filter_app("SomeRandomDaemon"), Verdict::Deny);
    }

    #[test]
    fn case_insensitive_matching() {
        assert_eq!(filter_app("google chrome"), Verdict::Allow);
        assert_eq!(filter_app("SLACK"), Verdict::Allow);
        assert_eq!(filter_app("windowserver"), Verdict::Deny);
    }

    #[test]
    fn sensitive_mode_env_parsing() {
        // This tests the parsing logic, not actual env (which is read at call time).
        assert!(!is_sensitive_from_env()); // default: not set
    }
}

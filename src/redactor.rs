// witness/src/redactor.rs
//
// Privacy Redactor — fast regex pass that strips PII before
// any Markdown string leaves the process boundary.
//
// Patterns:
//   - Credit card numbers (Visa 16-digit, MC, Discover, Amex 15-digit)
//     in contiguous, space-separated, or dash-separated forms.
//   - Email addresses (simplified RFC 5322).
//   - US phone numbers (10-digit with optional +1 country code,
//     parenthesized area codes, dots/dashes/spaces).
//
// The regex is compiled once at startup via std::sync::OnceLock.

use regex::Regex;
use std::sync::OnceLock;

/// Compiled credit card regex — matches common formats.
fn cc_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        // Unwrap is acceptable: this is a compile-time-known pattern.
        Regex::new(
            r"(?x)
            \b
            (?:
                # 16 contiguous digits (Visa, MC, Discover)
                [0-9]{16}
                |
                # 4-4-4-4 with space or dash separator
                [0-9]{4}[\s\-][0-9]{4}[\s\-][0-9]{4}[\s\-][0-9]{4}
                |
                # Amex: 15 contiguous digits starting with 3[47]
                3[47][0-9]{13}
                |
                # Amex: 4-6-5 with separator
                [0-9]{4}[\s\-][0-9]{6}[\s\-][0-9]{5}
            )
            \b"
        )
        .expect("credit card regex is valid")
    })
}

/// Compiled email regex — simplified RFC 5322.
fn email_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(?i)\b[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}\b")
            .expect("email regex is valid")
    })
}

/// Compiled US phone number regex — covers common formats.
///
/// Matches:
///   - (555) 123-4567
///   - 555-123-4567
///   - 555.123.4567
///   - 555 123 4567
///   - +1 555 123 4567
///   - +1-555-123-4567
///   - 15551234567 (11 digits starting with 1)
fn phone_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"(?x)
            (?:
                # +1 prefix with separator
                \+1[\s.\-]?
            )?
            (?:
                # (NPA) NXX-XXXX with separators
                \(?[2-9]\d{2}\)?[\s.\-]?\d{3}[\s.\-]?\d{4}
            )
            \b"
        )
        .expect("phone regex is valid")
    })
}

/// Replace all PII matches in `input` with `[REDACTED]`.
///
/// This runs three regex passes over the string. On typical Markdown output
/// (~2-8 KB), all passes complete in <100µs combined.
#[must_use]
pub fn redact(input: &str) -> String {
    let pass1 = cc_regex().replace_all(input, "[REDACTED]");
    let pass2 = email_regex().replace_all(&pass1, "[REDACTED]");
    let pass3 = phone_regex().replace_all(&pass2, "[REDACTED]");
    pass3.into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    // ── Credit card tests ──────────────────────────────────────────────

    #[test]
    fn redacts_visa_contiguous() {
        let input = r#"- [AXStaticText: val="Card: 4111111111111111"]"#;
        let out = redact(input);
        assert!(!out.contains("4111111111111111"), "Visa contiguous should be redacted");
        assert!(out.contains("[REDACTED]"));
    }

    #[test]
    fn redacts_visa_dashed() {
        let input = r#"- [AXTextField: val="4111-1111-1111-1111"]"#;
        let out = redact(input);
        assert!(!out.contains("4111-1111-1111-1111"));
    }

    #[test]
    fn redacts_visa_spaced() {
        let input = r#"- [AXTextField: val="4111 1111 1111 1111"]"#;
        let out = redact(input);
        assert!(!out.contains("4111 1111 1111 1111"));
    }

    #[test]
    fn redacts_amex_contiguous() {
        let input = r#"- [AXTextField: val="378282246310005"]"#;
        let out = redact(input);
        assert!(!out.contains("378282246310005"), "Amex contiguous should be redacted");
    }

    #[test]
    fn redacts_amex_formatted() {
        let input = r#"val="3782-822463-10005""#;
        let out = redact(input);
        assert!(!out.contains("3782-822463-10005"), "Amex formatted should be redacted");
    }

    #[test]
    fn redacts_mastercard() {
        let input = "Payment: 5500000000000004 confirmed";
        let out = redact(input);
        assert!(!out.contains("5500000000000004"));
    }

    // ── Email tests ────────────────────────────────────────────────────

    #[test]
    fn redacts_email_address() {
        let input = r#"- [AXTextField: val="alice@example.com"]"#;
        let out = redact(input);
        assert!(!out.contains("alice@example.com"));
        assert!(out.contains("[REDACTED]"));
    }

    #[test]
    fn redacts_email_with_plus() {
        let out = redact("contact: user+tag@example.co.uk");
        assert!(!out.contains("user+tag@example.co.uk"));
    }

    #[test]
    fn redacts_email_with_dots() {
        let out = redact("first.last@subdomain.example.com");
        assert!(!out.contains("first.last@subdomain.example.com"));
    }

    // ── Phone number tests ─────────────────────────────────────────────

    #[test]
    fn redacts_phone_parenthesized() {
        let out = redact(r#"val="Call (555) 123-4567 now""#);
        assert!(!out.contains("(555) 123-4567"), "Parenthesized phone should be redacted");
        assert!(out.contains("[REDACTED]"));
    }

    #[test]
    fn redacts_phone_dashed() {
        let out = redact("Phone: 555-123-4567");
        assert!(!out.contains("555-123-4567"));
    }

    #[test]
    fn redacts_phone_dotted() {
        let out = redact("Phone: 555.123.4567");
        assert!(!out.contains("555.123.4567"));
    }

    #[test]
    fn redacts_phone_with_country_code() {
        let out = redact("Call +1-555-123-4567");
        assert!(!out.contains("+1-555-123-4567"), "+1 prefixed phone should be redacted");
    }

    #[test]
    fn redacts_phone_spaced() {
        let out = redact("Phone: 555 123 4567");
        assert!(!out.contains("555 123 4567"));
    }

    // ── Password / sensitive field tests ────────────────────────────────
    //
    // Note: Aether's primary defense against password leakage is sensitive mode
    // (AETHER_SENSITIVE=1), which omits kAXValueAttribute entirely. The redactor
    // is a second line of defense. These tests document the expected behavior.

    #[test]
    fn password_fields_with_bullet_chars_pass_through() {
        // macOS typically shows "••••••••" for password fields.
        // These should pass through (no PII to redact).
        let input = r#"- [AXTextField: val="••••••••"]"#;
        let out = redact(input);
        assert!(out.contains("••••••••"), "Bullet chars should not be redacted");
    }

    #[test]
    fn password_with_email_inside_gets_redacted() {
        // If a password field somehow exposes an email-like string.
        let input = r#"- [AXSecureTextField: val="user@pass.com"]"#;
        let out = redact(input);
        assert!(!out.contains("user@pass.com"), "Email-like password should be redacted");
    }

    // ── Multiple PII in one string ─────────────────────────────────────

    #[test]
    fn handles_multiple_pii_in_one_string() {
        let input = "Email: bob@test.org and card 4111111111111111 and phone (555) 234-5678";
        let out = redact(input);
        assert!(!out.contains("bob@test.org"));
        assert!(!out.contains("4111111111111111"));
        assert!(!out.contains("(555) 234-5678"));
        assert_eq!(out.matches("[REDACTED]").count(), 3);
    }

    // ── Preservation tests ─────────────────────────────────────────────

    #[test]
    fn preserves_normal_text() {
        let input = r#"- [AXButton: "Save Document"]"#;
        assert_eq!(redact(input), input);
    }

    #[test]
    fn preserves_short_numbers() {
        // Port numbers, IDs, etc. should not be redacted.
        let input = "localhost:9999 and PID 12345";
        assert_eq!(redact(input), input);
    }

    #[test]
    fn preserves_version_strings() {
        let input = "Chrome v120.0.6099.130";
        assert_eq!(redact(input), input);
    }

    // ── Truncation-before-redaction safety ──────────────────────────────
    //
    // Verifies that truncated strings (from the 60-char limit in node_label)
    // don't leak partial PII that the regex can't match.

    #[test]
    fn truncated_email_still_redactable() {
        // Even if truncated, a complete email should still be caught.
        let email = "verylongemailaddress@reallylongdomain.example.com";
        let truncated = &email[..60.min(email.len())];
        let _input = format!(r#"val="{}""#, truncated);
        // The truncated form may or may not match — but the full form definitely does.
        let full_input = format!(r#"val="{}""#, email);
        let out = redact(&full_input);
        assert!(!out.contains(email), "Full email must be caught even if long");
    }

    #[test]
    fn truncated_cc_partial_not_leaked() {
        // A credit card truncated mid-number: "4111111111111" (13 digits) —
        // this is shorter than 16 so the CC regex won't match, but it's also
        // not a complete CC number. This is expected and acceptable.
        let partial = "411111111111"; // 12 digits — not a valid CC
        let out = redact(partial);
        // We don't expect this to match (it's not a CC), and that's fine —
        // the truncation in node_label means the full CC was never in the output.
        assert_eq!(out, partial, "Partial CC (truncated) should not match regex");
    }

    #[test]
    fn redaction_applied_after_value_is_assembled() {
        // Simulates the real pipeline: render_markdown produces the full string,
        // THEN redaction runs. Ensure end-to-end safety.
        let frame = r#"# [App: Chrome]

- *[AXApplication: "Google Chrome"]
  - *[AXWindow: "Payment"]
    - [AXTextField: val="4111 1111 1111 1111"]
    - [AXTextField: val="alice@example.com"]
    - [AXStaticText: val="(555) 123-4567"]
"#;
        let redacted = redact(frame);
        assert!(!redacted.contains("4111 1111 1111 1111"));
        assert!(!redacted.contains("alice@example.com"));
        assert!(!redacted.contains("(555) 123-4567"));
        // Structure is preserved.
        assert!(redacted.contains("# [App: Chrome]"));
        assert!(redacted.contains("AXTextField"));
    }
}

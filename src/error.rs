// witness/src/error.rs
//
// Centralized error types using thiserror.
// Every AXError code from macOS is mapped to a human-readable variant.
//
// All match arms use the actual accessibility-sys constants (e.g.,
// kAXErrorSuccess, kAXErrorAPIDisabled) instead of magic i32 literals.

use thiserror::Error;

/// All errors that can occur in Aether Witness.
#[derive(Error, Debug)]
#[allow(dead_code)]
pub enum AetherError {
    /// The binary has not been granted Accessibility permission.
    /// User must go to System Settings > Privacy & Security > Accessibility.
    #[error(
        "Not trusted: grant Accessibility access in \
         System Settings > Privacy & Security > Accessibility, \
         then restart Aether Witness"
    )]
    NotTrusted,

    /// The AX API returned an error code.
    #[error("AX API error {code}: {message}")]
    Ax { code: i32, message: &'static str },

    /// No focused application could be determined.
    #[error("No focused application (screen locked or transitioning)")]
    NoFocusedApp,

    /// No focused UI element in the current application.
    #[error("No focused UI element in the current application")]
    NoFocusedElement,

    /// WebSocket / server error.
    #[error("Bus error: {0}")]
    Bus(String),

    /// Serialization error.
    #[error("Serialization: {0}")]
    Serde(#[from] serde_json::Error),
}

/// Map a raw `AXError` (i32) to our error type.
/// Returns `Ok(())` on `kAXErrorSuccess`.
///
/// Uses accessibility-sys constants directly — no magic numbers.
#[allow(dead_code)]
#[cfg(target_os = "macos")]
pub fn check_ax(code: i32) -> Result<()> {
    use accessibility_sys::{
        kAXErrorAPIDisabled, kAXErrorActionUnsupported, kAXErrorAttributeUnsupported,
        kAXErrorCannotComplete, kAXErrorFailure, kAXErrorIllegalArgument,
        kAXErrorInvalidUIElement, kAXErrorInvalidUIElementObserver, kAXErrorNoValue,
        kAXErrorNotEnoughPrecision, kAXErrorNotImplemented,
        kAXErrorNotificationAlreadyRegistered, kAXErrorNotificationNotRegistered,
        kAXErrorNotificationUnsupported, kAXErrorParameterizedAttributeUnsupported,
        kAXErrorSuccess,
    };

    match code {
        x if x == kAXErrorSuccess => Ok(()),
        x if x == kAXErrorAPIDisabled => Err(AetherError::NotTrusted),
        x if x == kAXErrorFailure => {
            Err(AetherError::Ax { code, message: "failure" })
        }
        x if x == kAXErrorIllegalArgument => {
            Err(AetherError::Ax { code, message: "illegal argument" })
        }
        x if x == kAXErrorInvalidUIElement => {
            Err(AetherError::Ax { code, message: "invalid UI element" })
        }
        x if x == kAXErrorInvalidUIElementObserver => {
            Err(AetherError::Ax { code, message: "invalid UI element observer" })
        }
        x if x == kAXErrorCannotComplete => {
            Err(AetherError::Ax { code, message: "cannot complete" })
        }
        x if x == kAXErrorAttributeUnsupported => {
            Err(AetherError::Ax { code, message: "attribute unsupported" })
        }
        x if x == kAXErrorActionUnsupported => {
            Err(AetherError::Ax { code, message: "action unsupported" })
        }
        x if x == kAXErrorNotificationUnsupported => {
            Err(AetherError::Ax { code, message: "notification unsupported" })
        }
        x if x == kAXErrorNotImplemented => {
            Err(AetherError::Ax { code, message: "not implemented" })
        }
        x if x == kAXErrorNotificationAlreadyRegistered => {
            Err(AetherError::Ax { code, message: "notification already registered" })
        }
        x if x == kAXErrorNotificationNotRegistered => {
            Err(AetherError::Ax { code, message: "notification not registered" })
        }
        x if x == kAXErrorNoValue => {
            Err(AetherError::Ax { code, message: "no value" })
        }
        x if x == kAXErrorParameterizedAttributeUnsupported => {
            Err(AetherError::Ax { code, message: "parameterized attribute unsupported" })
        }
        x if x == kAXErrorNotEnoughPrecision => {
            Err(AetherError::Ax { code, message: "not enough precision" })
        }
        _ => Err(AetherError::Ax { code, message: "unknown AX error" }),
    }
}

/// Non-macOS stub — always returns an error since AX is unavailable.
#[allow(dead_code)]
#[cfg(not(target_os = "macos"))]
pub fn check_ax(code: i32) -> Result<()> {
    Err(AetherError::Ax {
        code,
        message: "AX API not available on this platform",
    })
}

pub type Result<T> = std::result::Result<T, AetherError>;

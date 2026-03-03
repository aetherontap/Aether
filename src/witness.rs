// witness/src/witness.rs
//
// The Witness: reads the macOS Accessibility Tree from external processes.
//
// Strategy (performance-optimized, <50ms target):
//   1. AXUIElementCreateSystemWide() — get the system-wide element.
//   2. Read kAXFocusedApplicationAttribute — get the frontmost app.
//   3. Read kAXFocusedUIElementAttribute from the app — get the element
//      the user is actually interacting with.
//   4. Walk UP from the focused element (via kAXParentAttribute) to collect
//      the ancestor chain (max 6 levels).
//   5. At each ancestor, collect a bounded window of siblings around the
//      focus-path child (using CFEqual for identity, not role/title heuristic).
//      Sibling attribute reads are batched via AXUIElementCopyMultipleAttributeValues
//      to cut IPC round-trips in half.
//   6. Walk DOWN from the focused element (kAXChildrenAttribute) up to the
//      remaining depth budget.
//
// This gives an LLM a tight context window: the path from root to focus,
// the siblings at each level (for spatial awareness), and the subtree below
// the focused element — all within 6 levels total.
//
// Safety:
//   - Global per-frame budgets (max nodes + max bytes) prevent pathological
//     trees from blowing latency or token size.
//   - Unknown CF types get a capped CFCopyDescription fallback (256 chars).
//   - Sensitive mode omits kAXValueAttribute and kAXDescriptionAttribute
//     to avoid leaking password fields and secrets.
//
// Why NOT accesskit_macos:
//   accesskit_macos is for PROVIDING accessibility from your own app.
//   We are CONSUMING the tree from foreign processes via raw AXUIElement* FFI.

#[cfg(target_os = "macos")]
mod platform {
    use crate::error::{AetherError, Result};
    use accessibility_sys::{
        kAXChildrenAttribute, kAXDescriptionAttribute, kAXErrorSuccess,
        kAXFocusedApplicationAttribute, kAXFocusedUIElementAttribute,
        kAXParentAttribute, kAXRoleAttribute, kAXTitleAttribute,
        kAXValueAttribute, kAXValueTypeAXError,
        AXIsProcessTrustedWithOptions, AXUIElementCopyAttributeValue,
        AXUIElementCopyMultipleAttributeValues, AXUIElementCreateApplication,
        AXUIElementCreateSystemWide, AXUIElementRef,
        AXValueGetType, AXValueGetTypeID,
    };
    use core_foundation::array::CFArray;
    use core_foundation::base::{
        CFCopyDescription, CFEqual, CFGetTypeID, CFRelease, CFRetain, CFTypeRef, TCFType,
    };
    use core_foundation::boolean::CFBooleanGetTypeID;
    use core_foundation::number::CFNumberGetTypeID;
    use core_foundation::string::CFString;
    use core_foundation_sys::attributed_string::CFAttributedStringGetTypeID;
    use core_foundation_sys::base::CFTypeRef as CfSysTypeRef;
    use core_foundation_sys::dictionary::CFDictionaryRef;
    use core_foundation_sys::number::CFBooleanGetValue;
    use core_foundation_sys::string::{CFStringGetTypeID, CFStringRef};
    use std::fmt::Write;
    use std::marker::PhantomData;
    use std::sync::atomic::{AtomicBool, Ordering};

    /// Hard cap on tree traversal depth. Non-negotiable.
    const MAX_DEPTH: usize = 6;

    /// Maximum siblings to include per ancestor level.
    /// Keeps the Markdown compact for LLM context windows.
    const MAX_SIBLINGS_PER_LEVEL: usize = 50;

    /// How many siblings to include on each side of the focus-path child.
    /// The window is ±K around the focus child's index.
    const SIBLING_WINDOW_K: usize = 15;

    /// Maximum nodes to render in a single frame. Prevents pathological trees
    /// from blowing latency or token size.
    const MAX_NODES_PER_FRAME: usize = 600;

    /// Maximum bytes of Markdown output per frame (64 KB).
    const MAX_BYTES_PER_FRAME: usize = 65_536;

    /// Maximum length for an unknown-type CFCopyDescription fallback string.
    const MAX_UNKNOWN_TYPE_LEN: usize = 256;

    /// Global flag: when true, omit kAXValueAttribute and kAXDescriptionAttribute
    /// from all snapshots. Prevents leaking password fields, secrets, etc.
    static SENSITIVE_MODE: AtomicBool = AtomicBool::new(false);

    /// Enable or disable sensitive mode globally.
    pub fn set_sensitive_mode(enabled: bool) {
        SENSITIVE_MODE.store(enabled, Ordering::Relaxed);
    }

    /// Check whether sensitive mode is active.
    fn is_sensitive() -> bool {
        SENSITIVE_MODE.load(Ordering::Relaxed)
    }

    // ── AxRef — RAII wrapper for AXUIElementRef ─────────────────────────

    /// RAII wrapper around `AXUIElementRef`.
    ///
    /// - Construction: `from_owned()` returns `None` on null (hard-safe,
    ///   no debug-only guard).
    /// - `Clone`: calls `CFRetain` (increments reference count).
    /// - `Drop`:  calls `CFRelease` (decrements reference count).
    /// - `PartialEq` / `Eq`: delegates to `CFEqual` for deep identity
    ///   comparison (compares PID + element identity, not just pointer).
    ///
    /// ## Thread safety
    ///
    /// AXUIElementRefs are bound to the thread that created them (they use
    /// Mach ports under the hood). `AxRef` is explicitly `!Send` and `!Sync`
    /// to prevent accidental cross-thread moves. All AX work must happen on
    /// the same blocking thread via `spawn_blocking`.
    struct AxRef {
        raw: AXUIElementRef,
        /// Prevent Send + Sync. AXUIElementRefs are thread-bound (Mach ports).
        _not_send: PhantomData<*mut ()>,
    }

    impl AxRef {
        /// Take ownership of a +1 retained AXUIElementRef.
        ///
        /// Returns `None` if `raw` is null — this is the hard-safe
        /// replacement for the old `debug_assert!` guard.
        ///
        /// # Safety
        /// If `raw` is non-null, it must be a valid AXUIElementRef that the
        /// caller owns (i.e., obtained from a Copy/Create API). AxRef takes
        /// ownership of the existing retain — it does NOT call CFRetain.
        unsafe fn from_owned(raw: AXUIElementRef) -> Option<Self> {
            if raw.is_null() {
                None
            } else {
                Some(Self {
                    raw,
                    _not_send: PhantomData,
                })
            }
        }

        /// Borrow the raw AXUIElementRef for FFI calls.
        #[inline]
        fn as_raw(&self) -> AXUIElementRef {
            self.raw
        }
    }

    impl Clone for AxRef {
        fn clone(&self) -> Self {
            // SAFETY: self.raw is valid and non-null (invariant of AxRef).
            // CFRetain increments the reference count; the clone
            // now co-owns the underlying CF object.
            unsafe { CFRetain(self.raw as CFTypeRef) };
            Self {
                raw: self.raw,
                _not_send: PhantomData,
            }
        }
    }

    impl Drop for AxRef {
        fn drop(&mut self) {
            // SAFETY: self.raw is valid and non-null (invariant of AxRef).
            // We own one retain count, and we're giving it up.
            unsafe { CFRelease(self.raw as CFTypeRef) };
        }
    }

    impl PartialEq for AxRef {
        fn eq(&self, other: &Self) -> bool {
            // SAFETY: both raw pointers are valid (invariant of AxRef).
            // CFEqual compares PID + element identity for AXUIElements,
            // not just pointer address. Returns u8 (0 = false, 1 = true).
            unsafe { CFEqual(self.raw as *const _, other.raw as *const _) != 0 }
        }
    }

    impl Eq for AxRef {}

    impl std::fmt::Debug for AxRef {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            write!(f, "AxRef({:?})", self.raw)
        }
    }

    // ── Type-safe attribute extraction ──────────────────────────────────

    /// Truncate a string to `max` bytes on a char boundary.
    fn safe_truncate(s: &str, max: usize) -> &str {
        if s.len() <= max {
            s
        } else {
            let mut end = max;
            while end > 0 && !s.is_char_boundary(end) {
                end -= 1;
            }
            &s[..end]
        }
    }

    /// Convert a raw CFTypeRef to a Rust String by dispatching on CFGetTypeID.
    ///
    /// Handles: CFString, CFAttributedString, CFNumber, CFBoolean.
    /// Unknown types: CFCopyDescription fallback, capped at MAX_UNKNOWN_TYPE_LEN.
    /// Consumes (releases) the CFTypeRef.
    ///
    /// Returns `None` if the value is null or the resulting string is empty.
    fn cftype_to_string(value: CFTypeRef) -> Option<String> {
        if value.is_null() {
            return None;
        }

        // SAFETY: value is a valid CFTypeRef from the AX API.
        let type_id = unsafe { CFGetTypeID(value as *const _) };
        let cf_string_type = unsafe { CFStringGetTypeID() };
        let cf_number_type = unsafe { CFNumberGetTypeID() };
        let cf_boolean_type = unsafe { CFBooleanGetTypeID() };
        let cf_attributed_string_type = unsafe { CFAttributedStringGetTypeID() };

        if type_id == cf_string_type {
            // Direct CFString → String.
            // SAFETY: type_id confirms this is a CFString. wrap_under_create_rule
            // takes ownership (balances the Copy in the API name).
            let cf_string = unsafe { CFString::wrap_under_create_rule(value as CFStringRef) };
            let s = cf_string.to_string();
            if s.is_empty() { None } else { Some(s) }
        } else if type_id == cf_attributed_string_type {
            // CFAttributedString → extract the plain CFString backing.
            // CFAttributedStringGetString returns an unretained inner CFString.
            let inner_str = unsafe {
                core_foundation_sys::attributed_string::CFAttributedStringGetString(
                    value as core_foundation_sys::attributed_string::CFAttributedStringRef,
                )
            };
            if inner_str.is_null() {
                // No inner string — release the container and bail.
                unsafe { CFRelease(value) };
                None
            } else {
                // SAFETY: Retain the inner CFString BEFORE releasing the
                // container. CFAttributedStringGetString returns a non-owned
                // reference; if we release the container first, the inner
                // string may be freed (use-after-free).
                unsafe { CFRetain(inner_str as CFTypeRef) };
                unsafe { CFRelease(value) };
                // We now own inner_str (+1 retain) → wrap_under_create_rule.
                let cf_str = unsafe { CFString::wrap_under_create_rule(inner_str) };
                let s = cf_str.to_string();
                if s.is_empty() { None } else { Some(s) }
            }
        } else if type_id == cf_number_type {
            // CFNumber → CFCopyDescription for a human-readable string.
            let desc = unsafe { CFCopyDescription(value as *const _) };
            unsafe { CFRelease(value) };
            if desc.is_null() {
                None
            } else {
                let cf_str = unsafe { CFString::wrap_under_create_rule(desc as CFStringRef) };
                let s = cf_str.to_string();
                if s.is_empty() { None } else { Some(s) }
            }
        } else if type_id == cf_boolean_type {
            // CFBoolean → "true" / "false".
            let bool_val = unsafe {
                CFBooleanGetValue(value as core_foundation_sys::number::CFBooleanRef)
            };
            unsafe { CFRelease(value) };
            Some(if bool_val { "true".into() } else { "false".into() })
        } else {
            // Unknown CF type — CFCopyDescription fallback, capped.
            // This boosts compatibility with apps that return unusual types
            // (AXValue, NSURL, etc.) without adding type-specific handling.
            let desc = unsafe { CFCopyDescription(value as *const _) };
            unsafe { CFRelease(value) };
            if desc.is_null() {
                None
            } else {
                let cf_str = unsafe { CFString::wrap_under_create_rule(desc as CFStringRef) };
                let s = cf_str.to_string();
                if s.is_empty() {
                    None
                } else {
                    Some(safe_truncate(&s, MAX_UNKNOWN_TYPE_LEN).to_owned())
                }
            }
        }
    }

    /// Read a single attribute from an AXUIElement and return it as a String.
    fn ax_attr(element: &AxRef, attribute: &str) -> Option<String> {
        let cf_attr = CFString::from(attribute);
        let mut value: CFTypeRef = std::ptr::null_mut();

        // SAFETY: element.as_raw() is a valid AXUIElementRef (AxRef invariant).
        let err = unsafe {
            AXUIElementCopyAttributeValue(
                element.as_raw(),
                cf_attr.as_concrete_TypeRef(),
                &mut value,
            )
        };

        if err != kAXErrorSuccess as i32 || value.is_null() {
            return None;
        }

        cftype_to_string(value)
    }

    /// Batch-read multiple attributes from an AXUIElement in a single IPC call.
    ///
    /// Uses `AXUIElementCopyMultipleAttributeValues` to fetch N attributes
    /// at once instead of N sequential round-trips. Returns values in the same
    /// order as `attributes`. Missing/errored attributes are returned as `None`.
    ///
    /// On fallback (if the batch API errors), returns all `None`.
    fn ax_multi_attr(element: &AxRef, attributes: &[&str]) -> Vec<Option<String>> {
        let n = attributes.len();
        if n == 0 {
            return Vec::new();
        }

        // Build a CFArray of CFString attribute names.
        let cf_attrs: Vec<CFString> = attributes.iter().map(|&a| CFString::from(a)).collect();
        let cf_attr_refs: Vec<CfSysTypeRef> = cf_attrs
            .iter()
            .map(|s| s.as_concrete_TypeRef() as CfSysTypeRef)
            .collect();

        // SAFETY: cf_attr_refs are valid CFStringRefs cast to CFTypeRef.
        let attr_array = unsafe {
            core_foundation_sys::array::CFArrayCreate(
                std::ptr::null(),
                cf_attr_refs.as_ptr() as *const *const std::ffi::c_void,
                n as core_foundation_sys::base::CFIndex,
                &core_foundation_sys::array::kCFTypeArrayCallBacks,
            )
        };

        if attr_array.is_null() {
            return vec![None; n];
        }

        let mut values_array: core_foundation_sys::array::CFArrayRef = std::ptr::null();

        // SAFETY: element.as_raw() is valid, attr_array is valid.
        // options = 0 means "don't stop on error" — return kAXErrorNoValue for
        // missing attributes instead of aborting the whole batch.
        let err = unsafe {
            AXUIElementCopyMultipleAttributeValues(
                element.as_raw(),
                attr_array,
                0, // don't stop on error
                &mut values_array,
            )
        };

        // Release the attribute names array — we're done with it.
        unsafe { CFRelease(attr_array as CFTypeRef) };

        if err != kAXErrorSuccess as i32 || values_array.is_null() {
            return vec![None; n];
        }

        // SAFETY: values_array is a valid +1 retained CFArray.
        let array: CFArray = unsafe { CFArray::wrap_under_create_rule(values_array as _) };
        let result_len = array.len() as usize;

        let mut out = Vec::with_capacity(n);
        for i in 0..n {
            if i >= result_len {
                out.push(None);
                continue;
            }
            // SAFETY: i is in bounds.
            let val = unsafe { *array.get_unchecked(i as isize) } as CFTypeRef;
            if val.is_null() {
                out.push(None);
            } else {
                // Check if the value is a kAXErrorNoValue sentinel (AXValue with
                // type kAXValueTypeAXError). The batch API returns these inline.
                // We detect them by checking if the CFTypeID is not one we expect.
                let type_id = unsafe { CFGetTypeID(val as *const _) };
                let cf_string_type = unsafe { CFStringGetTypeID() };
                let cf_number_type = unsafe { CFNumberGetTypeID() };
                let cf_boolean_type = unsafe { CFBooleanGetTypeID() };
                let cf_attributed_string_type = unsafe { CFAttributedStringGetTypeID() };

                // ── AXValue error sentinel suppression ────────────────
                // The batch API returns inline error sentinels as AXValue
                // objects with type kAXValueTypeAXError. If we let these
                // fall through to CFCopyDescription they produce noisy
                // "AXErrorNoValue" strings that pollute Markdown and cause
                // hash churn. Detect and discard them here.
                let cf_axvalue_type = unsafe { AXValueGetTypeID() };
                if type_id == cf_axvalue_type {
                    let val_type = unsafe {
                        AXValueGetType(val as accessibility_sys::AXValueRef)
                    };
                    if val_type == kAXValueTypeAXError {
                        // Error sentinel — treat as missing.
                        out.push(None);
                        continue;
                    }
                    // Non-error AXValue (CGPoint, CGSize, etc.) — fall
                    // through to the normal CFCopyDescription path below.
                }

                if type_id == cf_string_type
                    || type_id == cf_number_type
                    || type_id == cf_boolean_type
                    || type_id == cf_attributed_string_type
                {
                    // Retain the value before the array releases it, then convert.
                    unsafe { CFRetain(val) };
                    out.push(cftype_to_string(val));
                } else {
                    // Unknown type — still try CFCopyDescription (capped).
                    unsafe { CFRetain(val) };
                    out.push(cftype_to_string(val));
                }
            }
        }

        out
    }

    // ── Children / parent helpers ───────────────────────────────────────

    /// Read the kAXChildrenAttribute of an element.
    /// Returns an empty Vec if no children or on error.
    fn ax_children(element: &AxRef) -> Vec<AxRef> {
        let cf_attr = CFString::from(kAXChildrenAttribute);
        let mut value: CFTypeRef = std::ptr::null_mut();

        // SAFETY: element.as_raw() is valid (AxRef invariant).
        let err = unsafe {
            AXUIElementCopyAttributeValue(
                element.as_raw(),
                cf_attr.as_concrete_TypeRef(),
                &mut value,
            )
        };

        if err != kAXErrorSuccess as i32 || value.is_null() {
            return Vec::new();
        }

        // SAFETY: The AX API guarantees kAXChildren returns a CFArray of
        // AXUIElementRefs. We take ownership via wrap_under_create_rule.
        let array: CFArray = unsafe { CFArray::wrap_under_create_rule(value as _) };
        let len = array.len() as usize;
        let mut out = Vec::with_capacity(len);

        for i in 0..len {
            // SAFETY: Index is in bounds (0..len).
            let child = unsafe { *array.get_unchecked(i as isize) } as AXUIElementRef;
            if !child.is_null() {
                // Retain the child so it outlives the array.
                unsafe { CFRetain(child as CFTypeRef) };
                // SAFETY: child is now +1 retained, valid, non-null → Some.
                if let Some(ax) = unsafe { AxRef::from_owned(child) } {
                    out.push(ax);
                }
            }
        }

        out
    }

    /// Read the kAXParentAttribute of an element.
    fn ax_parent(element: &AxRef) -> Option<AxRef> {
        let cf_attr = CFString::from(kAXParentAttribute);
        let mut value: CFTypeRef = std::ptr::null_mut();

        // SAFETY: element.as_raw() is valid (AxRef invariant).
        let err = unsafe {
            AXUIElementCopyAttributeValue(
                element.as_raw(),
                cf_attr.as_concrete_TypeRef(),
                &mut value,
            )
        };

        if err != kAXErrorSuccess as i32 || value.is_null() {
            None
        } else {
            // SAFETY: value is a +1 retained AXUIElementRef.
            unsafe { AxRef::from_owned(value as AXUIElementRef) }
        }
    }

    // ── Permission check ───────────────────────────────────────────────

    /// Check that this process has Accessibility permission.
    ///
    /// On the first call where permission is missing, uses
    /// `AXIsProcessTrustedWithOptions` with `kAXTrustedCheckOptionPrompt = true`
    /// to trigger the macOS permission dialog. Subsequent calls while untrusted
    /// use the non-prompting `AXIsProcessTrusted` to avoid re-prompting.
    fn ensure_trusted() -> Result<()> {
        static HAS_PROMPTED: AtomicBool = AtomicBool::new(false);

        if !HAS_PROMPTED.load(Ordering::Relaxed) {
            // First untrusted check: prompt the user via the system dialog.
            // Build a CFDictionary with { kAXTrustedCheckOptionPrompt: true }.
            let trusted = unsafe {
                let key = accessibility_sys::kAXTrustedCheckOptionPrompt;
                let val = core_foundation_sys::number::kCFBooleanTrue;
                let keys: [*const std::ffi::c_void; 1] = [key as *const _];
                let vals: [*const std::ffi::c_void; 1] = [val as *const _];
                let opts = core_foundation_sys::dictionary::CFDictionaryCreate(
                    std::ptr::null(),
                    keys.as_ptr(),
                    vals.as_ptr(),
                    1,
                    &core_foundation_sys::dictionary::kCFTypeDictionaryKeyCallBacks,
                    &core_foundation_sys::dictionary::kCFTypeDictionaryValueCallBacks,
                );
                let result = AXIsProcessTrustedWithOptions(opts as CFDictionaryRef);
                if !opts.is_null() {
                    CFRelease(opts as CFTypeRef);
                }
                result
            };

            HAS_PROMPTED.store(true, Ordering::Relaxed);

            if trusted {
                return Ok(());
            } else {
                return Err(AetherError::NotTrusted);
            }
        }

        // Subsequent checks: don't re-prompt.
        let trusted = unsafe { accessibility_sys::AXIsProcessTrusted() };
        if trusted {
            Ok(())
        } else {
            Err(AetherError::NotTrusted)
        }
    }

    /// Public accessor for the trust check (used by the doctor command).
    pub fn check_trusted() -> Result<()> {
        ensure_trusted()
    }

    // ── NSWorkspace fallback for focused app PID ──────────────────────
    //
    // On some macOS versions (notably Ventura 13.x), the system-wide
    // kAXFocusedApplicationAttribute returns -25204 (cannotComplete)
    // even when Accessibility is trusted. NSWorkspace.shared
    // .frontmostApplication.processIdentifier works reliably as a
    // fallback. We call it via minimal ObjC runtime FFI.

    #[link(name = "AppKit", kind = "framework")]
    extern "C" {}

    #[link(name = "objc", kind = "dylib")]
    extern "C" {
        fn objc_getClass(name: *const std::ffi::c_char) -> *mut std::ffi::c_void;
        fn sel_registerName(name: *const std::ffi::c_char) -> *mut std::ffi::c_void;
        fn objc_msgSend(obj: *mut std::ffi::c_void, sel: *mut std::ffi::c_void, ...) -> *mut std::ffi::c_void;
    }

    /// Returns the PID of the frontmost GUI application via NSWorkspace,
    /// or `None` if the call fails.
    fn frontmost_pid_nsworkspace() -> Option<i32> {
        unsafe {
            // [NSWorkspace sharedWorkspace]
            let cls = objc_getClass(b"NSWorkspace\0".as_ptr() as *const _);
            if cls.is_null() { return None; }
            let sel_shared = sel_registerName(b"sharedWorkspace\0".as_ptr() as *const _);
            let workspace = objc_msgSend(cls, sel_shared);
            if workspace.is_null() { return None; }

            // .frontmostApplication
            let sel_front = sel_registerName(b"frontmostApplication\0".as_ptr() as *const _);
            let app = objc_msgSend(workspace, sel_front);
            if app.is_null() { return None; }

            // .processIdentifier (returns pid_t / int32)
            let sel_pid = sel_registerName(b"processIdentifier\0".as_ptr() as *const _);
            // processIdentifier returns pid_t which is i32 on macOS.
            // We transmute objc_msgSend to the correct return-type signature.
            let pid_fn: unsafe extern "C" fn(*mut std::ffi::c_void, *mut std::ffi::c_void) -> i32 =
                std::mem::transmute(objc_msgSend as *const ());
            let pid = pid_fn(app, sel_pid);
            if pid > 0 { Some(pid) } else { None }
        }
    }

    /// Get the focused application's AX element. Tries the system-wide
    /// `kAXFocusedApplicationAttribute` first; falls back to creating
    /// an element from NSWorkspace's frontmost PID.
    fn focused_app_element(sys: &AxRef) -> Option<AxRef> {
        // Primary: system-wide focused app attribute.
        let cf_attr = CFString::from(kAXFocusedApplicationAttribute);
        let mut val: CFTypeRef = std::ptr::null_mut();
        let err = unsafe {
            AXUIElementCopyAttributeValue(
                sys.as_raw(),
                cf_attr.as_concrete_TypeRef(),
                &mut val,
            )
        };
        if err == kAXErrorSuccess as i32 && !val.is_null() {
            if let Some(ax) = unsafe { AxRef::from_owned(val as AXUIElementRef) } {
                return Some(ax);
            }
        }

        // Fallback: NSWorkspace frontmost PID → AXUIElementCreateApplication.
        if let Some(pid) = frontmost_pid_nsworkspace() {
            let app_ref = unsafe { AXUIElementCreateApplication(pid) };
            if !app_ref.is_null() {
                return unsafe { AxRef::from_owned(app_ref) };
            }
        }

        None
    }

    /// Cheap probe: returns just the focused application's name.
    /// Only 2 AX IPC calls (system-wide + focused-app title).
    /// Used by the pre-witness backoff check to avoid a full tree walk
    /// when the circuit breaker is active.
    pub fn focused_app_name() -> Result<String> {
        ensure_trusted()?;

        // SAFETY: No preconditions. Returns a +1 retained ref.
        let sys = unsafe { AxRef::from_owned(AXUIElementCreateSystemWide()) }
            .ok_or(AetherError::NoFocusedApp)?;

        let focused_app = focused_app_element(&sys)
            .ok_or(AetherError::NoFocusedApp)?;

        Ok(ax_attr(&focused_app, kAXTitleAttribute)
            .unwrap_or_else(|| "Unknown App".into()))
    }

    // ── Node types ─────────────────────────────────────────────────────

    /// A lightweight snapshot of one UI element.
    #[derive(Debug, Clone)]
    pub struct UiNode {
        pub role: String,
        pub title: Option<String>,
        pub value: Option<String>,
        pub description: Option<String>,
        pub children: Vec<UiNode>,
        /// True if this node is the focused element or an ancestor of it.
        pub on_focus_path: bool,
    }

    /// Full snapshot: role + title + value + description (for focus-path nodes).
    /// Uses the batch multi-attribute API (1 IPC call for 2-4 attributes).
    /// In sensitive mode, omits value and description.
    fn snapshot_full(el: &AxRef, on_focus_path: bool) -> UiNode {
        if is_sensitive() {
            let attrs = ax_multi_attr(el, &[kAXRoleAttribute, kAXTitleAttribute]);
            UiNode {
                role: attrs.get(0).and_then(|v| v.clone()).unwrap_or_else(|| "AXUnknown".into()),
                title: attrs.get(1).and_then(|v| v.clone()),
                value: None,
                description: None,
                children: Vec::new(),
                on_focus_path,
            }
        } else {
            let attrs = ax_multi_attr(
                el,
                &[
                    kAXRoleAttribute,
                    kAXTitleAttribute,
                    kAXValueAttribute,
                    kAXDescriptionAttribute,
                ],
            );
            UiNode {
                role: attrs.get(0).and_then(|v| v.clone()).unwrap_or_else(|| "AXUnknown".into()),
                title: attrs.get(1).and_then(|v| v.clone()),
                value: attrs.get(2).and_then(|v| v.clone()),
                description: attrs.get(3).and_then(|v| v.clone()),
                children: Vec::new(),
                on_focus_path,
            }
        }
    }

    /// Slim snapshot: role + title only (for sibling context).
    /// Uses the batch multi-attribute API (1 IPC call for 2 attributes).
    fn snapshot_slim(el: &AxRef) -> UiNode {
        let attrs = ax_multi_attr(el, &[kAXRoleAttribute, kAXTitleAttribute]);
        UiNode {
            role: attrs.get(0).and_then(|v| v.clone()).unwrap_or_else(|| "AXUnknown".into()),
            title: attrs.get(1).and_then(|v| v.clone()),
            value: None,
            description: None,
            children: Vec::new(),
            on_focus_path: false,
        }
    }

    /// Recursively walk DOWN from `element`, up to `remaining_depth` levels.
    ///
    /// `ipc_budget` caps the total number of IPC node reads across the entire
    /// walk. Without this, pathological trees (wide Electron apps, Xcode) can
    /// trigger 100K+ IPC calls before the render-time budget kicks in.
    /// Returns `None` when the budget is exhausted.
    fn walk_down(element: &AxRef, remaining_depth: usize, ipc_budget: &mut usize) -> Option<UiNode> {
        if *ipc_budget == 0 {
            return None;
        }
        *ipc_budget -= 1;

        let mut node = snapshot_full(element, false);

        if remaining_depth > 0 {
            let kids = ax_children(element);
            for child in &kids {
                if *ipc_budget == 0 {
                    break;
                }
                if let Some(child_node) = walk_down(child, remaining_depth - 1, ipc_budget) {
                    node.children.push(child_node);
                }
            }
        }

        Some(node)
    }

    // ── Bounded sibling sampling ────────────────────────────────────────

    /// A resolved ancestor level: the ancestor plus its children,
    /// with the focus-path child identified by CFEqual.
    struct AncestorLevel {
        ancestor: AxRef,
        /// Index of the focus-path child within `siblings`, or `None` if
        /// CFEqual didn't match any child (shouldn't happen, but handled).
        focus_child_index: Option<usize>,
        siblings: Vec<AxRef>,
    }

    /// Given an ancestor and the focus-path child, resolve the sibling list
    /// and locate the focus child by CFEqual identity.
    fn resolve_ancestor(ancestor: &AxRef, focus_child: &AxRef) -> AncestorLevel {
        let siblings = ax_children(ancestor);
        let focus_child_index = siblings.iter().position(|sib| sib == focus_child);

        AncestorLevel {
            ancestor: ancestor.clone(),
            focus_child_index,
            siblings,
        }
    }

    /// Render an `AncestorLevel` into a `UiNode`, applying bounded sibling
    /// sampling: at most `MAX_SIBLINGS_PER_LEVEL` siblings, windowed ±K
    /// around the focus child.
    ///
    /// The focus-path child is replaced with the detailed `inner` subtree.
    /// `inner` is moved (not cloned) into position — the single deep allocation
    /// is reused rather than copied at each ancestor level.
    ///
    /// All other siblings get slim snapshots (role + title only, batched).
    fn render_ancestor_level(level: &AncestorLevel, inner: UiNode) -> UiNode {
        let mut ancestor_node = snapshot_full(&level.ancestor, true);
        let total = level.siblings.len();

        // Determine the window of siblings to include.
        let (start, end) = match level.focus_child_index {
            Some(focus_idx) => {
                let half = MAX_SIBLINGS_PER_LEVEL / 2;
                let k = SIBLING_WINDOW_K.min(half);
                let raw_start = focus_idx.saturating_sub(k);
                let raw_end = (focus_idx + k + 1).min(total);

                if raw_end - raw_start > MAX_SIBLINGS_PER_LEVEL {
                    let s = focus_idx.saturating_sub(half);
                    let e = (s + MAX_SIBLINGS_PER_LEVEL).min(total);
                    (s, e)
                } else {
                    (raw_start, raw_end)
                }
            }
            None => (0, total.min(MAX_SIBLINGS_PER_LEVEL)),
        };

        // Elision marker: siblings trimmed above.
        if start > 0 {
            ancestor_node.children.push(UiNode {
                role: format!("…{start} siblings above…"),
                title: None,
                value: None,
                description: None,
                children: Vec::new(),
                on_focus_path: false,
            });
        }

        // Use Option to move `inner` exactly once (at the focus index).
        // After the move, `inner_opt` is None and no further clone occurs.
        let mut inner_opt = Some(inner);

        for i in start..end {
            if level.focus_child_index == Some(i) {
                // Move the inner subtree here. No clone — O(1).
                if let Some(node) = inner_opt.take() {
                    ancestor_node.children.push(node);
                }
            } else {
                ancestor_node.children.push(snapshot_slim(&level.siblings[i]));
            }
        }

        // Elision marker: siblings trimmed below.
        if end < total {
            ancestor_node.children.push(UiNode {
                role: format!("…{} siblings below…", total - end),
                title: None,
                value: None,
                description: None,
                children: Vec::new(),
                on_focus_path: false,
            });
        }

        // Fallback: if CFEqual didn't match any sibling, ensure the inner
        // node is still present (defense-in-depth).
        if let Some(node) = inner_opt {
            ancestor_node.children.push(node);
        }

        ancestor_node
    }

    // ── Public API ─────────────────────────────────────────────────────

    /// Witness the current UI state.
    ///
    /// Returns `(app_name, root_node, focus_resolved)` where root_node is a
    /// trimmed tree containing the ancestor chain of the focused element
    /// (with sibling context at each level) and the focused element's subtree.
    /// `focus_resolved` is `true` when a specific focused UI element was
    /// found; `false` when the witness fell back to a shallow app-root walk.
    ///
    /// Total depth is capped at `MAX_DEPTH` (6).
    ///
    /// # Errors
    /// - `NotTrusted` if Accessibility permission is not granted.
    /// - `NoFocusedApp` if no application is focused.
    /// - `NoFocusedElement` if the app has no focused UI element.
    pub fn witness() -> Result<(String, UiNode, bool)> {
        ensure_trusted()?;

        // 1. System-wide element.
        // SAFETY: No preconditions. Returns a +1 retained ref (never null).
        let sys = unsafe { AxRef::from_owned(AXUIElementCreateSystemWide()) }
            .ok_or(AetherError::NoFocusedApp)?;

        // 2. Focused application (with NSWorkspace fallback for macOS Ventura).
        let focused_app = focused_app_element(&sys)
            .ok_or(AetherError::NoFocusedApp)?;

        let app_name = ax_attr(&focused_app, kAXTitleAttribute)
            .unwrap_or_else(|| "Unknown App".into());

        // 3. Focused UI element within the app.
        let focused_el = {
            let cf_attr = CFString::from(kAXFocusedUIElementAttribute);
            let mut val: CFTypeRef = std::ptr::null_mut();
            let err = unsafe {
                AXUIElementCopyAttributeValue(
                    focused_app.as_raw(),
                    cf_attr.as_concrete_TypeRef(),
                    &mut val,
                )
            };

            if err != kAXErrorSuccess as i32 || val.is_null() {
                // Fallback: no focused element → walk the app root shallowly.
                // Cap root children to MAX_SIBLINGS_PER_LEVEL and enforce
                // an IPC budget to prevent pathological trees (Issue #1/#10).
                let mut root = snapshot_full(&focused_app, true);
                let kids = ax_children(&focused_app);
                let mut ipc_budget = MAX_NODES_PER_FRAME;
                for c in kids.iter().take(MAX_SIBLINGS_PER_LEVEL) {
                    if ipc_budget == 0 { break; }
                    if let Some(child_node) = walk_down(c, 2, &mut ipc_budget) {
                        root.children.push(child_node);
                    }
                }
                return Ok((app_name, root, false));
            }
            match unsafe { AxRef::from_owned(val as AXUIElementRef) } {
                Some(ax) => ax,
                None => {
                    // Null ref came back — treat as no focused element.
                    let mut root = snapshot_full(&focused_app, true);
                    let kids = ax_children(&focused_app);
                    let mut ipc_budget = MAX_NODES_PER_FRAME;
                    for c in kids.iter().take(MAX_SIBLINGS_PER_LEVEL) {
                        if ipc_budget == 0 { break; }
                        if let Some(child_node) = walk_down(c, 2, &mut ipc_budget) {
                            root.children.push(child_node);
                        }
                    }
                    return Ok((app_name, root, false));
                }
            }
        };

        // 4. Walk UP from focused element to collect the focus chain.
        //    Each entry is (ancestor, child_on_path) for CFEqual matching.
        let mut chain: Vec<(AxRef, AxRef)> = Vec::with_capacity(MAX_DEPTH);
        let mut current = focused_el.clone();
        for _ in 0..MAX_DEPTH {
            match ax_parent(&current) {
                Some(parent) => {
                    chain.push((parent.clone(), current.clone()));
                    current = parent;
                }
                None => break,
            }
        }

        // 5. Build the tree from the focused element outward.
        let ancestor_depth = chain.len();
        let focus_depth_budget = MAX_DEPTH.saturating_sub(ancestor_depth + 1);

        let mut ipc_budget = MAX_NODES_PER_FRAME;
        let mut focus_node = walk_down(&focused_el, focus_depth_budget, &mut ipc_budget)
            .unwrap_or_else(|| snapshot_full(&focused_el, true));
        focus_node.on_focus_path = true;

        // 6. Wrap each ancestor around the focus path, adding bounded siblings.
        //    `inner` is moved (not cloned) at each level.
        let mut inner = focus_node;
        for (ancestor, child_on_path) in &chain {
            let level = resolve_ancestor(ancestor, child_on_path);
            inner = render_ancestor_level(&level, inner);
        }

        Ok((app_name, inner, true))
    }

    // ── Markdown renderer ──────────────────────────────────────────────

    /// Frame statistics returned alongside the Markdown string.
    #[derive(Debug, Clone)]
    pub struct FrameStats {
        /// Number of nodes rendered.
        pub node_count: usize,
        /// Byte length of the Markdown output.
        pub byte_count: usize,
        /// True if the frame was truncated due to budget limits.
        pub truncated: bool,
        /// Lightweight quality assessment of this frame.
        pub quality: QualityScore,
    }

    /// Lightweight quality score for a single frame.
    ///
    /// Gives downstream consumers (LLMs, dashboards) a quick signal about
    /// how "trustworthy" the Markdown snapshot is without parsing it.
    #[derive(Debug, Clone)]
    pub struct QualityScore {
        /// Whether the focused element was actually resolved
        /// (vs. falling back to a shallow app-root walk).
        pub focus_resolved: bool,
        /// Fraction of rendered nodes that have a non-empty title (0.0 – 1.0).
        pub title_coverage: f64,
        /// Fraction of rendered nodes that have a non-empty description or
        /// value (0.0 – 1.0). Low values suggest the app exposes poor semantics.
        pub label_coverage: f64,
        /// Total nodes rendered in this frame.
        #[allow(dead_code)]
        pub node_count: usize,
        /// Composite quality signal 0 – 100.
        /// Heuristic: 40 pts focus + 30 pts title_coverage + 20 pts label_coverage
        ///          + 10 pts for node_count >= 3 (minimum useful tree).
        pub score: u8,
    }

    impl QualityScore {
        fn compute(root: &UiNode, focus_resolved: bool) -> Self {
            let mut total = 0usize;
            let mut titled = 0usize;
            let mut labeled = 0usize;
            Self::walk(root, &mut total, &mut titled, &mut labeled);

            let title_coverage = if total > 0 {
                titled as f64 / total as f64
            } else {
                0.0
            };
            let label_coverage = if total > 0 {
                labeled as f64 / total as f64
            } else {
                0.0
            };

            let mut score: f64 = 0.0;
            if focus_resolved {
                score += 40.0;
            }
            score += title_coverage * 30.0;
            score += label_coverage * 20.0;
            if total >= 3 {
                score += 10.0;
            }

            Self {
                focus_resolved,
                title_coverage,
                label_coverage,
                node_count: total,
                score: (score.round() as u8).min(100),
            }
        }

        fn walk(node: &UiNode, total: &mut usize, titled: &mut usize, labeled: &mut usize) {
            // Skip elision markers (e.g. "…14 siblings above…") — they are
            // synthetic placeholders, not real UI elements. Counting them
            // artificially deflates title/label coverage (Issue #11).
            if node.role.starts_with('…') {
                return;
            }
            *total += 1;
            if node.title.is_some() {
                *titled += 1;
            }
            if node.value.is_some() || node.description.is_some() {
                *labeled += 1;
            }
            for child in &node.children {
                Self::walk(child, total, titled, labeled);
            }
        }
    }

    /// Render a `UiNode` tree as LLM-optimized Markdown.
    ///
    /// Enforces global frame budgets:
    ///   - `MAX_NODES_PER_FRAME` (600): stops rendering after this many nodes.
    ///   - `MAX_BYTES_PER_FRAME` (64 KB): stops rendering after this many bytes.
    ///
    /// When either budget is exceeded, appends a `… (truncated)` marker and
    /// stops traversal deterministically.
    ///
    /// Returns the Markdown string and frame statistics.
    ///
    /// Focused-path nodes are marked with `*` for attention guidance:
    /// ```text
    /// # [App: Chrome]
    ///
    /// - [AXWindow: "GitHub"]
    ///   - [AXToolbar]
    ///   - *[AXWebArea]            ← on focus path
    ///     - *[AXTextField: val="search…"]  ← focused element
    ///     - [AXButton: "Submit"]  ← sibling context
    /// ```
    #[must_use]
    pub fn render_markdown(app_name: &str, root: &UiNode, focus_resolved: bool) -> (String, FrameStats) {
        let mut out = String::with_capacity(4096);
        let _ = writeln!(out, "# [App: {app_name}]");
        let _ = writeln!(out);

        let mut budget = RenderBudget {
            nodes_remaining: MAX_NODES_PER_FRAME,
            bytes_remaining: MAX_BYTES_PER_FRAME.saturating_sub(out.len()),
            truncated: false,
        };

        render_node(&mut out, root, 0, &mut budget);

        if budget.truncated {
            let _ = writeln!(out, "\n… (truncated: frame budget exceeded)");
        }

        let quality = QualityScore::compute(root, focus_resolved);

        let stats = FrameStats {
            node_count: MAX_NODES_PER_FRAME - budget.nodes_remaining,
            byte_count: out.len(),
            truncated: budget.truncated,
            quality,
        };

        (out, stats)
    }

    /// Mutable budget tracker threaded through the render walk.
    struct RenderBudget {
        nodes_remaining: usize,
        bytes_remaining: usize,
        truncated: bool,
    }

    fn render_node(out: &mut String, node: &UiNode, depth: usize, budget: &mut RenderBudget) {
        if budget.nodes_remaining == 0 || budget.bytes_remaining == 0 {
            budget.truncated = true;
            return;
        }

        let indent = "  ".repeat(depth);
        let focus_marker = if node.on_focus_path { "*" } else { "" };
        let label = node_label(node);

        if !label.is_empty() {
            let line = format!("{indent}- {focus_marker}[{label}]\n");
            if line.len() > budget.bytes_remaining {
                budget.truncated = true;
                return;
            }
            budget.bytes_remaining -= line.len();
            budget.nodes_remaining -= 1;
            out.push_str(&line);
        }

        for child in &node.children {
            render_node(out, child, depth + 1, budget);
            if budget.truncated {
                return;
            }
        }
    }

    fn node_label(node: &UiNode) -> String {
        let mut parts = Vec::with_capacity(4);
        parts.push(node.role.clone());

        if let Some(ref t) = node.title {
            parts.push(format!("\"{}\"", safe_truncate(t, 60)));
        }
        if let Some(ref v) = node.value {
            parts.push(format!("val=\"{}\"", safe_truncate(v, 60)));
        }
        if let Some(ref d) = node.description {
            parts.push(format!("desc=\"{}\"", safe_truncate(d, 60)));
        }

        parts.join(": ")
    }
}

// ── Non-macOS stub ─────────────────────────────────────────────────────

#[cfg(not(target_os = "macos"))]
mod platform {
    use crate::error::{AetherError, Result};

    #[derive(Debug, Clone)]
    pub struct UiNode {
        pub role: String,
        pub title: Option<String>,
        pub value: Option<String>,
        pub description: Option<String>,
        pub children: Vec<UiNode>,
        pub on_focus_path: bool,
    }

    #[derive(Debug, Clone)]
    pub struct QualityScore {
        pub focus_resolved: bool,
        pub title_coverage: f64,
        pub label_coverage: f64,
        pub node_count: usize,
        pub score: u8,
    }

    #[derive(Debug, Clone)]
    pub struct FrameStats {
        pub node_count: usize,
        pub byte_count: usize,
        pub truncated: bool,
        pub quality: QualityScore,
    }

    pub fn set_sensitive_mode(_enabled: bool) {}

    pub fn check_trusted() -> Result<()> {
        Err(AetherError::Ax {
            code: -1,
            message: "Aether Witness requires macOS — the Accessibility API is not available",
        })
    }

    pub fn focused_app_name() -> Result<String> {
        Err(AetherError::Ax {
            code: -1,
            message: "Aether Witness requires macOS — the Accessibility API is not available",
        })
    }

    pub fn witness() -> Result<(String, UiNode, bool)> {
        Err(AetherError::Ax {
            code: -1,
            message: "Aether Witness requires macOS — the Accessibility API is not available",
        })
    }

    #[must_use]
    pub fn render_markdown(app_name: &str, _root: &UiNode, _focus_resolved: bool) -> (String, FrameStats) {
        let md = format!("# [App: {app_name}]\n\n- [Error: platform not supported]\n");
        let len = md.len();
        (
            md,
            FrameStats {
                node_count: 1,
                byte_count: len,
                truncated: false,
                quality: QualityScore {
                    focus_resolved: false,
                    title_coverage: 0.0,
                    label_coverage: 0.0,
                    node_count: 1,
                    score: 0,
                },
            },
        )
    }
}

// Re-export the platform module's public items.
pub use platform::*;

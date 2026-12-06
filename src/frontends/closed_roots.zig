//! The state of the opt-in closed roots (ADR 023 for Kotlin, ADR 028 for
//! Clojure) in one vocabulary, as `semidx_health` reports it: each configured
//! root, and for an open one the reason and, where it is known, the
//! root-relative path behind it. A closed root is one whose lookups the
//! frontend may settle; an open one leaves every lookup that depends on the
//! whole root unresolved.

/// Why a configured closed root is open. The order is the order of
/// precedence when more than one applies.
pub const Reason = enum {
    /// The root directory was missing, unsafe or unreadable at the last sync.
    root_unavailable,
    /// The scan reached its unit budget, so no root's inputs are all known.
    unit_budget,
    /// The scan reported a path it did not ingest where it may hide an input.
    scan_diagnostic,
    /// The exclusion policy kept the scan out of a directory that may hold an
    /// input.
    omitted_directory,
    /// Java source sits inside the Kotlin root.
    java_input,
    /// A unit of the root is pending or stale.
    pending_or_stale_unit,
    /// A unit of the root has an incomplete declaration inventory.
    unclosed_unit,
};

pub const Open = struct {
    reason: Reason,
    /// The byte-least root-relative path the reason applies to, when one is
    /// known.
    path: ?[]const u8 = null,
};

pub const RootState = struct {
    /// The normalized root-relative root, `.` for the whole scan root.
    path: []const u8,
    /// Null when the root is closed.
    open: ?Open = null,
};

/// Every configured closed root of one index. An empty Kotlin list and a null
/// Clojure root mean the option is off.
pub const Report = struct {
    kotlin: []const RootState = &.{},
    clojure: ?RootState = null,
};

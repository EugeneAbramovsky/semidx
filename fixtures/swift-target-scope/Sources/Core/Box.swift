public struct Box {
    public init() {}

    /// Positive: `pick` is declared once, in an extension in a subdirectory.
    public func run() -> Int {
        return pick()
    }

    /// Positive: `describe` is declared in a module-qualified extension.
    public func label() -> String {
        return describe()
    }

    /// Negative: the only `secret` member is private to another file, so
    /// lookup passes it by and calls the global function.
    public func peek() -> Int {
        return secret()
    }
}

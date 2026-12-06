extension Box {
    /// Positive: a caller in an extension; `run` is declared in the type body.
    public func total() -> Int {
        return run()
    }
}

public struct Shelf {
    public init() {}

    /// Negative: another file's extension declares two members named `put`.
    public func fill() -> Int {
        return put()
    }
}

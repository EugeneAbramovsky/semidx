import Core

extension Box {
    /// Negative: `Box` is declared in another target, so this extension's
    /// calls have no type of that name in their scope.
    public func pick() -> String {
        return relabel()
    }

    func relabel() -> String {
        return "tool-ext"
    }
}

print(Box().run(), Box().label(), Box().total(), Box().peek(), Shelf().fill(), Box().pick() as String)

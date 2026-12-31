// Edits a Swift Array whose element type is known only as metadata. The standard library does the
// growing, the copy-on-write and the reference counting, none of which is safe to redo by hand.
// `arrayField` points at an `[Element]` field; `value` is borrowed and copied into the array.

/// Removes every element.
@_cdecl("PLSwiftArrayRemoveAll")
public func PLSwiftArrayRemoveAll(_ arrayField: UnsafeMutableRawPointer,
                                  _ elementType: UnsafeRawPointer) {
    func clear<Element>(_: Element.Type) {
        arrayField.assumingMemoryBound(to: [Element].self).pointee.removeAll()
    }
    _openExistential(unsafeBitCast(elementType, to: Any.Type.self), do: clear)
}

/// Inserts `value` at `index`, clamped to the array's bounds.
@_cdecl("PLSwiftArrayInsertValue")
public func PLSwiftArrayInsertValue(_ arrayField: UnsafeMutableRawPointer,
                                    _ value: UnsafeRawPointer,
                                    _ index: Int,
                                    _ elementType: UnsafeRawPointer) {
    func insert<Element>(_: Element.Type) {
        let field = arrayField.assumingMemoryBound(to: [Element].self)
        field.pointee.insert(value.assumingMemoryBound(to: Element.self).pointee,
                             at: min(max(index, 0), field.pointee.count))
    }
    _openExistential(unsafeBitCast(elementType, to: Any.Type.self), do: insert)
}

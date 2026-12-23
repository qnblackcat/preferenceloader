// Stores a value into a Swift Dictionary whose key and value types are known only as metadata.
//
// Settings' root list keeps two lookup tables beside its section array -- identifier to section
// and identifier to row -- and its search hides every result whose row is missing from the second
// one. The injected rows have to be entered there too. The element types are internal to
// SettingsApp, so they cannot be named here, and inserting by hand would mean owning the hashing
// and the storage layout. Opening the metadata as generic parameters lets the standard library do
// the insertion with the types' own Hashable conformance, copy-on-write included.

/// Sets `dictionary[key] = value`, where `dictionary` points at a `[Key: Value]` field and
/// `keyType` / `valueType` are the metadata of Key and Value. `key` and `value` are borrowed: both
/// are copied into the dictionary, and the caller keeps ownership of its own values.
///
/// The field is assigned the way Swift assigns it, so the buffer it held before is released and a
/// buffer shared with anyone else is copied first rather than written through.
///
/// Returns false, and changes nothing, when Key is not Hashable: then the metadata is not that of
/// a dictionary key and the field is not what the caller believes it is.
@_cdecl("PLSwiftDictionarySetValue")
public func PLSwiftDictionarySetValue(_ dictionary: UnsafeMutableRawPointer,
                                      _ key: UnsafeRawPointer,
                                      _ value: UnsafeRawPointer,
                                      _ keyType: UnsafeRawPointer,
                                      _ valueType: UnsafeRawPointer) -> Bool {
    let keyMetatype = unsafeBitCast(keyType, to: Any.Type.self)
    let valueMetatype = unsafeBitCast(valueType, to: Any.Type.self)
    guard let hashableKey = keyMetatype as? any Hashable.Type else { return false }

    func store<Key: Hashable>(_: Key.Type) {
        func storeValue<Value>(_: Value.Type) {
            let field = dictionary.assumingMemoryBound(to: [Key: Value].self)
            field.pointee[key.assumingMemoryBound(to: Key.self).pointee] =
                value.assumingMemoryBound(to: Value.self).pointee
        }
        // Implicit opening covers `any Hashable.Type` but not a bare `Any.Type`, which needs the
        // standard library's explicit form.
        _openExistential(valueMetatype, do: storeValue)
    }
    store(hashableKey)
    return true
}

/// The class of the storage object a non-empty `[Key: Value]` keeps, for the given key and value
/// metadata; nil when Key is not Hashable. A native dictionary is one reference to an instance of
/// a class specialised on both element types, so comparing that class with the one in a field
/// tells whether the field holds exactly this dictionary type (PLSwiftDictionaryFieldMatches).
@_cdecl("PLSwiftDictionaryStorageClass")
public func PLSwiftDictionaryStorageClass(_ keyType: UnsafeRawPointer,
                                          _ valueType: UnsafeRawPointer) -> UnsafeRawPointer? {
    let keyMetatype = unsafeBitCast(keyType, to: Any.Type.self)
    let valueMetatype = unsafeBitCast(valueType, to: Any.Type.self)
    guard let hashableKey = keyMetatype as? any Hashable.Type else { return nil }

    var storageClass: AnyClass?
    func build<Key: Hashable>(_: Key.Type) {
        func buildValue<Value>(_: Value.Type) {
            // Any capacity above zero allocates real storage; an empty dictionary would share the
            // untyped empty singleton.
            let dictionary = [Key: Value](minimumCapacity: 1)
            storageClass = type(of: unsafeBitCast(dictionary, to: AnyObject.self))
        }
        _openExistential(valueMetatype, do: buildValue)
    }
    build(hashableKey)
    guard let storageClass else { return nil }
    return unsafeBitCast(storageClass, to: UnsafeRawPointer.self)
}

#if SWIFT_PACKAGE
import LegadoCore
#endif

extension BookLibraryModel {
    func commonGroupIDs(for selection: [Book]) -> Set<Int64> {
        guard let first = selection.first else { return [] }
        let mask = selection.dropFirst().reduce(first.group) { $0 & $1.group }
        return Set(groups.filter { $0.id > 0 && $0.id & mask != 0 }.map(\.id))
    }

    func setBook(_ book: Book, groupIDs: Set<Int64>) async {
        _ = await setGroups(groupIDs, for: [book.id])
    }

    func setGroups(_ groupIDs: Set<Int64>, for ids: Set<String>) async -> Bool {
        let custom = groups.filter { $0.id > 0 }.reduce(Int64(0)) { $0 | $1.id }
        let mask = groupIDs.reduce(Int64(0), |)
        var updated = books
        for index in updated.indices where ids.contains(updated[index].id) {
            updated[index].group = (updated[index].group & ~custom) | mask
        }
        return await persist(updated)
    }

    func setPrivate(_ ids: Set<String>, _ isPrivate: Bool) async -> Bool {
        var updated = books
        for index in updated.indices where ids.contains(updated[index].id) {
            updated[index].isPrivate = isPrivate
        }
        return await persist(updated)
    }
}

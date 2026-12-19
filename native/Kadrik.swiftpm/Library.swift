import Foundation

struct StudioError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Frame: Identifiable, Codable, Equatable {
    var id = UUID()
    let original: UUID
    var edited: UUID?
    var hold = 1
    var image: UUID { edited ?? original }
}

struct Film: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var frames: [Frame] = []
    var position = 0
    var fps = 12
    var modified = Date()
    var current: Frame? { frames.indices.contains(position) ? frames[position] : nil }
    var ticks: Int { frames.reduce(0) { $0 + $1.hold } }
    var files: Set<UUID> { Set(frames.flatMap { [$0.original, $0.image] }) }

    mutating func insert(_ frame: Frame, append: Bool = false) {
        position = append ? frames.count : min(frames.count, position + 1)
        frames.insert(frame, at: position)
    }
    mutating func removeCurrent() {
        guard frames.indices.contains(position) else { return }
        frames.remove(at: position)
        position = min(position, max(0, frames.count - 1))
    }
    func validate() throws {
        guard (1...30).contains(fps), frames.count <= 10000,
              frames.allSatisfy({ (1...120).contains($0.hold) }),
              Set(frames.map(\.id)).count == frames.count,
              frames.isEmpty ? position == 0 : frames.indices.contains(position)
        else { throw StudioError("Неверные данные проекта.") }
    }
}

// Immutable image files. Only a small JSON manifest is replaced at commit.
struct Library {
    let root: URL
    private let fm = FileManager.default
    init(root: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Kadrik-v1", isDirectory: true)) {
        self.root = root
    }
    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func file(_ id: UUID, _ key: UUID) -> URL { folder(id).appendingPathComponent(key.uuidString + ".img") }
    func thumb(_ id: UUID, _ key: UUID) -> URL { folder(id).appendingPathComponent(key.uuidString + ".jpg") }
    func index(_ id: UUID, previous: Bool = false) -> URL {
        folder(id).appendingPathComponent(previous ? "previous.json" : "project.json")
    }
    func read(_ id: UUID, previous: Bool = false) throws -> Film {
        let project = try JSONDecoder().decode(Film.self, from: Data(contentsOf: index(id, previous: previous)))
        try project.validate()
        guard project.id == id else { throw StudioError("Ошибка идентификатора проекта.") }
        return project
    }
    func list() throws -> [Film] {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let names = try fm.contentsOfDirectory(atPath: root.path)
        return names.compactMap { name -> Film? in
            guard let id = UUID(uuidString: name) else { return nil }
            return (try? read(id)) ?? (try? read(id, previous: true))
        }.sorted { $0.modified > $1.modified }
    }
    func freeBytes() -> Int64? {
        guard let attrs = try? fm.attributesOfFileSystem(forPath: root.path) else { return nil }
        return (attrs[.systemFreeSize] as? NSNumber)?.int64Value
    }
    func requireRoom(_ bytes: Int64 = 0) throws {
        if let n = freeBytes(), n < bytes + 32 * 1024 * 1024 {
            throw StudioError("Мало места на iPad. Освободи место в других приложениях. Последнее сохранение не изменено.")
        }
    }
    func save(_ film: Film, image: (key: UUID, data: Data, thumbnail: Data)? = nil) throws {
        try film.validate()
        try fm.createDirectory(at: folder(film.id), withIntermediateDirectories: true)
        try requireRoom(Int64(image?.data.count ?? 0))
        let manifest = try JSONEncoder().encode(film)
        if let image {
            let path = file(film.id, image.key)
            guard !fm.fileExists(atPath: path.path) else { throw StudioError("Этот файл уже существует.") }
            try image.data.write(to: path, options: .atomic)
            try? image.thumbnail.write(to: thumb(film.id, image.key), options: .atomic)
        }
        let url = index(film.id)
        if let old = try? Data(contentsOf: url), (try? read(film.id)) != nil {
            try old.write(to: index(film.id, previous: true), options: .atomic)
        }
        try manifest.write(to: url, options: .atomic)
    }
    func reclaim(_ film: Film, retaining history: [Film]) {
        // Only prune known generated files after both manifests are readable.
        guard let latest = try? read(film.id), latest == film,
              let prior = try? read(film.id, previous: true),
              let names = try? fm.contentsOfDirectory(atPath: folder(film.id).path) else { return }
        var keep = latest.files.union(prior.files)
        for item in history { keep.formUnion(item.files) }
        for name in names where name.hasSuffix(".img") {
            guard let key = UUID(uuidString: String(name.dropLast(4))), !keep.contains(key) else { continue }
            try? fm.removeItem(at: file(film.id, key))
            try? fm.removeItem(at: thumb(film.id, key))
        }
    }

    // One portable file, processed one image at a time. No paths from the archive are used.
    func backup(_ film: Film, to url: URL) throws {
        let meta = try JSONEncoder().encode(film)
        try Data("KADRIK1\n".utf8).write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        func block(_ data: Data) throws {
            var n = UInt64(data.count).bigEndian
            try handle.write(contentsOf: withUnsafeBytes(of: &n) { Data($0) })
            try handle.write(contentsOf: data)
        }
        try block(meta)
        for key in film.files.sorted(by: { $0.uuidString < $1.uuidString }) {
            try Task.checkCancellation()
            try block(Data(contentsOf: file(film.id, key), options: .mappedIfSafe))
            try block((try? Data(contentsOf: thumb(film.id, key))) ?? Data())
        }
        try handle.synchronize()
    }
    func restore(from url: URL) throws -> Film {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let invalid = StudioError("Повреждённый архив или неизвестный формат.")
        guard try input.read(upToCount: 8) == Data("KADRIK1\n".utf8) else { throw invalid }
        func block(_ max: Int) throws -> Data {
            guard let bytes = try input.read(upToCount: 8), bytes.count == 8 else { throw invalid }
            let n = bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            guard n <= max else { throw invalid }
            if n == 0 { return Data() }
            guard let d = try input.read(upToCount: Int(n)), d.count == n else { throw invalid }
            return d
        }
        var film = try JSONDecoder().decode(Film.self, from: block(8_000_000))
        try film.validate()
        film.id = UUID()
        film.name = String(film.name.prefix(60)) + " · копия"
        film.modified = Date()
        let dir = folder(film.id)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            for key in film.files.sorted(by: { $0.uuidString < $1.uuidString }) {
                try Task.checkCancellation()
                let data = try block(128_000_000)
                guard !data.isEmpty else { throw invalid }
                try requireRoom(Int64(data.count))
                try data.write(to: file(film.id, key))
                let preview = try block(2_000_000)
                if !preview.isEmpty { try preview.write(to: thumb(film.id, key)) }
            }
            try save(film)
            return film
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }
}

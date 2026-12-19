import SwiftUI
import PhotosUI
import AVFoundation

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

@MainActor
final class Studio: ObservableObject {
    let library = Library()
    @Published var film = Film(name: "Мой мультфильм")
    @Published var films: [Film] = []
    @Published var picture: CGImage?
    @Published var overlay: CGImage?
    @Published var source: Dot?
    @Published var tool: Tool = .brush
    @Published var brush = Brush()
    @Published var hasSelection = false
    @Published var undoStack: [Film] = []
    @Published var redoStack: [Film] = []
    @Published var busy: String?
    @Published var error: String?
    @Published var saved = false
    @Published var opened = false
    @Published var share: ShareItem?
    @Published var playback: CGImage?
    @Published var playing = false
    @Published var position = 0
    @Published var repeatPlay = true
    @Published var progress = 0.0
    @Published var exporting = false
    @Published var original: CGImage?
    @Published var pending: StrokeRecord?
    @Published private var maskHistory = MaskHistory()
    var canUndo: Bool { maskHistory.canUndo || !undoStack.isEmpty }
    var canRedo: Bool { maskHistory.canRedo || !redoStack.isEmpty }
    private var mask: [UInt8] = []
    private var alignedOffset: Dot?
    private var player: Task<Void,Never>?
    private var encoder: Task<Void,Error>?
    private var loadToken = UUID()
    private var playbackID = UUID()

    func attempt(_ operation: @escaping @MainActor () async throws -> Void) {
        guard busy == nil else { return }
        pause()
        busy = "Подготовка…"
        Task {
            defer { busy = nil; exporting = false; encoder = nil }
            do { try await operation() }
            catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }
    func refresh() {
        do { films = try library.list() }
        catch { self.error = error.localizedDescription }
    }
    func create(_ name: String, examples: Bool = false, practice: Bool = false) {
        attempt { [self] in
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let new = Film(name: title.isEmpty ? "Мой мультфильм" : String(title.prefix(60)))
            try library.save(new)
            try await open(new)
            if examples || practice {
                let samples = practice ? ["rig0","rig1"] : (0..<12).map { String($0) }
                for sample in samples {
                    guard let path = Pictures.example(sample, type: practice ? "png" : "jpg") else { throw Pictures.missing }
                    try await add(Data(contentsOf: path), append: true, display: false)
                }
                film.position = practice ? 0 : 5
                try await displayFrame()
            }
        }
    }
    private func journal(_ id: UUID) -> URL { library.folder(id).appendingPathComponent("stroke.json") }
    func open(_ item: Film) async throws {
        pause()
        film = item
        opened = true
        saved = true
        picture = nil
        pending = nil
        undoStack = []
        redoStack = []
        let draft = (try? Data(contentsOf: journal(item.id))).flatMap { try? JSONDecoder().decode(StrokeRecord.self, from: $0) }
        if let record = draft, let index = film.frames.firstIndex(where: { $0.id == record.frame && $0.image == record.base }) {
            film.position = index
        }
        try await displayFrame()
        if let record = draft, record.frame == film.current?.id, record.base == film.current?.image {
            if let bytes = record.protection, let image = picture, bytes.count == image.width*image.height {
                mask = Array(bytes)
                hasSelection = mask.contains(1)
                overlay = try Pictures.overlay(mask, width: image.width, height: image.height)
            }
            pending = record
        }
    }
    func home() {
        pause()
        loadToken = UUID()
        opened = false
        picture = nil
        resetTools()
        refresh()
    }
    func resetTools() {
        clearMask()
        sample(nil)
        original = nil
    }
    func eraseSelection() {
        guard busy == nil, overlay != nil else { return }
        maskHistory.record(mask)
        redoStack.removeAll()
        mask = []
        overlay = nil
        hasSelection = false
    }
    private func clearMask() {
        maskHistory = MaskHistory()
        overlay = nil
        mask = []
        hasSelection = false
    }
    func sample(_ dot: Dot?) {
        source = dot
        alignedOffset = nil
    }
    func displayFrame() async throws {
        let token = UUID()
        loadToken = token
        resetTools()
        pending = nil
        picture = nil
        guard let frame = film.current else { return }
        let url = library.file(film.id, frame.image)
        let loaded = try await Task.detached(priority: .userInitiated) { try Pictures.image(url) }.value
        if token == loadToken { picture = loaded }
    }
    func go(_ index: Int) {
        guard film.frames.indices.contains(index), busy == nil else { return }
        pause()
        film.position = index
        Task {
            do { try await displayFrame() }
            catch { self.error = error.localizedDescription }
        }
    }
    func compare() {
        if original != nil { original = nil; return }
        guard let f = film.current else { return }
        let url = library.file(film.id, f.original)
        attempt { [self] in
            original = try await Task.detached { try Pictures.image(url) }.value
        }
    }
    private func commit(_ candidate: Film, image: (key: UUID, data: Data, thumbnail: Data)? = nil, history: Bool = true) async throws {
        var next = candidate
        next.modified = Date()
        let snapshot = next, store = library
        saved = false
        busy = "Сохраняю…"
        try await Task.detached(priority: .userInitiated) { try store.save(snapshot, image: image) }.value
        if history {
            maskHistory = MaskHistory()
            undoStack = Array((undoStack + [film]).suffix(16))
            redoStack.removeAll()
        }
        film = next
        saved = true
        pending = nil
        try? FileManager.default.removeItem(at: journal(next.id))
        if history && undoStack.count >= 16 && (image == nil || next.current?.edited != nil) {
            let history = undoStack + redoStack
            await Task.detached { store.reclaim(snapshot, retaining: history) }.value
        }
    }
    func edit(_ change: @escaping (inout Film) -> Void) {
        attempt { [self] in
            var next = film
            change(&next)
            let reload = film.current?.id != next.current?.id || film.current?.image != next.current?.image
            try await commit(next)
            if reload { try await displayFrame() }
        }
    }
    func undo(_ redo: Bool, includeMask: Bool = true) {
        guard busy == nil else { return }
        if includeMask, let image = picture, (redo ? maskHistory.canRedo : maskHistory.canUndo) {
            var history = maskHistory
            guard let restored = history.step(redo: redo, current: mask, size: image.width*image.height) else { return }
            do {
                overlay = try Pictures.overlay(restored, width: image.width, height: image.height)
                original = nil
                mask = restored
                hasSelection = restored.contains(1)
                maskHistory = history
            } catch { self.error = error.localizedDescription }
            return
        }
        guard let next = redo ? redoStack.last : undoStack.last else { return }
        attempt { [self] in
            let before = film
            try await commit(next, history: false)
            if redo { redoStack.removeLast(); undoStack.append(before) }
            else { undoStack.removeLast(); redoStack.append(before) }
            try await displayFrame()
        }
    }
    func add(_ data: Data, append: Bool, display: Bool = true) async throws {
        let key = UUID()
        let preview = try await Task.detached { try Pictures.thumbnail(data) }.value
        var next = film
        next.insert(Frame(original: key), append: append)
        try await commit(next, image: (key, data, preview))
        if display { try await displayFrame() }
    }
    func importPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        attempt { [self] in
            var skipped = 0
            do {
                for (i,item) in items.enumerated() {
                    busy = "Фото \(i+1) из \(items.count)"
                    guard let data = try await item.loadTransferable(type: Data.self) else { skipped += 1; continue }
                    try await add(data, append: false, display: false)
                }
            } catch {
                try? await displayFrame()
                throw error
            }
            try await displayFrame()
            if skipped > 0 { error = "Не удалось открыть фото: \(skipped)" }
        }
    }
    func stroke(_ path: [Dot]) {
        guard let dot = path.first, let image = picture, let frame = film.current,
              !playing, busy == nil, original == nil else { return }
        if tool == .stamp {
            guard let source else { sample(dot); return }
            let shift = alignedOffset ?? Dot(x: source.x-dot.x, y: source.y-dot.y)
            alignedOffset = brush.aligned ? shift : nil
            let record = StrokeRecord(frame: frame.id, base: frame.image, path: path, offset: shift, brush: brush, protection: mask.isEmpty ? nil : Data(mask))
            apply(record)
            return
        }
        let prior = mask.isEmpty ? [UInt8](repeating: 0, count: image.width * image.height) : mask
        let config = brush, mode = tool
        attempt { [self] in
            busy = "Выделяю…"
            let result = try await Task.detached(priority: .userInitiated) { () throws -> ([UInt8],CGImage?,Bool) in
                let pixels = try Pictures.raster(image)
                let m = try pixels.select(mode, path: path, brush: config, prior: prior)
                return (m,try Pictures.overlay(m,width: pixels.w,height: pixels.h),m.contains(1))
            }.value
            guard result.0 != prior else { return }
            maskHistory.record(mask)
            redoStack.removeAll()
            mask = result.0
            overlay = result.1
            hasSelection = result.2
        }
    }
    func discardStroke() {
        try? FileManager.default.removeItem(at: journal(film.id))
        pending = nil
    }
    func apply(_ record: StrokeRecord? = nil) {
        guard let image = picture, let frame = film.current, record != nil || hasSelection else { return }
        let selection = mask.isEmpty ? [UInt8](repeating: 0, count: image.width * image.height) : mask
        let expansion = Int(brush.expansion)
        attempt { [self] in
            try library.requireRoom(16_000_000)
            if let record {
                guard record.base == frame.image, record.frame == frame.id else { return }
                try JSONEncoder().encode(record).write(to: journal(film.id), options: .atomic)
            }
            busy = record == nil ? "Убираю держатель…" : "Штамп…"
            let result = try await Task.detached(priority: .userInitiated) { () throws -> (CGImage, Data, Data) in
                let output: CGImage
                if let record {
                    output = try Pictures.stamp(image, record: record, mask: selection)
                } else {
                    let raster = try Pictures.raster(image)
                    output = try Pictures.cg(raster.filled(mask: selection, expansion: expansion))
                }
                guard let data = UIImage(cgImage: output).pngData() else { throw Pictures.missing }
                return (output, data, try Pictures.thumbnail(data))
            }.value
            let key = UUID()
            var next = film
            let i = next.position
            next.frames[i].edited = key
            try await commit(next, image: (key, result.1, result.2))
            picture = result.0
            if record == nil { clearMask() }
        }
    }
    func pause() {
        playbackID = UUID()
        player?.cancel()
        player = nil
        playback = nil
        playing = false
    }
    func play() {
        if playing { let index = position; pause(); go(index); return }
        guard busy == nil, !film.frames.isEmpty else { return }
        let current = film, store = library
        let ticks = current.frames.indices.flatMap { Array(repeating: $0, count: current.frames[$0].hold) }
        let token = UUID()
        playbackID = token
        playing = true
        position = 0
        player = Task { [weak self] in
            guard let self else { return }
            let start = ProcessInfo.processInfo.systemUptime
            var previous = -1
            while !Task.isCancelled {
                let elapsed = ProcessInfo.processInfo.systemUptime-start
                let tick = Int(elapsed*Double(current.fps))
                if tick >= ticks.count && !self.repeatPlay { self.pause(); self.go(current.frames.count-1); return }
                let index = ticks[tick % ticks.count]
                if previous != index {
                    let url = store.file(current.id,current.frames[index].image)
                    do {
                        let decoded = try await Task.detached(priority: .userInitiated) { try Pictures.image(url,maxSide: 960) }.value
                        guard token == self.playbackID else { return }
                        self.playback = decoded
                        self.position = index
                        previous = index
                    } catch {
                        if token == self.playbackID { self.pause(); self.error = error.localizedDescription }
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: 8_000_000)
            }
        }
    }

    private func temp(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }
    func backup(_ item: Film) {
        attempt { [self] in
            busy = "Собираю архив…"
            let url = try temp("Kadrik.kadrik"), store = library
            try await Task.detached { try store.backup(item, to: url) }.value
            share = ShareItem(url: url)
        }
    }
    func restore(_ url: URL) {
        attempt { [self] in
            let store = library
            let restored = try await Task.detached {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                return try store.restore(from: url)
            }.value
            try await open(restored)
        }
    }
    func still() {
        guard let image = picture else { return }
        attempt { [self] in
            let url = try temp("Kadrik.png")
            try await Task.detached {
                guard let data = UIImage(cgImage: image).pngData() else { throw Pictures.missing }
                try data.write(to: url)
            }.value
            share = ShareItem(url: url)
        }
    }
    func export(height: Int) {
        let item = film, store = library
        attempt { [self] in
            let url = try temp("Kadrik.mp4")
            exporting = true
            progress = 0
            busy = "Создаю MP4…"
            let update: @Sendable (Double) -> Void = { [weak self] value in
                Task { @MainActor in self?.progress = value }
            }
            let job = Task.detached(priority: .userInitiated) {
                try await Movie.export(item, library: store, height: height, url: url, progress: update)
            }
            encoder = job
            try await job.value
            share = ShareItem(url: url)
        }
    }
    func cancelExport() { encoder?.cancel() }
}

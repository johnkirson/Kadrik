import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import AVFoundation

@main
struct KadrikApp: App {
    var body: some Scene {
        WindowGroup {
            StudioRoot()
                .tint(.lime)
                .preferredColorScheme(.dark)
        }
    }
}

extension Color {
    static let lime = Color(red: 0.75, green: 0.98, blue: 0.38)
    static let panel = Color(red: 0.108, green: 0.112, blue: 0.128)
    static let charcoal = Color(red: 0.055, green: 0.061, blue: 0.071)
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

@MainActor
struct StudioRoot: View {
    @StateObject private var studio = Studio()
    @Environment(\.scenePhase) private var phase
    var body: some View {
        ZStack {
            Color.charcoal.ignoresSafeArea()
            Group {
                if studio.opened { Editor(studio: studio) }
                else { Shelf(studio: studio) }
            }
            .disabled(studio.busy != nil)
            if let message = studio.busy {
                VStack(spacing: 12) {
                    if studio.exporting {
                        ProgressView(value: studio.progress).frame(width: 220)
                        Button("Отмена") { studio.cancelExport() }.buttonStyle(.bordered)
                    } else { ProgressView() }
                    Text(message).font(.headline)
                }
                .padding(22).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .onAppear { studio.refresh() }
        .onChange(of: phase) { _, value in if value != .active { studio.pause() } }
        .sheet(item: $studio.share) { item in
            ShareSheet(url: item.url)
                .onDisappear {
                    let dir = item.url.deletingLastPathComponent()
                    if UUID(uuidString: dir.lastPathComponent) != nil { try? FileManager.default.removeItem(at: dir) }
                }
        }
        .alert("Кадрик", isPresented: Binding(get: { studio.error != nil }, set: { if !$0 { studio.error = nil } })) {
            Button("Понятно") { studio.error = nil }
        } message: { Text(studio.error ?? "") }
    }
}

struct Thumbnail: View {
    let url: URL
    @State private var image: UIImage?
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width,height: geo.size.height).clipped()
                } else { Image(systemName: "film").foregroundStyle(.secondary) }
            }
            .task(id: url) {
                let path = url
                let data = await Task.detached { try? Data(contentsOf: path) }.value
                if !Task.isCancelled { image = data.flatMap { UIImage(data: $0) } }
            }
        }
    }
}

@MainActor
struct Shelf: View {
    @ObservedObject var studio: Studio
    @State private var create = false
    @State private var importing = false
    @State private var name = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Label("Кадрик",systemImage: "play.rectangle.fill").font(.largeTitle.bold()).foregroundStyle(Color.lime)
                    Spacer()
                    Button { importing = true } label: { Label("Открыть копию", systemImage: "folder") }
                        .buttonStyle(.bordered).controlSize(.large)
                }
                banner
                Button { studio.create("Убираем держатели",practice:true) } label: { Label("Потренироваться на двух кадрах с держателями",systemImage:"wand.and.stars").frame(minHeight: 44) }.buttonStyle(.bordered)
                HStack {
                    Text("Мои мультфильмы").font(.title2.bold())
                    Spacer()
                    if let space = studio.library.freeBytes() {
                        Text("Свободно " + ByteCountFormatter.string(fromByteCount: space, countStyle: .file))
                            .font(.subheadline).foregroundStyle(space < 500_000_000 ? Color.orange : Color.secondary)
                    }
                }
                if studio.films.isEmpty {
                    Text("Проекты появятся здесь после первого сохранения. Чтобы забрать копию, нажми на три точки рядом с названием.")
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 232), spacing: 18)], spacing: 18) {
                    ForEach(studio.films) { item in card(item) }
                }
            }.padding(28).frame(maxWidth: 1200)
        }
        .alert("Новый мультфильм", isPresented: $create) {
            TextField("Название", text: $name)
            Button("Создать") { studio.create(name) }
            Button("Отмена", role: .cancel) {}
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { studio.restore(url) }
        }
    }
    var banner: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Студия анимации").font(.title.bold())
                Button { name = ""; create = true } label: {
                    Label("Новый проект",systemImage:"plus").font(.headline).frame(minHeight: 34)
                }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                Button { studio.create("Прыжок Бипа",examples:true) } label: {
                    Label("Попробовать на примере",systemImage:"play.fill").frame(minHeight: 44)
                }.buttonStyle(.plain)
            }.padding(24)
            Spacer(minLength: 0)
            if let path = Pictures.example("5", type: "jpg"),
               let image = UIImage(contentsOfFile: path.path) {
                GeometryReader { geo in
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width,height: geo.size.height).clipped()
                }.frame(height: 228)
            }
        }.background(Color.panel).clipShape(RoundedRectangle(cornerRadius: 22))
    }
    func card(_ item: Film) -> some View {
        VStack(spacing: 0) {
            Button { studio.attempt { try await studio.open(item) } } label: {
                Group {
                    if let f = item.current { Thumbnail(url: studio.library.thumb(item.id, f.image)) }
                    else { Color.black.overlay(Image(systemName:"camera").font(.largeTitle)) }
                }.frame(height: 134)
            }.buttonStyle(.plain)
            HStack {
                Button { studio.attempt { try await studio.open(item) } } label: {
                    VStack(alignment:.leading,spacing:4) {
                        Text(item.name).font(.headline).lineLimit(1)
                        Text("\(item.frames.count) кадр. · \(item.fps) FPS").foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.buttonStyle(.plain)
                Menu {
                    Button("Сохранить копию .kadrik") { studio.backup(item) }
                    Button("Открыть предыдущую версию как копию") {
                        studio.attempt {
                            let old = try studio.library.read(item.id, previous: true)
                            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                            defer { try? FileManager.default.removeItem(at: url) }
                            let store = studio.library
                            let recovered = try await Task.detached {
                                try store.backup(old,to:url)
                                return try store.restore(from:url)
                            }.value
                            try await studio.open(recovered)
                        }
                    }
                } label: { Image(systemName:"ellipsis.circle").font(.title2).frame(width:44,height:44) }
            }.padding(12)
        }.background(Color.panel).clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

import SwiftUI
import PhotosUI
import AVFoundation

@MainActor
struct Editor: View {
    @ObservedObject var studio: Studio
    @StateObject private var camera = Camera()
    @State private var live = false
    @State private var front = false
    @State private var showTools = true
    @State private var onion = true
    @State private var opacity = 0.35
    @State private var delay = 0
    @State private var reset = 0
    @State private var photos: [PhotosPickerItem] = []
    @Environment(\.scenePhase) private var phase
    private var film: Film { studio.film }
    private var selected: Int { studio.playing ? studio.position : film.position }
    var body: some View {
        VStack(spacing: 0) {
            header
            if studio.pending != nil {
                HStack {
                    Text("Мазок был прерван.")
                    Button("Повторить") { if let pending = studio.pending { studio.apply(pending) } }
                    Button("Пропустить") { studio.discardStroke() }
                }.buttonStyle(.bordered).padding(6)
            }
            GeometryReader { geo in
                let compact = geo.size.width < 850
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        if !compact && !live && !studio.playing { rail(vertical: true) }
                        stage.frame(maxWidth: .infinity, maxHeight: .infinity)
                        if !studio.playing && (showTools || live) {
                            controls.frame(width: compact ? 190 : 222)
                        }
                    }
                    if compact && !live && !studio.playing { rail(vertical: false) }
                }
            }
            transport
            timeline
        }
        .onChange(of: photos) { _, items in
            if !items.isEmpty { studio.importPhotos(items); photos = [] }
        }
        .onChange(of: phase) { _, value in
            if value != .active { stopCamera() }
        }
        .onDisappear { camera.stop() }
        .task(id: "\(live)-\(front)") {
            if live { await camera.start(front: front) }
        }
    }
    func stopCamera() {
        if live { live = false; camera.stop() }
    }
    func shoot() {
        guard camera.available else { return }
        let orientation = cameraOrientation(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
        studio.attempt {
            try studio.library.requireRoom(8_000_000)
            for i in (0..<delay).reversed() {
                studio.busy = "Снимок через \(i+1)"
                try await Task.sleep(nanoseconds: 1_000_000_000)
                if !live { return }
            }
            studio.busy = "Снимаю…"
            let data = try await camera.capture(orientation: orientation)
            try await studio.add(data, append: true)
        }
    }
    var header: some View {
        HStack(spacing: 8) {
            Button { stopCamera(); studio.home() } label: { Image(systemName:"square.grid.2x2.fill").frame(width:44,height:44) }
                .accessibilityLabel("Мои проекты")
            VStack(alignment: .leading, spacing: 2) {
                Text(film.name).font(.headline).lineLimit(1)
                Text(studio.saved ? "Сохранено" : "Нет подтверждения записи")
                    .foregroundStyle(studio.saved ? Color.secondary : Color.orange).font(.caption)
            }.frame(maxWidth: 178,alignment: .leading)
            Spacer()
            Button {
                if live { stopCamera() }
                else {
                    studio.pause()
                    if !film.frames.isEmpty && film.position != film.frames.count-1 { studio.go(film.frames.count-1) }
                    live = true
                }
            } label: {
                Label(live ? "Ретушь" : "Съёмка", systemImage: live ? "paintbrush" : "camera")
                    .frame(minHeight: 44)
            }.buttonStyle(.bordered)
            PhotosPicker(selection: $photos, maxSelectionCount: 500, selectionBehavior: .ordered, matching: .images) {
                Label("Импорт",systemImage:"photo.badge.plus").frame(minHeight:44)
            }.buttonStyle(.bordered).disabled(live || studio.playing)
            Spacer()
            Menu {
                Button("Видео HD · 720p") { studio.export(height:720) }
                Button("Видео Full HD · 1080p") { studio.export(height:1080) }
                Button("Кадр PNG") { studio.still() }
                Divider()
                Button("Копия проекта .kadrik") { studio.backup(film) }
            } label: {
                Label("Экспорт",systemImage:"square.and.arrow.up")
                    .font(.headline).padding(.horizontal,15).frame(height:46)
                    .foregroundStyle(.black).background(Color.lime,in:RoundedRectangle(cornerRadius:12))
            }.disabled(film.frames.isEmpty || live || studio.playing)
        }.padding(.horizontal,12).padding(.vertical,4).background(Color.panel)
    }
    @ViewBuilder var stage: some View {
        if live {
            ZStack {
                CameraScreen(session:camera.session)
                if onion, let image = studio.picture {
                    Image(decorative: image, scale:1).resizable().scaledToFit().opacity(opacity)
                }
                if let issue = camera.issue {
                    Text(issue).padding().background(.black.opacity(0.8),in:RoundedRectangle(cornerRadius:12))
                }
            }.clipped()
        } else if studio.playing {
            if let image = studio.playback {
                Image(decorative:image,scale:1).resizable().scaledToFit()
            } else { ProgressView() }
        } else if studio.picture != nil {
            VStack(spacing: 0) {
                HStack {
                    Button { studio.undo(false) } label: { Image(systemName:"arrow.uturn.backward").frame(width:44,height:44) }
                        .disabled(!studio.canUndo).accessibilityLabel("Отменить")
                    Button { studio.undo(true) } label: { Image(systemName:"arrow.uturn.forward").frame(width:44,height:44) }
                        .disabled(!studio.canRedo).accessibilityLabel("Повторить")
                    Spacer()
                    Button(studio.original == nil ? "До / После" : "К правкам") { studio.compare() }
                        .frame(minHeight:44)
                    Spacer()
                    Button { reset += 1 } label: { Image(systemName:"arrow.down.right.and.arrow.up.left").frame(width:44,height:44) }
                        .accessibilityLabel("Вписать")
                    Button { showTools.toggle() } label: { Image(systemName:"sidebar.right").frame(width:44,height:44) }
                        .accessibilityLabel("Настройки")
                }.padding(.horizontal,8)
                EditorCanvas(studio: studio, reset: reset)
                    .padding([.horizontal,.bottom],10)
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: "photo.on.rectangle.angled").font(.system(size:44)).foregroundStyle(Color.lime)
                Text(film.frames.isEmpty ? "Сними или добавь первый кадр" : "Выбери кадр").font(.title3.bold())
                if !studio.undoStack.isEmpty { Button("Отменить") { studio.undo(false) }.buttonStyle(.bordered) }
            }
        }
    }
    func rail(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        return ScrollView(vertical ? .vertical : .horizontal, showsIndicators:false) {
            layout {
                ForEach(Tool.allCases) { mode in
                    Button {
                        studio.original = nil
                        studio.tool = mode
                        studio.sample(nil)
                        showTools = true
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName:mode.icon).font(.title2)
                            Text(mode.rawValue).font(.caption.bold())
                        }.frame(width:76,height:62)
                            .foregroundStyle(studio.tool == mode ? Color.lime : Color.white)
                            .background(studio.tool == mode ? Color.lime.opacity(0.14) : Color.clear,in:RoundedRectangle(cornerRadius:12))
                    }.buttonStyle(.plain)
                }
            }.padding(6)
        }.frame(width: vertical ? 88 : nil,height: vertical ? nil : 74).background(Color.panel)
    }
    var controls: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if live { cameraControls }
                else { brushControls }
            }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
        }.background(Color.panel)
    }
    @ViewBuilder var cameraControls: some View {
        Text("Камера").font(.title2.bold())
        Button { camera.available = false; camera.issue = nil; front.toggle() } label: {
            Label("Сменить",systemImage:"camera.rotate").frame(maxWidth:.infinity,minHeight:34)
        }.buttonStyle(.bordered)
        Toggle("Калька",isOn:$onion)
        Slider(value:$opacity,in:0...1).disabled(!onion)
        Text("Таймер").font(.headline)
        Picker("Таймер",selection:$delay) {
            ForEach([0,2,5,10],id:\.self) { n in Text(n == 0 ? "Нет" : "\(n) с").tag(n) }
        }.pickerStyle(.segmented)
        Button { shoot() } label: {
            Circle().fill(Color.red).frame(width:76,height:76)
                .overlay(Circle().stroke(.white,lineWidth:4).padding(-6))
                .overlay(Image(systemName:"camera.fill").font(.title).foregroundStyle(.white))
                .frame(maxWidth:.infinity,minHeight:115)
        }.disabled(!camera.available).accessibilityLabel("Снять кадр")
        Text("Кадр добавится в конец. Калька в снимок не попадёт.").font(.footnote).foregroundStyle(.secondary)
    }
    var hint: String {
        switch studio.tool {
        case .brush: return "Проведи по держателю. Розовую область можно удалить."
        case .wand: return "Коснись палочки, чтобы выделить соседние пиксели похожего цвета."
        case .color: return "Коснись цветного держателя. Проверь похожие цвета во всём кадре."
        case .protect: return "Закрась героя. Голубая область останется на месте."
        case .erase: return "Сотри лишние части выделения или защиты."
        case .stamp: return studio.source == nil ? "Коснись чистого участка кадра." : "Проведи по месту, которое нужно закрасить."
        }
    }
    @ViewBuilder var brushControls: some View {
        Text(studio.tool.rawValue).font(.title2.bold())
        Text(hint).font(.subheadline).foregroundStyle(.secondary)
        if studio.tool != .wand && studio.tool != .color {
            Text("Размер · \(Int(studio.brush.diameter)) px")
            Slider(value:$studio.brush.diameter,in:3...220,step:1)
        }
        if studio.tool == .brush { Toggle("Уточнять края",isOn:$studio.brush.smart) }
        if studio.tool == .stamp {
            Button("Выбрать образец") { studio.sample(nil) }.buttonStyle(.bordered)
            Text("Мягкость")
            Slider(value:$studio.brush.softness,in:0...1)
            Text("Плотность")
            Slider(value:$studio.brush.opacity,in:0.05...1)
            Toggle("Смещение",isOn:$studio.brush.aligned)
        } else {
            if [.color,.wand,.brush].contains(studio.tool) {
                Text("Допуск · \(Int(studio.brush.tolerance))")
                Slider(value:$studio.brush.tolerance,in:1...115,step:1)
            }
            if studio.hasSelection {
                Text("Расширить · \(Int(studio.brush.expansion)) px")
                Slider(value:$studio.brush.expansion,in:0...12,step:1)
            }
            Button { studio.apply() } label: {
                Label("Удалить",systemImage:"wand.and.stars").frame(maxWidth:.infinity,minHeight:36)
            }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                .disabled(!studio.hasSelection || studio.original != nil)
        }
        Button("Очистить маску") { studio.eraseSelection() }.disabled(studio.overlay == nil).frame(minHeight:44)
        Text("Два пальца — масштаб и перемещение").font(.caption).foregroundStyle(.secondary)
    }
    var transport: some View {
        HStack(spacing: 6) {
            Menu {
                Button("Дублировать") {
                    studio.edit { project in
                        guard var f = project.current else { return }
                        f.id = UUID()
                        project.insert(f)
                    }
                }
                Button("Влево") { move(-1) }.disabled(film.position == 0)
                Button("Вправо") { move(1) }.disabled(film.position+1 >= film.frames.count)
                Menu("Держать кадр") {
                    ForEach([1,2,3,4,6,8,12,24],id:\.self) { hold in
                        Button("\(hold) такт.") { studio.edit { p in let i=p.position; p.frames[i].hold=hold } }
                    }
                }
            } label: {
                Label("\(film.frames.isEmpty ? 0 : selected+1) / \(film.frames.count)",systemImage:"film").frame(minHeight:48)
            }.disabled(film.frames.isEmpty || live || studio.playing)
            Menu {
                ForEach([1,4,6,8,10,12,15,20,24,25,30],id:\.self) { fps in
                    Button("\(fps) FPS") { studio.edit { $0.fps = fps } }
                }
            } label: { Text("\(film.fps) FPS").padding(10).background(.white.opacity(0.07),in:RoundedRectangle(cornerRadius:9)) }
                .disabled(studio.playing || live)
            Spacer()
            Button { studio.repeatPlay.toggle() } label: {
                Image(systemName:"repeat").foregroundStyle(studio.repeatPlay ? Color.lime : Color.secondary).frame(width:44,height:44)
            }.accessibilityLabel("Повтор")
            Button { studio.go(selected-1) } label: { Image(systemName:"backward.end.fill").frame(width:44,height:44) }
                .disabled(selected < 1 || live).accessibilityLabel("Назад")
            Button { studio.play() } label: {
                Image(systemName:studio.playing ? "pause.fill" : "play.fill").foregroundStyle(.black)
                    .frame(width:50,height:50).background(Color.lime,in:Circle())
            }.disabled(live || film.frames.isEmpty).accessibilityLabel("Просмотр")
            Button { studio.go(selected+1) } label: { Image(systemName:"forward.end.fill").frame(width:44,height:44) }
                .disabled(selected+1 >= film.frames.count || live).accessibilityLabel("Вперёд")
            Spacer()
            Text(String(format:"%.2f с",Double(film.ticks)/Double(film.fps))).monospacedDigit()
                .foregroundStyle(.secondary).frame(minWidth:72)
            if live {
                Button { studio.undo(false, includeMask: false) } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 48)
                }
                .disabled(studio.undoStack.isEmpty)
                .accessibilityLabel("Отменить последнее действие")
            }
            Button(role: .destructive) {
                studio.edit { $0.removeCurrent() }
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label("Удалить кадр", systemImage: "trash").fixedSize()
                    Image(systemName: "trash").font(.title3)
                }
                .font(.subheadline.bold())
                .frame(minWidth: 48, minHeight: 48)
                .padding(.horizontal, 6)
                .background(Color.red.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.red)
            .disabled(film.current == nil || studio.playing)
            .accessibilityLabel("Удалить кадр")
            .accessibilityHint("Удаляет выбранный кадр. Можно отменить стрелкой назад.")
        }.padding(.horizontal,16).padding(.vertical,6).background(Color.panel)
    }
    func move(_ step: Int) {
        studio.edit { p in
            let i = p.position, j = i+step
            if p.frames.indices.contains(j) { p.frames.swapAt(i,j); p.position = j }
        }
    }
    var timeline: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(Array(film.frames.enumerated()), id: \.element.id) { index, frame in
                        Button {
                            stopCamera()
                            studio.go(index)
                        } label: {
                            Thumbnail(url:studio.library.thumb(film.id,frame.image))
                                .frame(width:100,height:68)
                                .overlay(alignment:.bottomLeading) {
                                    Text("\(index+1)" + (frame.hold > 1 ? " ×\(frame.hold)" : ""))
                                        .font(.caption.bold()).padding(4).background(.black.opacity(0.7)).padding(4)
                                }
                                .clipShape(RoundedRectangle(cornerRadius:8))
                                .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(selected == index ? Color.lime : Color.clear,lineWidth:3))
                        }.buttonStyle(.plain).id(index)
                    }
                }.padding(.horizontal,12)
            }
            .onChange(of:selected) { _, index in reader.scrollTo(index,anchor:.center) }
            .onAppear { reader.scrollTo(selected,anchor:.center) }
        }.frame(height:78).padding(.bottom,5).background(Color.panel)
    }
}

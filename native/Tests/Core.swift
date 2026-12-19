// Run concatenated after Library.swift and Retouch.swift with swift-frontend -interpret.
func checkStudio() throws {
    let store = Library(root: FileManager.default.temporaryDirectory.appendingPathComponent("kadrik-test-" + UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: store.root) }
    var film = Film(name: "Проверка")
    try store.save(film)
    for i in 0..<120 {
        let key = UUID()
        film.insert(Frame(original: key), append: true)
        try store.save(film, image: (key, Data([UInt8(i)]), Data([42])))
    }
    let old = try store.read(film.id,previous:true)
    precondition(old.frames.count == 119)
    let loaded = try store.read(film.id)
    precondition(loaded == film && loaded.ticks == 120 && loaded.ticks / loaded.fps == 10)
    var trimmed = loaded
    trimmed.removeCurrent()
    precondition(trimmed.position == 118 && trimmed.frames.count == 119)
    trimmed.position = 7
    trimmed.removeCurrent()
    precondition(trimmed.position == 7 && trimmed.current == loaded.frames[8])
    trimmed.position = 0
    while !trimmed.frames.isEmpty { trimmed.removeCurrent() }
    trimmed.removeCurrent()
    try trimmed.validate()
    precondition(trimmed.current == nil && trimmed.position == 0)
    try store.save(trimmed)
    let undoDeletion = try store.read(film.id, previous: true)
    precondition(undoDeletion == loaded)
    try store.save(undoDeletion)
    print("Delete middle / last / only / empty frame, restore previous state: OK")
    let key = UUID()
    film.frames[119].edited = key
    try store.save(film,image:(key, Data([222]), Data([1])))
    let before = try store.read(film.id,previous:true)
    precondition(before == loaded)
    do {
        try store.save(before,image:(key,Data([0]),Data()))
        fatalError("overwrote a previous image")
    } catch { }
    let intact = try store.read(film.id)
    precondition(intact == film)
    let archiveURL = store.root.appendingPathComponent("test.kadrik")
    try store.backup(film,to:archiveURL)
    let restored = try store.restore(from:archiveURL)
    precondition(restored.frames == film.frames && restored.id != film.id)
    for k in film.files {
        let a = try Data(contentsOf:store.file(film.id,k))
        let b = try Data(contentsOf:store.file(restored.id,k))
        precondition(a == b)
    }
    let broken = try Data(contentsOf:archiveURL).dropLast(10)
    try broken.write(to:archiveURL)
    do { _ = try store.restore(from: archiveURL); fatalError("truncation") } catch { }
    let entries = try store.list()
    precondition(entries.count == 2)
    print("120 frames, atomic previous version, collision rollback, archive round-trip, truncated file: OK")
    let width = 64, height = 40
    var image = Raster(w:width,h:height,rgba:[UInt8](repeating:255,count:width*height*4))
    let empty = [UInt8](repeating:0,count:image.count)
    for y in 0..<height {
        for x in [9,40] {
            let k = (y*width+x)*4
            image.rgba[k] = 0
            image.rgba[k+2] = 0
        }
    }
    var brush = Brush()
    brush.diameter = 9
    let path = [Dot(x:9,y:0), Dot(x:9,y:39)]
    let wand = try image.select(.wand,path:path,brush:brush,prior:empty)
    let auto = try image.select(.color,path:path,brush:brush,prior:empty)
    let smart = try image.select(.brush,path:path,brush:brush,prior:empty)
    precondition(wand == smart && wand.filter{$0==1}.count == height && auto.filter{$0==1}.count == 2*height)
    var mask = wand
    mask[9] = 2
    let result = try image.filled(mask:mask, expansion:2)
    precondition(result.rgba[9*4] == 0 && result.rgba[(20*width+9)*4] == 255)
    precondition(result.rgba[40*4] == 0)
    let offset = Dot(x:-1,y:0)
    brush.softness = 0
    let alpha = image.stampMask([Dot(x:10,y:15)],offset:offset,brush:brush,protect:empty)
    let copied = image.copied(alpha:alpha,offset:offset)
    precondition(copied.rgba[(width*15+10)*4] == 0 && copied.rgba[(width*15+11)*4] == 255)
    print("wand, color, smart brush, protection, mask fill, non-recursive clone: OK")
}
try checkStudio()

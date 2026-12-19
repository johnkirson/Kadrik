import Foundation

enum Tool: String, CaseIterable, Identifiable {
    case brush = "Кисть", wand = "Палочка", color = "По цвету", stamp = "Штамп", protect = "Защита", erase = "Ластик"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .brush: return "paintbrush.pointed"
        case .wand: return "wand.and.stars"
        case .color: return "eyedropper"
        case .stamp: return "seal"
        case .protect: return "shield"
        case .erase: return "eraser"
        }
    }
}

struct Dot: Codable, Equatable {
    let x: Int
    let y: Int
}

struct Brush: Codable {
    var diameter = 54.0
    var tolerance = 36.0
    var smart = true
    var softness = 0.6
    var opacity = 1.0
    var expansion = 3.0
    var aligned = true
}

struct StrokeRecord: Codable {
    let frame: UUID
    let base: UUID
    let path: [Dot]
    let offset: Dot
    let brush: Brush
    let protection: Data?
}

// Store four 2-bit mask labels per byte. History belongs to one frame only.
struct MaskHistory {
    struct Snapshot {
        let bytes: [UInt8]
        init(_ mask: [UInt8]) {
            var out = [UInt8](repeating: 0, count: (mask.count+3)/4)
            for i in mask.indices { out[i >> 2] |= mask[i] << ((i & 3)*2) }
            bytes = out
        }
        func unpack(_ size: Int) -> [UInt8] {
            guard !bytes.isEmpty else { return [] }
            return (0..<size).map { (bytes[$0 >> 2] >> (($0 & 3)*2)) & 3 }
        }
    }
    private var past: [Snapshot] = []
    private var future: [Snapshot] = []
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    mutating func record(_ previous: [UInt8]) {
        future.removeAll()
        past.append(Snapshot(previous))
        while past.count > 24 || past.reduce(0, { $0 + $1.bytes.count }) > 12*1024*1024 {
            past.removeFirst()
        }
    }
    mutating func step(redo: Bool, current: [UInt8], size: Int) -> [UInt8]? {
        if redo {
            guard let next = future.popLast() else { return nil }
            past.append(Snapshot(current))
            return next.unpack(size)
        }
        guard let last = past.popLast() else { return nil }
        future.append(Snapshot(current))
        return last.unpack(size)
    }
}

// RGBA with premultiplied alpha, top-left origin. Mask codes: 1 remove, 2 protect.
struct Raster {
    let w: Int
    let h: Int
    var rgba: [UInt8]
    var count: Int { w * h }

    func index(_ p: Dot) -> Int { min(h-1, max(0,p.y)) * w + min(w-1, max(0,p.x)) }
    func distance(_ i: Int, _ j: Int) -> Int {
        let a = i * 4, b = j * 4
        return max(abs(Int(rgba[a])-Int(rgba[b])), abs(Int(rgba[a+1])-Int(rgba[b+1])), abs(Int(rgba[a+2])-Int(rgba[b+2])))
    }
    private func hsv(_ i: Int) -> (Double, Double, Double) {
        let r = Double(rgba[i*4]), g = Double(rgba[i*4+1]), b = Double(rgba[i*4+2])
        let hi = max(r,g,b), d = hi - min(r,g,b)
        guard d > 0 else { return (0,0,hi) }
        let hue = hi == r ? (g-b)/d : (hi == g ? 2+(b-r)/d : 4+(r-g)/d)
        return (hue < 0 ? 360+hue*60 : hue*60, d/hi, hi)
    }
    func around(_ i: Int, _ visit: (Int) -> Void) {
        if i >= w { visit(i-w) }
        if i+w < count { visit(i+w) }
        if i % w > 0 { visit(i-1) }
        if i % w < w-1 { visit(i+1) }
    }
    func dab(_ path: [Dot], diameter: Double, visit: (Int, Int, Double) -> Void) {
        let r = diameter/2, limit = Int(ceil(r))
        var previous = path.first
        for to in path {
            let from = previous ?? to
            let dx = Double(to.x-from.x), dy = Double(to.y-from.y)
            let steps = max(1, Int(ceil(hypot(dx,dy)/max(1,r/3))))
            for k in 1...steps {
                let fraction = Double(k)/Double(steps)
                let x = min(w-1,max(0,from.x+Int((dx*fraction).rounded())))
                let y = min(h-1,max(0,from.y+Int((dy*fraction).rounded())))
                for row in max(0,y-limit)...min(h-1,y+limit) {
                    for col in max(0,x-limit)...min(w-1,x+limit) {
                        let d = Double((col-x)*(col-x)+(row-y)*(row-y))
                        if d <= r*r { visit(row*w+col, y*w+x, d/(r*r)) }
                    }
                }
            }
            previous = to
        }
    }
    // Freeze the reference colour for the stroke. A brief excursion onto the
    // background must never turn that background into a new paint source.
    private func refined(_ path: [Dot], brush: Brush, prior: [UInt8]) -> [UInt8] {
        var area = [UInt8](repeating: 0, count: count)
        var centers = [Int]()
        dab(path, diameter: brush.diameter) { i, center, _ in
            if prior[i] != 2 { area[i] = 1 }
            if i == center && prior[i] != 2 && centers.last != i { centers.append(i) }
        }
        guard !centers.isEmpty else { return prior }
        let samples = stride(from: 0, to: centers.count, by: max(1, centers.count/32)).map { centers[$0] }
        let tolerance = Int(brush.tolerance)
        // Pick a representative point on the stroke, favouring the start on ties.
        var seed = samples[0], best = 0
        for candidate in samples {
            let score = samples.reduce(0) { $0 + (distance(candidate,$1) <= tolerance ? 1 : 0) }
            if score > best { seed = candidate; best = score }
        }
        var result = prior
        var queue = [Int32(seed)], head = 0
        area[seed] = 0
        while head < queue.count {
            let i = Int(queue[head]), x = i%w, y = i/w
            head += 1
            result[i] = 1
            for row in max(0,y-1)...min(h-1,y+1) {
                for col in max(0,x-1)...min(w-1,x+1) {
                    let j = row*w+col
                    guard area[j] != 0 else { continue }
                    // Allow gradual changes of lighting, but stop at abrupt edges.
                    if distance(i,j) <= tolerance && distance(seed,j) <= tolerance*2 {
                        area[j] = 0
                        queue.append(Int32(j))
                    }
                }
            }
        }
        return result
    }
    func select(_ tool: Tool, path: [Dot], brush: Brush, prior: [UInt8]) throws -> [UInt8] {
        guard let first = path.first else { return prior }
        let seed = index(first)
        var mask = prior
        switch tool {
        case .wand:
            guard mask[seed] != 2 else { return prior }
            var queue = [Int32(seed)], k = 0
            var seen = [UInt8](repeating: 0, count: count)
            seen[seed] = 1
            while k < queue.count {
                let i = Int(queue[k])
                mask[i] = 1
                k += 1
                around(i) { j in
                    if seen[j] == 0 && mask[j] != 2 {
                        seen[j] = 1
                        if distance(j,seed) <= Int(brush.tolerance) { queue.append(Int32(j)) }
                    }
                }
            }
        case .color:
            let (hue,sat,value) = hsv(seed)
            for i in 0..<count where mask[i] != 2 {
                let (u,s,v) = hsv(i)
                let d = abs(u-hue)
                if min(d,360-d) <= brush.tolerance/2 && abs(s-sat) <= 0.45 && abs(v-value) <= 115 { mask[i] = 1 }
            }
        case .brush where brush.smart:
            return refined(path, brush: brush, prior: prior)
        case .stamp: break
        default:
            dab(path, diameter: brush.diameter) { i, _, _ in
                if tool == .erase { mask[i] = 0 }
                else if tool == .protect { mask[i] = 2 }
                else if mask[i] != 2 { mask[i] = 1 }
            }
        }
        if (tool == .wand || tool == .color) && mask.lazy.filter({ $0 == 1 }).count > count * 2/3 {
            throw StudioError("Выделено слишком много. Уменьши допуск или выбери кисть.")
        }
        return mask
    }

    func stampMask(_ path: [Dot], offset: Dot, brush: Brush, protect: [UInt8]) -> [UInt8] {
        var alpha = [UInt8](repeating: 0, count: count)
        dab(path, diameter: brush.diameter) { i, _, d in
            let x = i%w + offset.x, y = i/w + offset.y
            guard protect[i] != 2, x >= 0, x < w, y >= 0, y < h else { return }
            let weight = min(1,(1-sqrt(d))/max(0.001,brush.softness))
            alpha[i] = max(alpha[i],UInt8(clamping: Int((255*brush.opacity*weight).rounded())))
        }
        return alpha
    }
    func copied(alpha: [UInt8], offset: Dot) -> Raster {
        var output = self
        let delta = 4*(offset.x+offset.y*w)
        for i in 0..<count where alpha[i] != 0 {
            let a = Int(alpha[i])
            for c in 0..<4 {
                let k = 4*i+c
                let mix = Int(rgba[k])*(255-a)+Int(rgba[k+delta])*a
                output.rgba[k] = UInt8((mix+127)/255)
            }
        }
        return output
    }
    func filled(mask: [UInt8], expansion: Int) throws -> Raster {
        var work = mask.map { UInt8($0 == 1 ? 1 : 0) }
        for _ in 0..<expansion {
            let old = work
            for i in 0..<count where old[i] == 1 {
                around(i) { j in if mask[j] != 2 { work[j] = 1 } }
            }
        }
        var edge: [Int32] = []
        for i in 0..<count where work[i] == 1 {
            var border = false
            around(i) { if work[$0] == 0 { border = true } }
            if border { edge.append(Int32(i)); work[i] = 2 }
        }
        if edge.isEmpty { throw StudioError("Выдели держатель и оставь немного фона по краям.") }
        var output = self
        while !edge.isEmpty {
            try Task.checkCancellation()
            var next: [Int32] = []
            for item in edge {
                let i = Int(item), x = i%w, y = i/w
                var red = 0, green = 0, blue = 0, sum = 0
                for yy in max(0,y-3)...min(h-1,y+3) {
                    for xx in max(0,x-3)...min(w-1,x+3) {
                        let j = yy*w+xx
                        if work[j] != 0 { continue }
                        let d = (xx-x)*(xx-x)+(yy-y)*(yy-y)
                        let weight = max(1,128/(d*d))
                        red += Int(output.rgba[j*4])*weight
                        green += Int(output.rgba[j*4+1])*weight
                        blue += Int(output.rgba[j*4+2])*weight
                        sum += weight
                    }
                }
                if sum > 0 {
                    output.rgba[i*4] = UInt8(red/sum)
                    output.rgba[i*4+1] = UInt8(green/sum)
                    output.rgba[i*4+2] = UInt8(blue/sum)
                }
                around(i) { j in
                    if work[j] == 1 { work[j] = 2; next.append(Int32(j)) }
                }
            }
            for item in edge { work[Int(item)] = 0 }
            edge = next
        }
        return output
    }
}

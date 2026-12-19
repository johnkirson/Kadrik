import SwiftUI
import UIKit

private final class PaintView: UIView {
    let base = UIImageView()
    let selection = UIImageView()
    let pathLayer = CAShapeLayer()
    let target = CAShapeLayer()
    var tool = Tool.brush
    var diameter = 54.0
    var source: Dot?
    var onStroke: ([Dot]) -> Void = { _ in }
    private var line = UIBezierPath()
    private var dots: [Dot] = []
    private var pixelScale: CGFloat {
        CGFloat(base.image?.cgImage?.width ?? 1) / max(bounds.width,1)
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        clipsToBounds = true
        addSubview(base)
        addSubview(selection)
        for shape in [pathLayer,target] {
            shape.fillColor = UIColor.clear.cgColor
            shape.lineCap = .round
            shape.lineJoin = .round
            layer.addSublayer(shape)
        }
        target.strokeColor = UIColor.white.cgColor
        target.lineWidth = 2
        target.shadowOpacity = 0.8
        target.shadowRadius = 1
        target.shadowOffset = .zero
    }
    required init?(coder: NSCoder) { return nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        base.frame = bounds
        selection.frame = bounds
        mark()
    }
    func mark() {
        target.path = nil
        guard let source, tool == .stamp else { return }
        let x = CGFloat(source.x)/pixelScale, y = CGFloat(source.y)/pixelScale
        let circle = UIBezierPath(ovalIn: CGRect(x:x-9,y:y-9,width:18,height:18))
        circle.move(to: CGPoint(x:x-14,y:y))
        circle.addLine(to: CGPoint(x:x+14,y:y))
        circle.move(to: CGPoint(x:x,y:y-14))
        circle.addLine(to: CGPoint(x:x,y:y+14))
        target.path = circle.cgPath
    }
    private func append(_ touch: UITouch) {
        guard let image = base.image?.cgImage else { return }
        let point = touch.location(in: self)
        let dot = Dot(x: min(image.width-1,max(0,Int(point.x*pixelScale))),
                      y: min(image.height-1,max(0,Int(point.y*pixelScale))))
        if dots.last == dot { return }
        if dots.isEmpty {
            line.move(to: point)
            line.addLine(to: CGPoint(x: point.x+0.01,y: point.y))
        } else { line.addLine(to: point) }
        dots.append(dot)
        pathLayer.path = line.cgPath
    }
    func resetStroke() {
        dots.removeAll()
        pathLayer.path = nil
        line = UIBezierPath()
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        resetStroke()
        guard event?.allTouches?.count == 1, let touch = touches.first else { return }
        let color: UIColor
        switch tool {
        case .protect: color = .cyan
        case .stamp: color = .systemGreen
        case .erase: color = .white
        default: color = .systemPink
        }
        pathLayer.strokeColor = color.withAlphaComponent(0.55).cgColor
        pathLayer.lineWidth = max(3,CGFloat(diameter)/pixelScale)
        append(touch)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard event?.allTouches?.count == 1, let touch = touches.first, !dots.isEmpty else { resetStroke(); return }
        for sample in event?.coalescedTouches(for: touch) ?? [touch] { append(sample) }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { resetStroke() }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, !dots.isEmpty else { return }
        append(touch)
        let path = dots
        resetStroke()
        onStroke(path)
    }
}

final class ZoomCanvas: UIScrollView, UIScrollViewDelegate {
    private let surface = PaintView()
    private var previousSize = CGSize.zero
    private var frameKey: UUID?
    private var resetCount = 0
    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 8
        panGestureRecognizer.minimumNumberOfTouches = 2
        delaysContentTouches = false
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        addSubview(surface)
    }
    required init?(coder: NSCoder) { return nil }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { surface }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { surface.resetStroke() }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { surface.resetStroke() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }
    private func centerImage() {
        let x = max(0,(bounds.width-surface.frame.width)/2)
        let y = max(0,(bounds.height-surface.frame.height)/2)
        if contentInset.left != x || contentInset.top != y { contentInset = UIEdgeInsets(top:y,left:x,bottom:y,right:x) }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard previousSize != bounds.size, bounds.width > 0, bounds.height > 0, let image = surface.base.image else { return }
        previousSize = bounds.size
        setZoomScale(1,animated:false)
        let scale = min(bounds.width/image.size.width,bounds.height/image.size.height)
        let size = CGSize(width:image.size.width*scale,height:image.size.height*scale)
        surface.frame = CGRect(origin:.zero,size:size)
        contentSize = size
        centerImage()
        contentOffset = CGPoint(x:-contentInset.left,y:-contentInset.top)
    }
    func update(studio: Studio, reset: Int) {
        guard let main = studio.original ?? studio.picture else { return }
        if frameKey != studio.film.current?.id || resetCount != reset {
            previousSize = .zero
            resetCount = reset
            frameKey = studio.film.current?.id
        }
        surface.base.image = UIImage(cgImage: main)
        surface.selection.image = studio.overlay.map { UIImage(cgImage:$0) }
        surface.selection.isHidden = studio.original != nil
        surface.tool = studio.tool
        surface.source = studio.original == nil ? studio.source : nil
        surface.diameter = studio.brush.diameter
        surface.onStroke = { [weak studio] path in studio?.stroke(path) }
        surface.mark()
        setNeedsLayout()
    }
}

struct EditorCanvas: UIViewRepresentable {
    @ObservedObject var studio: Studio
    let reset: Int
    func makeUIView(context: Context) -> ZoomCanvas { ZoomCanvas(frame: .zero) }
    func updateUIView(_ uiView: ZoomCanvas, context: Context) { uiView.update(studio: studio, reset: reset) }
}

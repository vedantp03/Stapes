// Draws the Stapes icon and writes the ten PNG files that iconutil needs.
// Usage: make-icon OUTDIR.iconset
//
// The mark is an ear drawn as the right half of a heart. Every size is drawn on its own, so
// the small ones stay sharp instead of being blurred copies of the large one.

import AppKit

struct Stroke {
    let points: [CGPoint]            // cubic Bezier: start, then (control, control, end) repeated
    let width: (CGFloat) -> CGFloat  // line width at t, from 0 (start) to 1 (end)
}

func sample(_ p: [CGPoint], steps: Int = 200) -> [CGPoint] {
    var out: [CGPoint] = []
    for s in stride(from: 0, to: p.count - 1, by: 3) {
        for i in (s == 0 ? 0 : 1)...steps {
            let t = CGFloat(i) / CGFloat(steps), u = 1 - t
            let k = [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t]
            out.append(CGPoint(x: (0..<4).reduce(0) { $0 + k[$1] * p[s + $1].x },
                               y: (0..<4).reduce(0) { $0 + k[$1] * p[s + $1].y }))
        }
    }
    return out
}

// A stroke of changing width is a row of overlapping circles joined by quads.
func add(_ stroke: Stroke, scale: CGFloat, to path: CGMutablePath) {
    let pts = sample(stroke.points)
    var walked: [CGFloat] = [0]
    for i in 1..<pts.count { walked.append(walked[i - 1] + hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)) }
    var last: (CGPoint, CGFloat)?
    for (i, p) in pts.enumerated() {
        let r = stroke.width(walked[i] / walked.last!) * scale / 2
        path.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        if let (q, s) = last {
            let d = hypot(p.x - q.x, p.y - q.y)
            if d > 0 {
                let n = CGPoint(x: -(p.y - q.y) / d, y: (p.x - q.x) / d)
                path.addLines(between: [CGPoint(x: q.x + n.x * s, y: q.y + n.y * s), CGPoint(x: q.x - n.x * s, y: q.y - n.y * s),
                                        CGPoint(x: p.x - n.x * r, y: p.y - n.y * r), CGPoint(x: p.x + n.x * r, y: p.y + n.y * r)])
                path.closeSubpath()
            }
        }
        last = (p, r)
    }
}

func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func swell(_ thin: CGFloat, _ thick: CGFloat) -> (CGFloat) -> CGFloat {
    { t in thin + (thick - thin) * sin(.pi * t) }
}

// Coordinates are in a 1024 square with y pointing down.
let ear = [pt(330, 420), pt(342, 292), pt(452, 226), pt(556, 250), pt(676, 278), pt(730, 396), pt(692, 516),
           pt(652, 640), pt(520, 716), pt(400, 806)]
// The inner fold repeats the outer one, smaller.
let fold = ear.map { pt(466 + ($0.x - 450) * 0.4, 470 + ($0.y - 470) * 0.4) }
let helix = Stroke(points: ear, width: swell(50, 98))
let concha = Stroke(points: fold, width: swell(38, 60))

func draw(pixels: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(pixels) / 1024
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: s, y: -s)

    // Apple's icon grid is an 824 square centred in 1024. Whole pixels keep small sizes sharp.
    let inset = (100 * s).rounded(.down) / s
    let side = 1024 - 2 * inset
    let corner = side * 0.225
    let plate = CGPath(roundedRect: CGRect(x: inset, y: inset, width: side, height: side),
                       cornerWidth: corner, cornerHeight: corner, transform: nil)
    fill(ctx, plate, from: [42, 27, 30], to: [18, 11, 13])

    // At 16 pixels there is no room for two lines, so a dot stands in for the fold.
    let mark = CGMutablePath()
    if pixels <= 16 {
        add(helix, scale: 1.1, to: mark)
        mark.addEllipse(in: CGRect(x: 400, y: 440, width: 128, height: 128))
    } else {
        add(helix, scale: 1, to: mark)
        add(concha, scale: 1, to: mark)
    }
    fill(ctx, mark, from: [240, 68, 76], to: [168, 20, 31])
    return ctx.makeImage()!
}

// One flat colour per pixel row. CoreGraphics adds noise to its own gradients, which makes the
// PNG files several times larger.
func fill(_ ctx: CGContext, _ path: CGPath, from top: [CGFloat], to bottom: [CGFloat]) {
    let box = path.boundingBoxOfPath
    let row = 1 / abs(ctx.ctm.d)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    for i in Int(box.minY / row)...Int(box.maxY / row) {
        let y = CGFloat(i) * row
        let t = min(max((y - box.minY) / box.height, 0), 1)
        let c = zip(top, bottom).map { ($0 + ($1 - $0) * t).rounded() / 255 }
        ctx.setFillColor(CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1))
        ctx.fill(CGRect(x: 0, y: y, width: 1024, height: row))
    }
    ctx.restoreGState()
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
for points in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let name = "icon_\(points)x\(points)\(density == 2 ? "@2x" : "").png"
        let png = NSBitmapImageRep(cgImage: draw(pixels: points * density)).representation(using: .png, properties: [:])!
        try png.write(to: out.appendingPathComponent(name))
    }
}

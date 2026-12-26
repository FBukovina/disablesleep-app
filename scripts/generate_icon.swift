import AppKit

let outputDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.iconset"
let fm = FileManager.default
try fm.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

/// Builds a rounded polygon path from vertices with per-corner radius.
func roundedPolygonPath(points: [CGPoint], radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let count = points.count
    guard count >= 3 else { return path }

    let mid01 = CGPoint(
        x: (points[0].x + points[1].x) * 0.5,
        y: (points[0].y + points[1].y) * 0.5
    )
    path.move(to: mid01)

    for i in 1...count {
        let p1 = points[i % count]
        let p2 = points[(i + 1) % count]
        path.addArc(tangent1End: p1, tangent2End: p2, radius: radius)
    }
    path.closeSubpath()
    return path
}

/// Translates a CGPath vertically by `dy`.
func translatedPath(_ path: CGPath, dy: CGFloat) -> CGPath {
    var transform = CGAffineTransform(translationX: 0, y: dy)
    return path.copy(using: &transform) ?? path
}

func renderIcon(pixelSize: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    ctx.shouldAntialias = true
    ctx.imageInterpolation = .high
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext

    let s = CGFloat(pixelSize)
    let inset = s * 0.096
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let corner = rect.width * 0.224

    if pixelSize >= 64 {
        cg.saveGState()
        cg.setShadow(
            offset: CGSize(width: 0, height: -s * 0.018),
            blur: s * 0.032,
            color: NSColor(calibratedWhite: 0.0, alpha: 0.36).cgColor
        )
        let shadowPath = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)
        NSColor(calibratedRed: 0.085, green: 0.085, blue: 0.08, alpha: 1.0).setFill()
        shadowPath.fill()
        cg.restoreGState()
    }

    let squircle = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)
    cg.saveGState()
    squircle.addClip()

    // Matte warm carbon background
    let space = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        NSColor(calibratedRed: 0.128, green: 0.127, blue: 0.120, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.078, green: 0.078, blue: 0.073, alpha: 1.0).cgColor
    ] as CFArray
    let bgGradient = CGGradient(colorsSpace: space, colors: bgColors, locations: [0.0, 1.0])!
    cg.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: rect.midX, y: rect.maxY),
        end: CGPoint(x: rect.midX, y: rect.minY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // Sleek 16:10 MacBook Pro isometric proportions
    let cx = s * 0.50
    let cy = s * 0.522
    let dxW = s * 0.184  // width axis (front-left edge)
    let dyW = -s * 0.104
    let dxD = s * 0.132  // depth axis (back-left edge)
    let dyD = s * 0.075

    func isoPoint(_ u: CGFloat, _ v: CGFloat, yOffset: CGFloat = 0) -> CGPoint {
        CGPoint(
            x: cx + u * dxW + v * dxD,
            y: cy + u * dyW + v * dyD + yOffset
        )
    }

    let polyRadius = s * 0.034
    let totalThickness = s * 0.044
    let seamDepth = s * 0.016

    let topCorners = [
        isoPoint(-1, -1), // 0: left
        isoPoint(-1,  1), // 1: back
        isoPoint( 1,  1), // 2: right
        isoPoint( 1, -1)  // 3: front
    ]

    let lidTopPath = roundedPolygonPath(points: topCorners, radius: polyRadius)
    let lidBounds = lidTopPath.boundingBoxOfPath
    // Left tangent of lidTopPath is near topCorners[0].y, right tangent near topCorners[2].y;
    // build exact silhouette by multi-step sweep so curved front/side corners match 100%
    let fullVolume = CGMutablePath()
    let steps = max(8, pixelSize / 16)
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps)
        fullVolume.addPath(translatedPath(lidTopPath, dy: -totalThickness * t))
    }

    let lidVolume = CGMutablePath()
    let lidSteps = max(4, steps / 2)
    for i in 0...lidSteps {
        let t = CGFloat(i) / CGFloat(lidSteps)
        lidVolume.addPath(translatedPath(lidTopPath, dy: -seamDepth * t))
    }

    // 1. Soft grounding shadow under closed MacBook
    cg.saveGState()
    if pixelSize >= 32 {
        cg.setShadow(
            offset: CGSize(width: 0, height: -s * 0.022),
            blur: s * 0.038,
            color: NSColor(calibratedWhite: 0.0, alpha: 0.60).cgColor
        )
    }
    cg.addPath(translatedPath(lidTopPath, dy: -totalThickness))
    cg.setFillColor(NSColor(calibratedWhite: 0.0, alpha: 1.0).cgColor)
    cg.fillPath()
    cg.restoreGState()

    // 2. Machined Aluminum Lower Unibody Chassis
    cg.saveGState()
    cg.addPath(fullVolume)
    cg.clip()
    let baseWallColors = [
        NSColor(calibratedRed: 0.72, green: 0.71, blue: 0.68, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.62, green: 0.61, blue: 0.58, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.42, green: 0.41, blue: 0.39, alpha: 1.0).cgColor
    ] as CFArray
    // Front corner is at isoPoint(1, -1).x
    let frontCornerX = (topCorners[3].x - lidBounds.minX) / max(1, lidBounds.width)
    let wallGrad = CGGradient(
        colorsSpace: space,
        colors: baseWallColors,
        locations: [0.0, min(0.85, max(0.15, frontCornerX)), 1.0]
    )!
    cg.drawLinearGradient(
        wallGrad,
        start: CGPoint(x: lidBounds.minX, y: cy),
        end: CGPoint(x: lidBounds.maxX, y: cy),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // 3. Dark Clamshell Seam Layer (sits right beneath the lid edge)
    let seamBand = CGMutablePath()
    let seamThickness = max(1.2, s * 0.0075)
    for i in 0...4 {
        let dy = -seamDepth - seamThickness * (CGFloat(i) / 4.0)
        seamBand.addPath(translatedPath(lidTopPath, dy: dy))
    }
    cg.addPath(seamBand)
    cg.setFillColor(NSColor(calibratedRed: 0.075, green: 0.075, blue: 0.070, alpha: 0.94).cgColor)
    cg.fillPath()

    // MacBook front thumb-scoop notch centered on front-left edge
    if pixelSize >= 64 {
        let notchA = isoPoint(-0.18, -1.0, yOffset: -seamDepth - seamThickness * 1.35)
        let notchB = isoPoint( 0.18, -1.0, yOffset: -seamDepth - seamThickness * 1.35)
        cg.setLineCap(.round)
        cg.setStrokeColor(NSColor(calibratedWhite: 0.14, alpha: 0.65).cgColor)
        cg.setLineWidth(max(1.0, s * 0.009))
        cg.beginPath()
        cg.move(to: notchA)
        cg.addLine(to: notchB)
        cg.strokePath()
    }

    // 4. Upper Lid Rim Extrusion
    cg.saveGState()
    cg.addPath(lidVolume)
    cg.clip()
    let lidRimColors = [
        NSColor(calibratedRed: 0.84, green: 0.83, blue: 0.80, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.75, green: 0.74, blue: 0.71, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.54, green: 0.53, blue: 0.50, alpha: 1.0).cgColor
    ] as CFArray
    let lidRimGrad = CGGradient(
        colorsSpace: space,
        colors: lidRimColors,
        locations: [0.0, min(0.85, max(0.15, frontCornerX)), 1.0]
    )!
    cg.drawLinearGradient(
        lidRimGrad,
        start: CGPoint(x: lidBounds.minX, y: cy),
        end: CGPoint(x: lidBounds.maxX, y: cy),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    cg.restoreGState()
    cg.restoreGState() // end fullVolume clip

    // 5. Closed Top Lid Surface (warm anodized aluminum)
    cg.saveGState()
    cg.addPath(lidTopPath)
    cg.clip()
    let lidColors = [
        NSColor(calibratedRed: 0.955, green: 0.948, blue: 0.930, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.865, green: 0.856, blue: 0.832, alpha: 1.0).cgColor
    ] as CFArray
    let lidGrad = CGGradient(colorsSpace: space, colors: lidColors, locations: [0.0, 1.0])!
    cg.drawLinearGradient(
        lidGrad,
        start: topCorners[1],
        end: topCorners[3],
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    cg.restoreGState()

    // Crisp specular edge on top lid
    cg.addPath(lidTopPath)
    cg.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.72).cgColor)
    cg.setLineWidth(max(0.75, s * 0.003))
    cg.strokePath()

    // 6. Centered Isometric Braun Vermilion Awake Indicator on the closed lid
    let ledColor = NSColor(calibratedRed: 0.885, green: 0.345, blue: 0.155, alpha: 1.0) // #E25828
    let emblemCenter = isoPoint(0, 0)
    let emblemRx = max(1.8, s * 0.046)
    let emblemRy = max(1.3, emblemRx * 0.60)

    let bezelPad = max(0.5, s * 0.005)
    cg.setFillColor(NSColor(calibratedWhite: 0.12, alpha: 0.16).cgColor)
    cg.fillEllipse(in: CGRect(
        x: emblemCenter.x - emblemRx - bezelPad,
        y: emblemCenter.y - emblemRy - bezelPad,
        width: (emblemRx + bezelPad) * 2,
        height: (emblemRy + bezelPad) * 2
    ))

    cg.setFillColor(ledColor.cgColor)
    cg.fillEllipse(in: CGRect(
        x: emblemCenter.x - emblemRx,
        y: emblemCenter.y - emblemRy,
        width: emblemRx * 2,
        height: emblemRy * 2
    ))

    // Outer squircle 1px rim
    NSColor(calibratedWhite: 1.0, alpha: 0.11).setStroke()
    squircle.lineWidth = max(1.0, s * 0.007)
    squircle.stroke()

    cg.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    let data = renderIcon(pixelSize: px)
    let url = URL(fileURLWithPath: outputDir).appendingPathComponent(filename)
    try data.write(to: url)
}

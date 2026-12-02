#!/usr/bin/env swift
// Renders the DMG window background deterministically (CoreGraphics + CoreText, no network).
//   swift scripts/make-dmg-background.swift <out-dir>
// Writes background.png (660x400) and background@2x.png (1320x800). Commit the output under
// scripts/dmg/ and re-run only when the artwork changes.
//
// Layout (points): icons are placed by build-dmg.sh at Vela (165,150) and Applications (495,150).
import AppKit
import CoreGraphics
import CoreText

let W = 660.0, H = 400.0
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

func render(scale: Int, to path: String) {
    let s = CGFloat(scale)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: Int(W) * scale, height: Int(H) * scale, bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError("ctx") }
    ctx.scaleBy(x: s, y: s)  // origin bottom-left, y up

    // Flat background: smooth gradients compress badly in PNG and would bloat the DMG.
    ctx.setFillColor(CGColor(red: 0.09, green: 0.10, blue: 0.16, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

    func text(_ str: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: NSFont.Weight,
              color: CGColor, center: Bool = false) {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor(cgColor: color)!]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: str, attributes: attrs))
        let w = CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.textPosition = CGPoint(x: center ? x - CGFloat(w) / 2 : x, y: y)
        CTLineDraw(line, ctx)
    }
    let white = CGColor(red: 1, green: 1, blue: 1, alpha: 0.95)
    let soft = CGColor(red: 0.80, green: 0.82, blue: 0.90, alpha: 1)
    let accent = CGColor(red: 0.55, green: 0.65, blue: 1.0, alpha: 1)

    // Title.
    text("Drag Vela to Applications", x: W / 2, y: H - 38, size: 17, weight: .semibold, color: white, center: true)

    // Arrow between icon centres (icons ~96pt wide, centred at y=150 from top => 250 from bottom).
    let ay = H - 150
    ctx.setStrokeColor(accent); ctx.setLineWidth(5); ctx.setLineCap(.round); ctx.setLineDash(phase: 0, lengths: [1, 11])
    ctx.move(to: CGPoint(x: 240, y: ay)); ctx.addLine(to: CGPoint(x: 405, y: ay)); ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    ctx.setFillColor(accent)
    ctx.move(to: CGPoint(x: 420, y: ay)); ctx.addLine(to: CGPoint(x: 398, y: ay + 14))
    ctx.addLine(to: CGPoint(x: 398, y: ay - 14)); ctx.closePath(); ctx.fillPath()

    // First-launch panel.
    let panel = CGRect(x: 40, y: 10, width: W - 80, height: 132)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.07))
    ctx.addPath(CGPath(roundedRect: panel, cornerWidth: 12, cornerHeight: 12, transform: nil)); ctx.fillPath()
    text("FIRST LAUNCH (ONE TIME)", x: 58, y: 122, size: 11, weight: .bold, color: accent)
    text("macOS may say \u{201C}Vela.app Not Opened\u{201D} because Vela isn\u{2019}t notarized yet.",
         x: 58, y: 103, size: 11.5, weight: .regular, color: soft)
    let steps = [
        "1.  Click Done  (not Move to Bin)",
        "2.  Open System Settings \u{203A} Privacy & Security",
        "3.  Scroll to \u{201C}Vela was blocked\u{201D} and click Open Anyway",
        "4.  Confirm. Vela opens now and every time after.",
    ]
    for (i, st) in steps.enumerated() {
        text(st, x: 58, y: CGFloat(80 - i * 17), size: 12.5, weight: .medium, color: white)
    }

    guard let img = ctx.makeImage() else { fatalError("img") }
    let rep = NSBitmapImageRep(cgImage: img)
    rep.size = NSSize(width: W, height: H)  // 72dpi-equivalent point size so Retina maps correctly
    // rep.size in points makes @2x come out at 144 dpi, as tiffutil -cathidpicheck expects.
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: path))
}

try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
render(scale: 1, to: "\(outDir)/background.png")
render(scale: 2, to: "\(outDir)/background@2x.png")
print("wrote \(outDir)/background.png and background@2x.png")

import Foundation

/// Writes a printable target as a one-page vector PDF.
///
/// The page carries the bull, four registration marks for calibration, a 100 mm scale
/// bar to check with a ruler, and the template code and version. It carries nothing
/// about the user or their equipment.
public enum TemplatePDF {
    static let pointsPerMM = 72.0 / 25.4

    public static func render(_ t: PrintedTemplate) -> Data {
        let (w, h) = t.paper.size
        var c = Canvas(pageHeightMM: h)

        // Bull: the black aiming area covers rings 7 to 10.
        for (index, center) in t.bullCenters.enumerated() {
            let rings = t.bull.rings
            let blackRadius = rings.first { $0.value == 7 }?.outerRadiusMM ?? rings.last!.outerRadiusMM / 2
            for ring in rings.reversed() where ring.outerRadiusMM > blackRadius {
                c.circle(center.x, center.y, ring.outerRadiusMM, fill: false, gray: 0, width: 0.3)
            }
            c.circle(center.x, center.y, blackRadius, fill: true, gray: 0, width: 0)
            for ring in rings where ring.outerRadiusMM < blackRadius {
                c.circle(center.x, center.y, ring.outerRadiusMM, fill: false, gray: 1, width: 0.3)
            }
            if let x = t.bull.xRadiusMM { c.circle(center.x, center.y, x, fill: false, gray: 1, width: 0.2) }
            // Ring values to the right of center, in each band.
            var inner = 0.0
            for ring in rings {
                let mid = (inner + ring.outerRadiusMM) / 2
                inner = ring.outerRadiusMM
                guard ring.value < 10 else { continue }
                c.text("\(ring.value)", x: center.x + mid - 1, y: center.y + 1.2, size: 7, gray: ring.outerRadiusMM <= blackRadius ? 1 : 0)
            }
            if t.bullCenters.count > 1 { c.text("\(index + 1)", x: center.x - 2, y: center.y - rings.last!.outerRadiusMM - 3, size: 9, gray: 0) }
        }

        // Registration marks: a solid disc with a small hollow center, easy to tap precisely.
        for m in t.registrationMarks {
            c.circle(m.x, m.y, 3, fill: true, gray: 0, width: 0)
            c.circle(m.x, m.y, 0.7, fill: true, gray: 1, width: 0)
            c.circle(m.x, m.y, 5, fill: false, gray: 0, width: 0.25)
        }

        // Scale bar with 10 mm ticks.
        let (a, b) = t.scaleBar
        c.line(a.x, a.y, b.x, b.y, width: 0.4)
        for i in 0...10 {
            let x = a.x + (b.x - a.x) * Double(i) / 10
            let tick = i % 5 == 0 ? 3.0 : 1.8
            c.line(x, a.y - tick, x, a.y, width: 0.3)
        }
        c.text("100 mm - measure with a ruler to check print scale", x: a.x, y: a.y + 5, size: 7, gray: 0)

        c.text("Centroid \(t.code) v\(t.version)", x: 20, y: 22, size: 10, gray: 0)
        c.text("Print at 100% (Actual size). Do not fit to page.", x: 20, y: 27, size: 7, gray: 0.35)
        c.text("\(t.code)-\(t.version)", x: w - 40, y: h - 18, size: 8, gray: 0)

        return document(widthPt: w * pointsPerMM, heightPt: h * pointsPerMM, content: c.ops.joined(separator: "\n"), title: "Centroid target \(t.code) v\(t.version)")
    }

    static func document(widthPt: Double, heightPt: Double, content: String, title: String) -> Data {
        let stream = Data(content.utf8)
        var objects: [Data] = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
            Data(String(format: "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.2f %.2f] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>", widthPt, heightPt).utf8),
            Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>".utf8),
        ]
        var streamObject = Data("<< /Length \(stream.count) >>\nstream\n".utf8)
        streamObject.append(stream)
        streamObject.append(Data("\nendstream".utf8))
        objects.append(streamObject)
        objects.append(Data("<< /Title (\(escape(title))) /Producer (Centroid) >>".utf8))

        var out = Data("%PDF-1.4\n%\u{E2}\u{E3}\u{CF}\u{D3}\n".utf8)
        var offsets: [Int] = []
        for (i, body) in objects.enumerated() {
            offsets.append(out.count)
            out.append(Data("\(i + 1) 0 obj\n".utf8))
            out.append(body)
            out.append(Data("\nendobj\n".utf8))
        }
        let xref = out.count
        var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for o in offsets { table += String(format: "%010d 00000 n \n", o) }
        table += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info \(objects.count) 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        out.append(Data(table.utf8))
        return out
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)")
    }

    /// Drawing in page millimeters, top-left origin, converted to PDF points.
    struct Canvas {
        let pageHeightMM: Double
        var ops: [String] = []

        func pt(_ x: Double, _ y: Double) -> (Double, Double) {
            (x * TemplatePDF.pointsPerMM, (pageHeightMM - y) * TemplatePDF.pointsPerMM)
        }

        func f(_ v: Double) -> String { String(format: "%.2f", v) }

        mutating func circle(_ cx: Double, _ cy: Double, _ r: Double, fill: Bool, gray: Double, width: Double) {
            let (x, y) = pt(cx, cy)
            let rr = r * TemplatePDF.pointsPerMM
            let k = 0.5522847498 * rr
            var path = "\(f(x + rr)) \(f(y)) m\n"
            path += "\(f(x + rr)) \(f(y + k)) \(f(x + k)) \(f(y + rr)) \(f(x)) \(f(y + rr)) c\n"
            path += "\(f(x - k)) \(f(y + rr)) \(f(x - rr)) \(f(y + k)) \(f(x - rr)) \(f(y)) c\n"
            path += "\(f(x - rr)) \(f(y - k)) \(f(x - k)) \(f(y - rr)) \(f(x)) \(f(y - rr)) c\n"
            path += "\(f(x + k)) \(f(y - rr)) \(f(x + rr)) \(f(y - k)) \(f(x + rr)) \(f(y)) c\n"
            if fill {
                ops.append("\(f(gray)) g\n" + path + "f")
            } else {
                ops.append("\(f(gray)) G \(f(width * TemplatePDF.pointsPerMM)) w\n" + path + "S")
            }
        }

        mutating func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, width: Double) {
            let (a, b) = pt(x1, y1)
            let (c, d) = pt(x2, y2)
            ops.append("0 G \(f(width * TemplatePDF.pointsPerMM)) w \(f(a)) \(f(b)) m \(f(c)) \(f(d)) l S")
        }

        mutating func text(_ s: String, x: Double, y: Double, size: Double, gray: Double) {
            let (px, py) = pt(x, y)
            ops.append("BT \(f(gray)) g /F1 \(f(size)) Tf \(f(px)) \(f(py)) Td (\(TemplatePDF.escape(s))) Tj ET")
        }
    }
}

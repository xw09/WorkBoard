import SwiftUI

// Vector portraits share a 100-unit drawing grid. No asset bundle or network needed.
struct CompanionArt: View {
    let style: CompanionStyle
    var photo: CompanionPhoto?
    let size: CGFloat

    var body: some View {
        Group {
            if let photo {
                Image(nsImage: photo.image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.32, style: .continuous))
            } else {
                Canvas { context, bounds in
                    context.scaleBy(x: bounds.width / 100, y: bounds.height / 100)
                    draw(in: &context)
                }
            }
        }
        .frame(width: size, height: size)
    }

    private func draw(in context: inout GraphicsContext) {
        let ink = Color(red: 0.13, green: 0.15, blue: 0.27)
        let cheek = Color(red: 1, green: 0.43, blue: 0.51)
        func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h))
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
            Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
        }
        func outline(_ path: Path, _ fill: Color) {
            context.fill(path, with: .color(fill))
            context.stroke(path, with: .color(ink), style: .init(lineWidth: 3.2, lineJoin: .round))
        }
        func smile(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color) {
            let arc = Path { path in
                path.move(to: CGPoint(x: x-r, y: y))
                path.addQuadCurve(to: CGPoint(x: x+r, y: y), control: CGPoint(x: x, y: y+r*1.5))
            }
            context.stroke(arc, with: .color(color), style: .init(lineWidth: 3.5, lineCap: .round))
        }
        context.fill(oval(18, 83, 64, 12), with: .color(ink.opacity(0.12)))
        if style == .sprout {
            let leaf = Color(red: 0.34, green: 0.84, blue: 0.69)
            let mint = Color(red: 0.83, green: 1, blue: 0.93)
            let leaves = Path { path in
                path.move(to: CGPoint(x: 50, y: 29))
                path.addQuadCurve(to: CGPoint(x: 26, y: 9), control: CGPoint(x: 26, y: 29))
                path.addQuadCurve(to: CGPoint(x: 50, y: 23), control: CGPoint(x: 44, y: 7))
                path.addQuadCurve(to: CGPoint(x: 72, y: 4), control: CGPoint(x: 54, y: 5))
                path.addQuadCurve(to: CGPoint(x: 50, y: 29), control: CGPoint(x: 73, y: 25))
            }
            outline(leaves, leaf)
            outline(box(4, 47, 92, 23, 9), leaf)
            outline(box(11, 27, 78, 59, 26), mint)
            context.fill(box(19, 36, 62, 40, 18), with: .color(ink))
            for x in [CGFloat(34), 61] {
                context.fill(box(x, 46, 5.5, 13, 3), with: .color(mint))
                context.fill(oval(x-5, 61, 10, 4.5), with: .color(cheek))
            }
            smile(50, 59, 4, mint)
            return
        }

        let apricot = Color(red: 1, green: 0.71, blue: 0.38)
        let lavender = Color(red: 0.84, green: 0.79, blue: 1)
        let cream = Color(red: 1, green: 0.97, blue: 0.91)
        for flip in [false, true] {
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: flip ? 100-x : x, y: y) }
            if style == .ginger {
                let ear = Path { p in
                    p.move(to: point(12, 50))
                    p.addQuadCurve(to: point(19, 15), control: point(12, 7))
                    p.addLine(to: point(43, 34))
                    p.closeSubpath()
                }
                outline(ear, apricot)
                context.fill(oval(flip ? 72 : 17, 24, 11, 20), with: .color(cheek.opacity(0.8)))
            } else {
                outline(oval(flip ? 54 : 23, 4, 23, 51), lavender)
                context.fill(oval(flip ? 60 : 29, 12, 11, 28), with: .color(cheek.opacity(0.55)))
            }
        }
        let head = oval(9, 28, 82, 60)
        outline(head, style == .ginger ? apricot : lavender)
        context.fill(oval(16, 42, 68, 43), with: .color(cream))
        if style == .ginger {
            for x in [CGFloat(40), 48, 56] {
                context.fill(box(x, 31, 4, x == 48 ? 12 : 8, 2), with: .color(ink.opacity(0.38)))
            }
        }
        for x in [CGFloat(34), 66] {
            context.fill(oval(x-4, 52, 8, 12), with: .color(ink))
            context.fill(oval(x-2, 54, 3, 3), with: .color(.white))
            context.fill(oval(x < 50 ? 20 : 69, 64, 11, 6), with: .color(cheek.opacity(0.61)))
        }
        context.fill(oval(46.5, 61, 7, 5), with: .color(ink))
        smile(46, 66, 4, ink)
        smile(54, 66, 4, ink)
    }
}

struct MascotSpriteView: View {
    let size: CGFloat
    var animated: Bool = false
    @ObservedObject private var companion = CompanionProfile.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let portrait = CompanionArt(style: companion.selection.style, photo: companion.selection.photo, size: size)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("看板娘 · \(companion.name)")
        if animated && !reduceMotion {
            portrait.phaseAnimator([false, true]) { view, up in
                view.offset(y: up ? -2 : 0)
            } animation: { _ in
                .easeInOut(duration: 2.1)
            }
        } else {
            portrait
        }
    }
}

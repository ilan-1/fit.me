import SwiftUI

/// A stylised front and back figure for the body map: a soft silhouette with each muscle group as
/// its own rounded shape. Drawn in a 100 × 200 box from SVG-style path data (M, L, C, Z, absolute).
enum BodyFigure {
    struct Part { let muscle: MuscleGroup?; let d: String }

    static let frontBase: [String] = [
        "M50,5 C56,5 59,10 59,16 C59,23 55,27 50,27 C45,27 41,23 41,16 C41,10 44,5 50,5 Z",
        "M45,24 L55,24 L56,33 L44,33 Z",
        "M44,30 C38,31 31,33 27,37 C23,41 22,47 23,52 L26,92 L31,92 L33,60 C34,70 37,80 38,90 C36,100 34,116 34,130 C34,140 35,150 35,160 C35,170 36,180 37,188 L44,188 C45,175 45,160 45,150 C46,140 47,125 49,110 L51,110 C53,125 54,140 55,150 C55,160 55,175 56,188 L63,188 C64,180 65,170 65,160 C65,150 66,140 66,130 C66,116 64,100 62,90 C63,80 66,70 67,60 L69,92 L74,92 L77,52 C78,47 77,41 73,37 C69,33 62,31 56,30 Z",
        "M21,92 C19,95 19,101 22,103 C25,104 27,101 27,97 L27,92 Z",
        "M 79 92 C 81 95 81 101 78 103 C 75 104 73 101 73 97 L 73 92 Z",
        "M37,187 C34,189 32,192 34,194 L44,194 L44,187 Z",
        "M 63 187 C 66 189 68 192 66 194 L 56 194 L 56 187 Z",
    ]

    static let frontMuscles: [Part] = [
        .init(muscle: .shoulders, d: "M41,32 C34,32 28,35 25.5,41 C24.3,44.5 24.3,48.5 25,52 C29,52 32.5,49 34,45 C35.5,40.5 38,36.5 41,34.5 Z"),
        .init(muscle: .shoulders, d: "M 59 32 C 66 32 72 35 74.5 41 C 75.7 44.5 75.7 48.5 75 52 C 71 52 67.5 49 66 45 C 64.5 40.5 62 36.5 59 34.5 Z"),
        .init(muscle: nil, d: "M25,73 C24,80 24,86 25,90 L28.5,90 C29.5,85 30.5,79 30.5,72.5 C28.5,72 26.5,72 25,73 Z"),
        .init(muscle: nil, d: "M 75 73 C 76 80 76 86 75 90 L 71.5 90 C 70.5 85 69.5 79 69.5 72.5 C 71.5 72 73.5 72 75 73 Z"),
        .init(muscle: .chest, d: "M49,38 C44,36 38,37 35,40 C33,44 34,50 38,53 C42,55 47,55 49,53 Z"),
        .init(muscle: .chest, d: "M 51 38 C 56 36 62 37 65 40 C 67 44 66 50 62 53 C 58 55 53 55 51 53 Z"),
        .init(muscle: .biceps, d: "M25,54 C24,60 24,66 25,70 C27,71 29,71 30,70 C31,64 32,58 32,52 C30,52 27,52 25,54 Z"),
        .init(muscle: .biceps, d: "M 75 54 C 76 60 76 66 75 70 C 73 71 71 71 70 70 C 69 64 68 58 68 52 C 70 52 73 52 75 54 Z"),
        .init(muscle: .core, d: "M44,57 L49,57 L49,64 L44,64 C43.5,62 43.5,59 44,57 Z"),
        .init(muscle: .core, d: "M 56 57 L 51 57 L 51 64 L 56 64 C 56.5 62 56.5 59 56 57 Z"),
        .init(muscle: .core, d: "M44,66 L49,66 L49,73 L44,73 Z"),
        .init(muscle: .core, d: "M 56 66 L 51 66 L 51 73 L 56 73 Z"),
        .init(muscle: .core, d: "M44,75 L49,75 L49,82 L44.5,82 Z"),
        .init(muscle: .core, d: "M 56 75 L 51 75 L 51 82 L 55.5 82 Z"),
        .init(muscle: .core, d: "M44.5,84 L49,84 L49,94 C47,92 45,88 44.5,84 Z"),
        .init(muscle: .core, d: "M 55.5 84 L 51 84 L 51 94 C 53 92 55 88 55.5 84 Z"),
        .init(muscle: .core, d: "M42,57 C39,63 38,72 38.5,82 C39.5,86 41,89 43,90 C42,80 42,68 42.5,57 Z"),
        .init(muscle: .core, d: "M 58 57 C 61 63 62 72 61.5 82 C 60.5 86 59 89 57 90 C 58 80 58 68 57.5 57 Z"),
        .init(muscle: .quads, d: "M38,94 C35,104 35,118 36,130 C37,136 40,139 43,139 C46,132 48,118 48,106 C48,100 46,96 42,92 Z"),
        .init(muscle: .quads, d: "M 62 94 C 65 104 65 118 64 130 C 63 136 60 139 57 139 C 54 132 52 118 52 106 C 52 100 54 96 58 92 Z"),
        .init(muscle: .calves, d: "M36,148 C35,158 36,170 38,182 L43,182 C45,170 45,158 44,148 C42,146 38,146 36,148 Z"),
        .init(muscle: .calves, d: "M 64 148 C 65 158 64 170 62 182 L 57 182 C 55 170 55 158 56 148 C 58 146 62 146 64 148 Z"),
    ]

    static let backBase: [String] = [
        "M50,5 C56,5 59,10 59,16 C59,23 55,27 50,27 C45,27 41,23 41,16 C41,10 44,5 50,5 Z",
        "M45,24 L55,24 L56,33 L44,33 Z",
        "M44,30 C38,31 31,33 27,37 C23,41 22,47 23,52 L26,92 L31,92 L33,60 C34,70 37,80 38,90 C36,100 34,116 34,130 C34,140 35,150 35,160 C35,170 36,180 37,188 L44,188 C45,175 45,160 45,150 C46,140 47,125 49,110 L51,110 C53,125 54,140 55,150 C55,160 55,175 56,188 L63,188 C64,180 65,170 65,160 C65,150 66,140 66,130 C66,116 64,100 62,90 C63,80 66,70 67,60 L69,92 L74,92 L77,52 C78,47 77,41 73,37 C69,33 62,31 56,30 Z",
        "M21,92 C19,95 19,101 22,103 C25,104 27,101 27,97 L27,92 Z",
        "M 79 92 C 81 95 81 101 78 103 C 75 104 73 101 73 97 L 73 92 Z",
        "M37,187 C34,189 32,192 34,194 L44,194 L44,187 Z",
        "M 63 187 C 66 189 68 192 66 194 L 56 194 L 56 187 Z",
    ]

    static let backMuscles: [Part] = [
        .init(muscle: .back, d: "M50,29 C46,31 40,34 35,37 C41,40 46,44 50,54 C54,44 59,40 65,37 C60,34 54,31 50,29 Z"),
        .init(muscle: .shoulders, d: "M34,36 C30,36 26,39 25,44 C24,47 24,50 25,52 C28,50 31,47 33,44 C34,42 35,40 37,38 Z"),
        .init(muscle: .shoulders, d: "M 66 36 C 70 36 74 39 75 44 C 76 47 76 50 75 52 C 72 50 69 47 67 44 C 66 42 65 40 63 38 Z"),
        .init(muscle: nil, d: "M25,73 C24,80 24,86 25,90 L28.5,90 C29.5,85 30.5,79 30.5,72.5 C28.5,72 26.5,72 25,73 Z"),
        .init(muscle: nil, d: "M 75 73 C 76 80 76 86 75 90 L 71.5 90 C 70.5 85 69.5 79 69.5 72.5 C 71.5 72 73.5 72 75 73 Z"),
        .init(muscle: .triceps, d: "M25,54 C24,60 24,66 25,70 C27,71 29,71 30,70 C31,64 32,58 32,52 C30,52 27,52 25,54 Z"),
        .init(muscle: .triceps, d: "M 75 54 C 76 60 76 66 75 70 C 73 71 71 71 70 70 C 69 64 68 58 68 52 C 70 52 73 52 75 54 Z"),
        .init(muscle: .back, d: "M48,57 C46,50 41,44 35,42 C34,52 35,64 40,76 C43,78 46,78 48,76 Z"),
        .init(muscle: .back, d: "M 52 57 C 54 50 59 44 65 42 C 66 52 65 64 60 76 C 57 78 54 78 52 76 Z"),
        .init(muscle: .back, d: "M46,79 C48,80 52,80 54,79 L54,88 C52,90 48,90 46,88 Z"),
        .init(muscle: .glutes, d: "M49,92 C43,90 38,93 37,100 C37,107 41,111 46,110 C48,108 49,104 49,100 Z"),
        .init(muscle: .glutes, d: "M 51 92 C 57 90 62 93 63 100 C 63 107 59 111 54 110 C 52 108 51 104 51 100 Z"),
        .init(muscle: .hamstrings, d: "M37,113 C35,121 35,131 37,139 C40,141 44,140 46,137 C47,129 48,120 47,112 C44,111 40,111 37,113 Z"),
        .init(muscle: .hamstrings, d: "M 63 113 C 65 121 65 131 63 139 C 60 141 56 140 54 137 C 53 129 52 120 53 112 C 56 111 60 111 63 113 Z"),
        .init(muscle: .calves, d: "M37,147 C35,153 35,161 37,167 C38,171 41,173 43,171 C45,165 46,155 44,147 C42,145 39,145 37,147 Z"),
        .init(muscle: .calves, d: "M 63 147 C 65 153 65 161 63 167 C 62 171 59 173 57 171 C 55 165 54 155 56 147 C 58 145 61 145 63 147 Z"),
    ]

    /// The path in a 100 × 200 box, scaled by `k` and moved by `origin`.
    static func path(_ d: String, k: CGFloat, origin: CGPoint = .zero) -> Path {
        var path = Path()
        var nums: [CGFloat] = []
        var command: Character = "M"
        func point(_ i: Int) -> CGPoint { CGPoint(x: origin.x + nums[i] * k, y: origin.y + nums[i + 1] * k) }
        func flush() {
            switch command {
            case "M": if nums.count >= 2 { path.move(to: point(0)) }
            case "L": if nums.count >= 2 { path.addLine(to: point(0)) }
            case "C": if nums.count >= 6 { path.addCurve(to: point(4), control1: point(0), control2: point(2)) }
            case "Q": if nums.count >= 4 { path.addQuadCurve(to: point(2), control: point(0)) }
            default: break
            }
            nums = []
        }
        var token = ""
        func endNumber() { if let v = Double(token) { nums.append(CGFloat(v)) }; token = "" }
        for ch in d {
            if "MLCQZ".contains(ch) {
                endNumber(); flush()
                command = ch
                if ch == "Z" { path.closeSubpath() }
            } else if ch == "," || ch == " " {
                endNumber()
            } else if ch == "-" && !token.isEmpty {
                endNumber(); token = "-"
            } else {
                token.append(ch)
            }
        }
        endNumber(); flush()
        return path
    }
}

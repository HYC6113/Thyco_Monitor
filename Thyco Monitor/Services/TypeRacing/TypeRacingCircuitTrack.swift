import SwiftUI

/// 凹字形闭环。描边和车辆位置均从同一条圆角路径计算。
struct TypeRacingCircuitTrack {
    static let hudReserveWidth: CGFloat = 92
    let trackPath: Path
    private let route: CircuitPolyline

    init(size: CGSize) {
        let inset: CGFloat = 12
        let width = max(100, size.width - inset - Self.hudReserveWidth)
        let height = max(72, size.height - 2 * inset)
        let radius = min(width, height) * 0.07
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: inset + x * width, y: inset + y * height)
        }
        let corners = [
            point(0, 0), point(0.3, 0), point(0.3, 0.4), point(0.7, 0.4),
            point(0.7, 0), point(1, 0), point(1, 1), point(0, 1)
        ]
        // 从左上角圆弧的切入点开始，最后一段直线也回到切点，避免尖角突线。
        let start = CGPoint(x: inset, y: inset + radius)
        var path = Path()
        path.move(to: start)
        for i in corners.indices {
            path.addArc(tangent1End: corners[i], tangent2End: corners[(i + 1) % corners.count], radius: radius)
        }
        path.addLine(to: start)
        trackPath = path

        // 保留原来 140 个等距采样点形成的行车路线。
        let outline = CircuitPolyline(Self.flatten(path))
        route = CircuitPolyline((0..<140).map { outline.point(at: CGFloat($0) / 140) })
    }

    func point(at phase: CGFloat) -> CGPoint {
        let fraction = phase.truncatingRemainder(dividingBy: 1)
        return route.point(at: fraction < 0 ? fraction + 1 : fraction)
    }

    /// addArc 生成三次贝塞尔曲线。用 de Casteljau 细分保持原有 0.35 pt 平坦度。
    private static func flatten(_ path: Path) -> [CGPoint] {
        var points: [CGPoint] = []
        func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }

        func appendCurve(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
            let dx = d.x - a.x
            let dy = d.y - a.y
            let length = hypot(dx, dy)
            // 四分之一圆弧的控制点投影都落在弦上。
            func deviation(_ p: CGPoint) -> CGFloat {
                abs((p.x - a.x) * dy - (p.y - a.y) * dx)
            }
            if deviation(b) + deviation(c) <= 0.35 * length {
                points.append(d)
                return
            }
            let ab = midpoint(a, b), bc = midpoint(b, c), cd = midpoint(c, d)
            let left = midpoint(ab, bc), right = midpoint(bc, cd)
            let mid = midpoint(left, right)
            appendCurve(a, ab, left, mid)
            appendCurve(mid, right, cd, d)
        }

        path.forEach { element in
            switch element {
            case .move(let p), .line(let p): points.append(p)
            case let .curve(to: end, control1: c1, control2: c2):
                if let start = points.last { appendCurve(start, c1, c2, end) }
            default: assertionFailure("Unexpected segment in rounded circuit")
            }
        }
        return points
    }
}

/// 构造时一次累计弧长，绘制两辆车时按距离二分查找线段。
private struct CircuitPolyline {
    private let points: [CGPoint]
    private let distances: [CGFloat]

    init(_ vertices: [CGPoint]) {
        points = vertices + [vertices[0]]
        var sums: [CGFloat] = [0]
        var length: CGFloat = 0
        for (a, b) in zip(vertices, points.dropFirst()) {
            length += hypot(b.x - a.x, b.y - a.y)
            sums.append(length)
        }
        distances = sums
    }

    func point(at fraction: CGFloat) -> CGPoint {
        var low = 0, high = points.count - 1
        let target = fraction * distances[high]
        while high - low > 1 {
            let mid = (low + high) / 2
            if distances[mid] < target {
                low = mid
            } else {
                high = mid
            }
        }
        let a = points[low], b = points[high]
        let length = distances[high] - distances[low]
        let t = length > 0 ? (target - distances[low]) / length : 0
        return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
}

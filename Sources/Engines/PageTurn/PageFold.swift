import CoreGraphics

enum PageTurnDirection { case forward, backward }

/// 纸在某一刻卷成什么样：一道折痕，加上绕着它卷起的半径。
struct PageFold: Equatable {
    /// 折痕的朝向，指向被掀起的一侧（单位向量）。
    var normal: CGVector
    /// 折痕的位置：`x * normal.dx + y * normal.dy == offset` 的那条线。
    var offset: CGFloat
    var radius: CGFloat
    /// 掀起程度，控制影子和高光的浓淡。
    var lift: CGFloat

    static func maxRadius(for size: CGSize) -> CGFloat { min(64, max(30, min(size.width, size.height) * 0.115)) }

    /// 纸边上的 `grab` 点此刻被拿到了 `held`，据此算出折痕。
    init(grab: CGPoint, held: CGPoint, size: CGSize) {
        var held = held
        // 左侧是书脊，纸在那里是固定的，所以被拿着的点离书脊两端都不会比纸本身更远。快翻完时放开限制，让纸离开屏幕。
        let slack = max(0, -held.x - size.width * 0.6)
        for spineY in [0, size.height] {
            let limit = hypot(grab.x, grab.y - spineY) + slack
            let distance = hypot(held.x, held.y - spineY)
            if distance > limit {
                held = CGPoint(x: held.x * limit / distance, y: spineY + (held.y - spineY) * limit / distance)
            }
        }
        let dx = grab.x - held.x
        let dy = grab.y - held.y
        let distance = hypot(dx, dy)
        guard distance > 0.01 else {
            normal = CGVector(dx: 1, dy: 0)
            offset = size.width
            radius = 0.001
            lift = 0
            return
        }
        normal = CGVector(dx: dx / distance, dy: dy / distance)
        // 刚掀起一点时卷得很紧，拉开后才成为一个饱满的圆弧。
        radius = max(0.001, min(Self.maxRadius(for: size), distance / .pi))
        offset = ((grab.x + held.x) * normal.dx + (grab.y + held.y) * normal.dy - .pi * radius) / 2
        let rising = Self.smooth(distance / (size.width * 0.25))
        let leaving = 1 - Self.smooth((-held.x - size.width * 0.95) / (size.width * 0.3))
        lift = rising * leaving
    }

    static func smooth(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }
}

/// 手指（或点按）怎样带动纸边。
struct PageGrip {
    var direction: PageTurnDirection
    var size: CGSize
    /// 捏着纸边的哪一点。
    var grab: CGPoint
    private var start: CGPoint
    /// 斜着掀的方向：捏下角时往上卷，捏上角时往下卷，捏中间时平着卷。
    private var tilt: CGFloat

    /// 翻完时纸边所在的横坐标：整张纸连同影子都离开屏幕。
    private var farX: CGFloat { -size.width * 1.25 }

    /// 点按或音量键翻页：从靠下的位置掀起。
    init(direction: PageTurnDirection, size: CGSize) {
        self.init(direction: direction, size: size, start: CGPoint(x: size.width, y: size.height * 0.86))
        grab = CGPoint(x: size.width, y: size.height * 0.86)
    }

    init(direction: PageTurnDirection, size: CGSize, start: CGPoint) {
        self.direction = direction
        self.size = size
        self.start = start
        if start.y > size.height * 0.6 {
            grab = CGPoint(x: size.width, y: size.height)
            tilt = -1
        } else if start.y < size.height * 0.25 {
            grab = CGPoint(x: size.width, y: 0)
            tilt = 1
        } else {
            grab = CGPoint(x: size.width, y: start.y)
            tilt = 0
        }
    }

    /// 还没翻时，纸边在哪里。
    var origin: CGPoint { direction == .forward ? grab : CGPoint(x: farX, y: grab.y) }
    /// 翻过去之后，纸边在哪里。
    var destination: CGPoint { direction == .forward ? CGPoint(x: farX, y: grab.y) : grab }

    /// 手指在 `point` 时，纸边应该在哪里。
    func held(at point: CGPoint) -> CGPoint {
        let width = size.width
        switch direction {
        case .forward:
            // 手指多半不会正好按在纸边上。先让纸边赶上手指，之后就贴着指尖走。
            let travelled = max(0, start.x - point.x)
            let lag = pow(1 - min(1, travelled / (width * 0.35)), 2)
            let follow: CGFloat = tilt == 0 ? 0.6 : 1
            let x = point.x + (grab.x - start.x) * lag
            let y = tilt == 0 ? grab.y + (point.y - start.y) * follow : point.y + (grab.y - start.y) * lag
            return CGPoint(x: min(width, x), y: y)
        case .backward:
            // 上一页从左边铺回来，折痕与手指同步。
            let x = min(width, -width + 2.2 * max(0, point.x - start.x))
            let progress = (x + width) / (2 * width)
            let y = grab.y + tilt * size.height * 0.1 * sin(.pi * progress) + (point.y - start.y) * 0.3 * (1 - progress)
            return CGPoint(x: x, y: y)
        }
    }
}

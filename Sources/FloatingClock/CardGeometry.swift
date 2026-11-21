import CoreGraphics

enum CardGeometry {
    static let outerRadius: CGFloat = 32
    static let timerRowRadius: CGFloat = 12
    static let inset: CGFloat = 8

    static func timerRowCornerRadius(height: CGFloat) -> CGFloat {
        min(max(0, timerRowRadius), height / 2)
    }
}

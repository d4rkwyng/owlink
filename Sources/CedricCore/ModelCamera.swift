import Foundation
import simd

/// Where the 3D viewer looks from: turning around a model that fits a
/// sphere of radius 1 at the origin, Z up as in 3D printing.
public struct ModelCamera: Equatable, Sendable {
    /// Radians around Z, and above (positive) or below the ground.
    public private(set) var yaw: Float
    public private(set) var pitch: Float
    /// 1: the whole model fits. 2: twice as large.
    public private(set) var zoom: Float = 1
    /// The point looked at.
    public private(set) var target = SIMD3<Float>(0, 0, 0)

    public static let zoomRange: ClosedRange<Float> = 0.2...50
    static let fieldOfView: Float = 30 * .pi / 180

    /// From the front, a little to the right and above.
    public init() {
        yaw = -.pi / 2 + 0.6
        pitch = 0.45
    }

    /// Unit vectors: right and up on screen, and from the target to the eye.
    var axes: (right: SIMD3<Float>, up: SIMD3<Float>, back: SIMD3<Float>) {
        let back = SIMD3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch))
        let right = SIMD3(-sin(yaw), cos(yaw), 0)
        return (right, simd_cross(back, right), back)
    }

    func distance(aspect: Float) -> Float {
        // The narrower side decides what fits, with a small margin.
        let half = tan(Self.fieldOfView / 2) * min(1, max(aspect, 0.01))
        return 1.08 / sin(atan(half)) / zoom
    }

    /// Turns the model with the pointer: `dx`, `dy` in points, y down.
    public mutating func orbit(dx: Float, dy: Float) {
        guard dx.isFinite, dy.isFinite else { return }
        yaw = remainder(yaw - dx * 0.01, 2 * .pi)
        pitch = min(max(pitch + dy * 0.01, -.pi / 2), .pi / 2)
    }

    /// Moves the model with the pointer in a view `height` points tall.
    public mutating func pan(dx: Float, dy: Float, height: Float, aspect: Float) {
        guard dx.isFinite, dy.isFinite, height > 0 else { return }
        let perPoint = 2 * distance(aspect: aspect) * tan(Self.fieldOfView / 2) / height
        let a = axes
        target += (a.up * dy - a.right * dx) * perPoint
        let away = simd_length(target)
        if away > 2 { target *= 2 / away } // never lost off screen
    }

    public mutating func magnify(by factor: Float) {
        guard factor.isFinite, factor > 0 else { return }
        zoom = min(max(zoom * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

    /// World to view, and view to clip (Metal's 0…1 depth).
    func matrices(aspect: Float) -> (view: simd_float4x4, projection: simd_float4x4) {
        let a = axes, d = distance(aspect: aspect)
        let eye = target + a.back * d
        let view = simd_float4x4(columns: (
            SIMD4(a.right.x, a.up.x, a.back.x, 0), SIMD4(a.right.y, a.up.y, a.back.y, 0), SIMD4(a.right.z, a.up.z, a.back.z, 0),
            SIMD4(-simd_dot(a.right, eye), -simd_dot(a.up, eye), -simd_dot(a.back, eye), 1)))
        // Just around the model, for the depth buffer's sake.
        let reach = simd_length(eye)
        let near = max(reach - 1.01, 0.002), far = max(reach + 1.01, near * 2)
        let f = 1 / tan(Self.fieldOfView / 2)
        let projection = simd_float4x4(columns: (
            SIMD4(f / aspect, 0, 0, 0), SIMD4(0, f, 0, 0), SIMD4(0, 0, far / (near - far), -1), SIMD4(0, 0, near * far / (near - far), 0)))
        return (view, projection)
    }
}

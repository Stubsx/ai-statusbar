import Cocoa
import ImageIO
import UniformTypeIdentifiers

/// 独立导出工具：为蓝色玻璃球绘制独立材质和正视表情。
@main
enum AppIconRenderer {
    static func context(width: Int, height: Int) -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            fatalError("Cannot create icon canvas")
        }
        context.interpolationQuality = .high
        return context
    }

    static func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL,
                                                                UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func resize(_ image: CGImage, to size: Int) -> CGImage {
        if image.width == size && image.height == size { return image }
        let canvas = context(width: size, height: size)
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        return canvas.makeImage()!
    }

    private typealias RGB = SIMD3<Double>

    private static func blend(_ base: RGB, _ tint: RGB, _ weight: Double) -> RGB {
        base + (tint - base) * min(1, max(0, weight))
    }

    private static func smooth(_ a: Double, _ b: Double, _ value: Double) -> Double {
        let t = min(1, max(0, (value - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    private static func bell(_ value: Double) -> Double {
        exp(-value * value)
    }

    /// 以球心为原点，半径为 1，向下为正。左上方主光在对侧形成青色焦散。
    private static func glass(_ x: Double, _ y: Double, _ r: Double) -> RGB {
        let white = RGB(repeating: 1)
        let ice = RGB(0.76, 0.99, 1)
        let cobalt = RGB(0.015, 0.18, 0.82)
        let depth = sqrt(max(0, 1 - r * r))
        let light = 0.42 * x + 0.9075 * y
        let across = 0.9075 * x - 0.42 * y

        // 深蓝的球心向下过渡到透亮的天蓝，玻璃边缘较深。
        var color = blend(RGB(0.055, 0.24, 0.96), RGB(0.015, 0.68, 1),
                          smooth(-0.66, 0.72, y - 0.24 * x))
        color = blend(color, RGB(0.22, 0.73, 1), 0.86 * bell((light + 0.83) / 0.39))
        color = blend(color, cobalt, 0.87 * smooth(0.57, 0.90, r))
        color = blend(color, RGB(0.04, 0.91, 1),
                      bell((light - 0.81) / 0.46) * bell(across / 0.85))
        color = blend(color, ice, 0.68 * bell((r - 0.807) / 0.15) * smooth(0.12, 0.87, light))

        let lens = r + 0.085 * across
        color = blend(color, ice, 0.9 * smooth(0.38, 0.84, light + 0.35 * across)
                      * smooth(0.43, 0.774, lens) * (1 - smooth(0.774, 0.788, lens)))

        // 内缘的全反射和窄亮边，沿球面法线改变明暗。
        color = blend(color, RGB(0.015, 0.22, 0.78), 0.8 * smooth(0.80, 0.955, r))
        color = blend(color, RGB(0.38, 0.85, 1), 0.82 * bell((depth - 0.37) / 0.088))
        color = blend(color, ice, (0.25 + 0.74 * abs(light)) * bell((depth - 0.22) / 0.068))
        color = blend(color, RGB(0.08, 0.36, 0.93), 0.65 * smooth(0.985, 1, r))

        // 弧形柔光箱的球面反射，主反光与侧光相互错开。
        let arc = light - 0.62 * across * across
        let spot = hypot((arc + 0.784) / 0.116, (across + 0.070) / 0.473)
        color = blend(color, white, 0.48 * bell(spot * 0.67))
        color = blend(color, white, (1 - smooth(0.945, 1.02, spot)) * smooth(0.59, 0.858, -arc))
        color = blend(color, white, 0.96 * bell((r - 0.893) / 0.012) * smooth(0.5, 0.885, light))
        color = blend(color, white, 0.97 * bell((r - 0.93) / 0.016) * bell((across - 0.87) / 0.13)
                      * smooth(-0.1, 0.36, -light))

        let side = smooth(0.43, 1, -across)
        color = blend(color, RGB(0.63, 0.67, 1), 0.88 * side * bell((r - 0.88) / 0.081))
        color = blend(color, white, 0.82 * side * bell((r - 0.904) / 0.012) * bell((light - 0.18) / 0.31))

        // 两枚微微前倾的白瓷色胶囊，边缘留一圈淡蓝的折射阴影。
        let dx = x - (x < 0 ? -0.255 : 0.255)
        let dy = y + 0.075
        let u = 0.99 * dx + 0.139 * dy
        let v = 0.99 * dy - 0.139 * dx
        let distance = hypot(u, max(0, abs(v) - 0.114)) - 0.118
        color = blend(color, RGB(0.01, 0.13, 0.63), 0.32 * bell((distance + 0.003) / 0.044))
        let porcelain = blend(white, RGB(0.81, 0.94, 1), 0.78 * smooth(-0.05, 0.27, v))
        return blend(color, porcelain, 1 - smooth(-0.0019, 0.0019, distance))
    }

    /// 在标准 1024px 画布内绘制 824px 圆角底板。圆角以外保持透明。
    private static func backing(size: Int) -> CGImage {
        let canvas = context(width: size, height: size)
        let center = Double(size) / 2
        let radius = center * 824 / 1024
        let bytes = canvas.data!.assumingMemoryBound(to: UInt8.self)
        for row in 0..<size {
            for col in 0..<size {
                let x = (Double(col) + 0.5 - center) / radius
                let y = (Double(row) + 0.5 - center) / radius
                let qx = max(0, abs(x) - 0.60)
                let qy = max(0, abs(y) - 0.60)
                let edge = 0.4 - pow(pow(qx, 2.4) + pow(qy, 2.4), 1 / 2.4)
                let alpha = smooth(-0.0015, 0.0015, edge)
                guard alpha > 0 else { continue }

                // 延续球体的左上方主光，投影略偏右下。
                let light = 0.42 * x + 0.9075 * y
                let across = 0.9075 * x - 0.42 * y
                let r = hypot(x, y)
                let d = hypot(x - 0.024, y - 0.064)
                let t = smooth(-1.1, 1.1, light)
                let white = RGB(repeating: 1)
                let cobalt = RGB(0.115, 0.38, 0.86)
                var color = blend(RGB(0.94, 0.99, 1), RGB(0.5, 0.76, 1), t)
                color = blend(color, RGB(0.65, 0.69, 1), 0.84 * smooth(0, 1.1, -across))
                color = blend(color, RGB(0.54, 0.97, 1), 0.86 * smooth(0.2, 1.1, across))
                color = blend(color, white, 0.36)
                color = blend(color, cobalt, 0.38 * (1 - smooth(0.70, 1.09, d)))
                color = blend(color, cobalt, 0.50 * (1 - smooth(0.73, 0.89, d)))
                color = blend(color, RGB(0.68, 1, 1), 0.82 * bell((r - 0.89) / 0.093) * smooth(0.41, 0.93, light))

                // 外缘高光向右下减弱，底边带反射光。
                let bevel = 0.052
                color = blend(color, cobalt, (0.083 + 0.14 * t) * bell((edge - 0.017) / bevel))
                color = blend(color, white, (0.82 - t * 0.52) * bell((edge - 0.019) / (0.38 * bevel)))
                color = blend(color, white, 0.39 * bell((edge - 0.054) / 0.019) * smooth(0.3, 1, light))
                let i = (row * size + col) * 4
                bytes[i] = UInt8((color.x * alpha * 255).rounded())
                bytes[i + 1] = UInt8((color.y * alpha * 255).rounded())
                bytes[i + 2] = UInt8((color.z * alpha * 255).rounded())
                bytes[i + 3] = UInt8((255 * alpha).rounded())
            }
        }
        return canvas.makeImage()!
    }

    static func render() -> CGImage {
        let scale = BallInkDrawing.bodyRadius
        guard let icon = BallInkDrawing.render(size: 1024, colorAt: { x, y, radius in
            glass(x / scale, y / scale, radius / scale)
        }) else { fatalError("Cannot render glass icon") }
        let canvas = context(width: 1024, height: 1024)
        canvas.draw(backing(size: 1024), in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
        canvas.draw(icon, in: CGRect(x: 118, y: 118, width: 788, height: 788))
        return canvas.makeImage()!
    }

    static func preview(_ image: CGImage) -> CGImage {
        let canvas = context(width: 960, height: 580)
        for column in 0..<2 {
            let origin = CGFloat(column * 480)
            canvas.setFillColor(column == 0
                ? CGColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1)
                : CGColor(red: 0.07, green: 0.09, blue: 0.14, alpha: 1))
            canvas.fill(CGRect(x: origin, y: 0, width: 480, height: 580))
            canvas.draw(image, in: CGRect(x: origin + 60, y: 184, width: 360, height: 360))
            let sizes = [16, 32, 64, 128]
            let centers: [CGFloat] = [64, 150, 252, 380]
            for (index, size) in sizes.enumerated() {
                let x = origin + centers[index] - CGFloat(size) / 2
                let y = 104 - CGFloat(size) / 2
                canvas.draw(resize(image, to: size), in: CGRect(x: x, y: y, width: CGFloat(size), height: CGFloat(size)))
            }
        }
        return canvas.makeImage()!
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            fatalError("Usage: render-app-icon <output-directory>")
        }
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let iconset = output.appendingPathComponent("AppIcon.iconset", isDirectory: true)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        let master = render()
        try write(master, to: output.appendingPathComponent("AppIcon-1024.png"))
        for size in [16, 32, 64, 128, 256, 512] {
            for scale in [1, 2] {
                let suffix = scale == 1 ? "" : "@2x"
                try write(resize(master, to: size * scale),
                          to: iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
            }
        }
        try write(preview(master), to: output.appendingPathComponent("preview.png"))
        print("Rendered blue-glass app icon and 12 size variants")
    }
}

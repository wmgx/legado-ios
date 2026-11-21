import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

enum ReaderPaper: String, CaseIterable {
    case none, rice, kraft, parchment, night, photo

    var title: String {
        switch self {
        case .none: "无"
        case .rice: "宣纸"
        case .kraft: "牛皮纸"
        case .parchment: "羊皮纸"
        case .night: "夜幕"
        case .photo: "自定义"
        }
    }

    var tint: UIColor? {
        switch self {
        case .rice: UIColor(hex: 0xFFFFFF)
        case .kraft: UIColor(hex: 0xC79965)
        case .parchment: UIColor(hex: 0xE2CB9E)
        case .night: UIColor(hex: 0x151821)
        default: nil
        }
    }
}

@MainActor
enum ReaderPaperTiles {
    private static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private static var images: [String: UIImage] = [:]

    static func image(for paper: ReaderPaper, theme: ReaderStylePreset) -> UIImage? {
        guard let tint = paper.tint else { return nil }
        let key = "reader-paper-v1-\(paper.rawValue)-\(theme.id)"
        if let image = images[key] { return image }
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(key + ".png")
        if let image = UIImage(contentsOfFile: url.path) {
            images[key] = image
            return image
        }

        let size = CGRect(x: 0, y: 0, width: 256, height: 256)
        let random = CIFilter.randomGenerator().outputImage?.cropped(to: size)
        guard let random else { return nil }
        // Blur across repeated edges so the tile has no boundary seam.
        let tile = CIFilter.affineTile()
        tile.inputImage = random
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = tile.outputImage
        blur.radius = paper == .rice ? 0.7 : paper == .kraft ? 1.5 : 2.5

        let base = CIColor(color: theme.background)
        let pigment = CIColor(color: tint)
        let mix: CGFloat = theme.isDark ? 0.08 : 0.16
        let matrix = CIFilter.colorMatrix()
        let noise = CIVector(x: 0.017, y: 0.017, z: 0.017, w: 0)
        matrix.inputImage = blur.outputImage
        matrix.rVector = noise
        matrix.gVector = noise
        matrix.bVector = noise
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        matrix.biasVector = CIVector(
            x: base.red * (1 - mix) + pigment.red * mix - 0.0255,
            y: base.green * (1 - mix) + pigment.green * mix - 0.0255,
            z: base.blue * (1 - mix) + pigment.blue * mix - 0.0255, w: 1
        )
        guard let output = matrix.outputImage,
              let bitmap = context.createCGImage(output, from: size) else { return nil }
        let image = UIImage(cgImage: bitmap)
        images[key] = image
        try? image.pngData()?.write(to: url, options: .atomic)
        return image
    }
}

@MainActor
struct ReaderPhotoBackground {
    let image: UIImage
    let foreground: UIColor

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let context = CIContext(options: [.workingColorSpace: sRGB])
    private static let averageContext = CIContext()

    init?(_ photo: UIImage) {
        guard let bitmap = photo.cgImage else { return nil }
        let source = CIImage(cgImage: bitmap)
        let scaled = source.transformed(by: CGAffineTransform(
            scaleX: 32 / source.extent.width, y: 32 / source.extent.height
        ))
        let average = CIFilter.areaAverage()
        average.inputImage = scaled
        average.extent = scaled.extent
        guard let sample = average.outputImage else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        Self.averageContext.render(sample, toBitmap: &rgba, rowBytes: 4,
                            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                            format: .RGBA8, colorSpace: Self.sRGB)
        let luminance = UIColor(red: CGFloat(rgba[0]) / 255, green: CGFloat(rgba[1]) / 255,
                                blue: CGFloat(rgba[2]) / 255, alpha: 1).readerLuminance
        let light = luminance > 0.6
        let foreground = UIColor(hex: light ? 0x1A1A1A : 0xE6E6E6)
        let veil = CIFilter.colorMatrix()
        veil.inputImage = source
        veil.rVector = CIVector(x: 0.85, y: 0, z: 0, w: 0)
        veil.gVector = CIVector(x: 0, y: 0.85, z: 0, w: 0)
        veil.bVector = CIVector(x: 0, y: 0, z: 0.85, w: 0)
        let bias: CGFloat = light ? 0 : 0.15
        veil.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)

        // Bound every pixel, including highlights or shadows hidden by the average.
        let limit = CIFilter.colorClamp()
        limit.inputImage = veil.outputImage
        limit.minComponents = CIVector(x: light ? 0.54 : 0, y: light ? 0.54 : 0, z: light ? 0.54 : 0, w: 0)
        limit.maxComponents = CIVector(x: light ? 1 : 0.39, y: light ? 1 : 0.39, z: light ? 1 : 0.39, w: 1)
        let bound = UIColor(white: light ? 137.0 / 255 : 100.0 / 255, alpha: 1).readerLuminance
        assert((max(bound, foreground.readerLuminance) + 0.05) / (min(bound, foreground.readerLuminance) + 0.05) >= 4.5)
        guard let output = limit.outputImage,
              let result = Self.context.createCGImage(output, from: source.extent, format: .RGBA8, colorSpace: Self.sRGB)
        else { return nil }
        self.image = UIImage(cgImage: result)
        self.foreground = foreground
    }
}

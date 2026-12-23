import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// A theme-aware sign-in QR code with an inset logo.
struct BrandQRCodeView: View {
  /// The URL the QR encodes (the activation link to open on a phone).
  let payload: String
  /// Asset catalog name of the brand logo to inset (e.g. `"twitch-logo"`).
  let logoName: String
  var logoRenderingMode: Image.TemplateRenderingMode? = nil
  /// Color applied to the dark QR modules, matching the inset logo's brand
  /// color (e.g. Twitch purple, YouTube red). Defaults to black.
  var moduleColor: Color = .black
  /// Optional contrasting surface paired with `moduleColor` from the palette.
  var backgroundColor: Color?
  /// Side length of the QR image inside the card.
  var size: CGFloat = 500

  @Environment(\.themePalette) private var palette

  /// Theme surface painted behind the code (and as the QR's own background),
  /// so the card respects the active theme instead of always being white.
  private var surface: Color { backgroundColor ?? palette.cardOpaqueSurface }

  var body: some View {
    qrContent
      .frame(width: size, height: size)
      .padding(40)
      .background(surface, in: RoundedRectangle(cornerRadius: 44))
      .overlay {
        RoundedRectangle(cornerRadius: 44)
          .strokeBorder(palette.cardOpaqueBorder, lineWidth: 1)
      }
  }

  @ViewBuilder
  private var qrContent: some View {
    if let image = Self.makeQRCode(from: payload, moduleColor: moduleColor, backgroundColor: surface) {
      Image(uiImage: image)
        .interpolation(.none)
        .resizable()
        .scaledToFit()
        .overlay {
          Image(logoName)
            .renderingMode(logoRenderingMode)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .foregroundStyle(moduleColor)
            .frame(width: size * 0.2, height: size * 0.2)
            .padding(size * 0.03)
            .background(surface)
        }
    } else {
      RoundedRectangle(cornerRadius: 16)
        .fill(Color.primary.opacity(0.05))
        .overlay(ProgressView())
    }
  }

  // MARK: - QR generation

  private static let ciContext = CIContext()

  static func makeQRCode(
    from string: String,
    moduleColor: Color = .black,
    backgroundColor: Color = .white
  ) -> UIImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(string.utf8)
    filter.correctionLevel = "H"

    guard let output = filter.outputImage else { return nil }

    let falseColor = CIFilter.falseColor()
    falseColor.inputImage = output
    falseColor.color0 = CIColor(color: UIColor(moduleColor))
    falseColor.color1 = CIColor(color: UIColor(backgroundColor))

    guard let tinted = falseColor.outputImage else { return nil }
    let scaled = tinted.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
    guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
    return UIImage(cgImage: cgImage)
  }
}

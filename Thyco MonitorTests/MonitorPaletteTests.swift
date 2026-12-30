import SwiftUI
import Testing
@testable import Thyco_Monitor

@MainActor
struct MonitorPaletteTests {
    @Test(arguments: [ColorScheme.light, .dark], AppLanguage.allCases)
    func footerSurfacesMatchOpaqueCard(_ scheme: ColorScheme, _ language: AppLanguage) throws {
        let model = SystemMonitorViewModel(isPreview: true)
        model.appLanguage = language
        model.chargingPowerDisplay = "140"
        let content = VStack(spacing: 0) {
            MonitorCard(colorScheme: scheme) { Color.clear }
            PanelFooterRow(viewModel: model, strings: MonitorStrings(language: language))
        }
        .frame(width: MonitorPanelLayout.panelWidth - 2 * MonitorPanelLayout.inset, height: 80)
        .environment(\.colorScheme, scheme)

        // 在透明画布上比较实色区域，避开文字、圆角和阴影边缘。
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        let footerY = bitmap.pixelsHigh - Int(MonitorPanelLayout.footerHeight)
        let card = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: 40))
        #expect(card.alphaComponent == 1)
        let selectionX = language == .chs ? 43 : 121
        #expect(bitmap.colorAt(x: selectionX, y: footerY - 12) == card)
        #expect(bitmap.colorAt(x: bitmap.pixelsWide - 82, y: footerY - 14) == card)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func panelAndMenuHaveOpaqueInteriors(_ scheme: ColorScheme) throws {
        let content = HStack(spacing: 0) {
            PanelChromeBackground()
            Color.clear.floatingMenuChrome(colorScheme: scheme)
        }
        .frame(width: 160, height: 60)
        .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        #expect(bitmap.colorAt(x: 40, y: 30)?.alphaComponent == 1)
        #expect(bitmap.colorAt(x: 120, y: 30)?.alphaComponent == 1)
        #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func memoryPressureUsesDistinctTrafficLightColors(_ scheme: ColorScheme) throws {
        let palette = MonitorPalette.of(scheme)
        let normal = palette.memoryPressureColor(.normal)
        let warning = palette.memoryPressureColor(.warn)
        let critical = palette.memoryPressureColor(.critical)

        // 验证色相，避免改主题时三档同色，同时允许微调亮度。
        func hue(_ color: Color) throws -> CGFloat {
            let rgb = try #require(NSColor(color).usingColorSpace(.sRGB))
            #expect(rgb.alphaComponent == 1)
            #expect(rgb.saturationComponent > 0.5)
            return rgb.hueComponent * 360
        }
        let red = try hue(critical)
        #expect(red <= 15 || red >= 345)
        #expect(try (42...65).contains(hue(warning)))
        #expect(try (100...155).contains(hue(normal)))
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func downloadMatchesChargingGreen(_ scheme: ColorScheme) {
        let palette = MonitorPalette.of(scheme)
        #expect(palette.download == palette.statusGreen)
        #expect(palette.download == palette.batteryColor(level: 87, charging: true))
        #expect(palette.upload != palette.download)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func lowBatteryTakesPriorityOverCharging(_ scheme: ColorScheme) {
        let palette = MonitorPalette.of(scheme)
        for charging in [false, true] {
            let standard = charging ? palette.memoryPressureColor(.normal) : nil
            #expect(palette.batteryColor(level: nil, charging: charging) == standard)
            for level in 0...100 {
                let expected = level <= 20 ? palette.memoryPressureColor(.critical) : standard
                #expect(palette.batteryColor(level: level, charging: charging) == expected)
            }
        }
    }
}

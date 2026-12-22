import AppKit
import Testing
@testable import Thyco_Monitor

@Suite
struct WindowLayoutTests {
    @Test func companionStaysLeftWhenThereIsRoom() {
        let screen = NSRect(x: 0, y: 0, width: 1_600, height: 900)
        let monitor = NSRect(x: 900, y: 200, width: 437, height: 520)
        let companion = TypeRacingWindowLayout.frameToLeft(of: monitor, on: screen)

        #expect(companion.maxX == monitor.minX - TypeRacingWindowLayout.gapBesideMonitorPanel)
        #expect(companion.minY >= screen.minY + 8)
        #expect(companion.maxY <= screen.maxY - 8)
    }

    @Test func companionFlipsToRightWhenLeftSideWouldOverlap() {
        let screen = NSRect(x: 0, y: 0, width: 1_600, height: 900)
        let monitor = NSRect(x: 300, y: 200, width: 437, height: 520)
        let companion = TypeRacingWindowLayout.frameToLeft(of: monitor, on: screen)

        #expect(companion.minX == monitor.maxX + TypeRacingWindowLayout.gapBesideMonitorPanel)
        #expect(!companion.intersects(monitor))
    }
}

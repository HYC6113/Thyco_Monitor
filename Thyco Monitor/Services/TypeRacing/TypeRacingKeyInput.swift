import AppKit

/// 将物理按键映射为游戏字符，避免中文输入法把候选字当作输入。
/// 字母键受 Shift / Caps Lock 影响；数字和标点只看 Shift，对应美式键盘上的符号。
enum TypeRacingKeyInput {
    /// Command/Control 组合是系统或应用快捷键，不能按物理字符送进游戏。
    static func isShortcutEvent(_ event: NSEvent) -> Bool {
        !event.modifierFlags.intersection([.command, .control]).isEmpty
    }

    // 美式键盘的物理键码不按字母顺序排列。只列可输入的键，保留其他按键的原生处理。
    private static let letters: [UInt16: Character] = [
        0x00: "a", 0x01: "s", 0x02: "d", 0x03: "f", 0x04: "h", 0x05: "g",
        0x06: "z", 0x07: "x", 0x08: "c", 0x09: "v", 0x0B: "b", 0x0C: "q",
        0x0D: "w", 0x0E: "e", 0x0F: "r", 0x10: "y", 0x11: "t", 0x1F: "o",
        0x20: "u", 0x22: "i", 0x23: "p", 0x25: "l", 0x26: "j", 0x28: "k",
        0x2D: "n", 0x2E: "m"
    ]
    private static let symbols: [UInt16: (plain: Character, shifted: Character)] = [
        0x12: ("1", "!"), 0x13: ("2", "@"), 0x14: ("3", "#"), 0x15: ("4", "$"),
        0x16: ("6", "^"), 0x17: ("5", "%"), 0x18: ("=", "+"), 0x19: ("9", "("),
        0x1A: ("7", "&"), 0x1B: ("-", "_"), 0x1C: ("8", "*"), 0x1D: ("0", ")"),
        0x1E: ("]", "}"), 0x21: ("[", "{"), 0x27: ("'", "\""), 0x29: (";", ":"),
        0x2A: ("\\", "|"), 0x2B: (",", "<"), 0x2C: ("/", "?"), 0x2F: (".", ">"),
        0x31: (" ", " "), 0x32: ("`", "~")
    ]

    static func character(from event: NSEvent) -> Character? {
        let shift = event.modifierFlags.contains(.shift)
        if let letter = letters[event.keyCode] {
            let upper = shift != event.modifierFlags.contains(.capsLock)
            return upper ? letter.uppercased().first : letter
        }
        guard let pair = symbols[event.keyCode] else { return nil }
        return shift ? pair.shifted : pair.plain
    }

    static func normalizedGameCharacter(from event: NSEvent) -> Character? {
        guard let raw = character(from: event) else { return nil }
        return TypeRacingTextFactory.normalizedInput(raw)
    }
}

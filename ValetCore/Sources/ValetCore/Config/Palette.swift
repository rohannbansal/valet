/// The approved design colours, as "#rrggbb", for light and dark appearance.
public struct Palette: Sendable, Equatable {
    /// `glow` is the warm light of a spotlight card.
    public var background, card, sidebar, hairline, chip, text, secondaryText, mutedText, neutral, onNeutral, primary, onPrimary, tag, glow: String

    public init(background: String, card: String, sidebar: String, hairline: String, chip: String, text: String,
                secondaryText: String, mutedText: String, neutral: String, onNeutral: String, primary: String, onPrimary: String,
                tag: String, glow: String) {
        self.background = background
        self.card = card
        self.sidebar = sidebar
        self.hairline = hairline
        self.chip = chip
        self.text = text
        self.secondaryText = secondaryText
        self.mutedText = mutedText
        self.neutral = neutral
        self.onNeutral = onNeutral
        self.primary = primary
        self.onPrimary = onPrimary
        self.tag = tag
        self.glow = glow
    }

    public static let light = Palette(
        background: "#f7f1e8", card: "#ffffff", sidebar: "#f1e9dc", hairline: "#e1dcd3", chip: "#cccac7",
        text: "#1c1b1a", secondaryText: "#4a4741", mutedText: "#5c5952",
        neutral: "#4a4741", onNeutral: "#ffffff", primary: "#896b57", onPrimary: "#fffaf4", tag: "#684d07", glow: "#c98a3a")

    public static let dark = Palette(
        background: "#1d1d1f", card: "#262628", sidebar: "#19191b", hairline: "#3a3a3d", chip: "#56565b",
        text: "#dcd9d3", secondaryText: "#bab7b1", mutedText: "#9a9791",
        neutral: "#d6d3cd", onNeutral: "#1d1d1f", primary: "#e9e4dc", onPrimary: "#1d1d1f", tag: "#d2a764", glow: "#d2a764")

    /// The brighter dark, chosen by the high-contrast setting.
    public static let darkHighContrast = Palette(
        background: "#0e0e0f", card: "#1a1a1b", sidebar: "#131314", hairline: "#343436", chip: "#5a5a5d",
        text: "#f7f5f1", secondaryText: "#dddad4", mutedText: "#b3b1ac",
        neutral: "#f7f5f1", onNeutral: "#1c1b1a", primary: "#f7f5f1", onPrimary: "#0e0e0f", tag: "#e6b56c", glow: "#e6b56c")
}

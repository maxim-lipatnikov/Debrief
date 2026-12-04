import AppKit

/// The menu bar icon: the wave, with a badge for what is going on.
/// Inlined SVG, so the icon needs no resource lookup and also works from a
/// bare `swift run` binary.
enum MenuBarIcon {
    case idle, recording, processing, failed

    @MainActor var image: NSImage? { Self.images[self] ?? nil }

    @MainActor private static let images: [MenuBarIcon: NSImage?] = [
        .idle: load(idleSVG), .recording: load(recordingSVG),
        .processing: load(processingSVG), .failed: load(failedSVG),
    ]

    private static func load(_ svg: String) -> NSImage? {
        guard let image = NSImage(data: Data(svg.utf8)) else { return nil }
        // Menu bar status icons are nominally 18pt tall; black on clear,
        // tinted by macOS for light and dark menu bars.
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }

    private static let idleSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="9 12 88 88"><defs></defs><g stroke="#000" stroke-width="7" stroke-linecap="round" fill="none"><line x1="15.50" y1="42" x2="15.50" y2="58"/><line x1="27.00" y1="32" x2="27.00" y2="68"/><line x1="38.50" y1="37" x2="38.50" y2="63"/><line x1="50.00" y1="21" x2="50.00" y2="79"/><line x1="61.50" y1="30" x2="61.50" y2="70"/><line x1="73.00" y1="25" x2="73.00" y2="75"/><line x1="84.50" y1="42" x2="84.50" y2="58"/></g></svg>
        """

    private static let recordingSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="9 12 88 88"><defs><clipPath id="k0"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M59 76 A21 21 0 1 0 101 76 A21 21 0 1 0 59 76 Z"/></clipPath></defs><g clip-path="url(#k0)"><g stroke="#000" stroke-width="7" stroke-linecap="round" fill="none"><line x1="15.50" y1="42" x2="15.50" y2="58"/><line x1="27.00" y1="32" x2="27.00" y2="68"/><line x1="38.50" y1="37" x2="38.50" y2="63"/><line x1="50.00" y1="21" x2="50.00" y2="79"/><line x1="61.50" y1="30" x2="61.50" y2="70"/><line x1="73.00" y1="25" x2="73.00" y2="75"/><line x1="84.50" y1="42" x2="84.50" y2="58"/></g></g><path fill="#000" d="M64 76 A16 16 0 1 0 96 76 A16 16 0 1 0 64 76 Z"/></svg>
        """

    private static let processingSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="9 12 88 88"><defs><clipPath id="k0"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M59 76 A21 21 0 1 0 101 76 A21 21 0 1 0 59 76 Z"/></clipPath><clipPath id="b0"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M78.300 67.000 L78.300 76.000 A1.7 1.7 0 0 0 81.700 76.000 L81.700 67.000 A1.7 1.7 0 0 0 78.300 67.000 Z"/></clipPath><clipPath id="b1"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M79.057 77.414 L85.057 81.414 A1.7 1.7 0 0 0 86.943 78.586 L80.943 74.586 A1.7 1.7 0 0 0 79.057 77.414 Z"/></clipPath></defs><g clip-path="url(#k0)"><g stroke="#000" stroke-width="7" stroke-linecap="round" fill="none"><line x1="15.50" y1="42" x2="15.50" y2="58"/><line x1="27.00" y1="32" x2="27.00" y2="68"/><line x1="38.50" y1="37" x2="38.50" y2="63"/><line x1="50.00" y1="21" x2="50.00" y2="79"/><line x1="61.50" y1="30" x2="61.50" y2="70"/><line x1="73.00" y1="25" x2="73.00" y2="75"/><line x1="84.50" y1="42" x2="84.50" y2="58"/></g></g><g clip-path="url(#b1)"><g clip-path="url(#b0)"><path fill="#000" d="M64 76 A16 16 0 1 0 96 76 A16 16 0 1 0 64 76 Z"/></g></g></svg>
        """

    private static let failedSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="9 12 88 88"><defs><clipPath id="k0"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M59 76 A21 21 0 1 0 101 76 A21 21 0 1 0 59 76 Z"/></clipPath><clipPath id="b0"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M77.500 67.500 L77.500 78.000 A2.5 2.5 0 0 0 82.500 78.000 L82.500 67.500 A2.5 2.5 0 0 0 77.500 67.500 Z"/></clipPath><clipPath id="b1"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M77 84.5 A3 3 0 1 0 83 84.5 A3 3 0 1 0 77 84.5 Z"/></clipPath></defs><g clip-path="url(#k0)"><g stroke="#000" stroke-width="7" stroke-linecap="round" fill="none"><line x1="15.50" y1="42" x2="15.50" y2="58"/><line x1="27.00" y1="32" x2="27.00" y2="68"/><line x1="38.50" y1="37" x2="38.50" y2="63"/><line x1="50.00" y1="21" x2="50.00" y2="79"/><line x1="61.50" y1="30" x2="61.50" y2="70"/><line x1="73.00" y1="25" x2="73.00" y2="75"/><line x1="84.50" y1="42" x2="84.50" y2="58"/></g></g><g clip-path="url(#b1)"><g clip-path="url(#b0)"><path fill="#000" d="M64 76 A16 16 0 1 0 96 76 A16 16 0 1 0 64 76 Z"/></g></g></svg>
        """
}

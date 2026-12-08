import AppKit

/// The menu bar icon: the wave, with a badge for what is going on. Muted
/// flattens the wave to dots under the recording badge.
/// Inlined SVG, so the icon needs no resource lookup and also works from a
/// bare `swift run` binary. Source: the Debrief menu bar states pack (v2).
enum MenuBarIcon {
    case idle, recording, muted, processing, failed

    @MainActor var image: NSImage? { Self.images[self] ?? nil }

    @MainActor private static let images: [MenuBarIcon: NSImage?] = [
        .idle: load(idleSVG), .recording: load(recordingSVG), .muted: load(mutedSVG),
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
        <svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="10 6 88 88"><defs></defs><g stroke="#000" stroke-width="7" stroke-linecap="round" fill="none"><line x1="15.50" y1="42" x2="15.50" y2="58"/><line x1="27.00" y1="32" x2="27.00" y2="68"/><line x1="38.50" y1="37" x2="38.50" y2="63"/><line x1="50.00" y1="21" x2="50.00" y2="79"/><line x1="61.50" y1="30" x2="61.50" y2="70"/><line x1="73.00" y1="25" x2="73.00" y2="75"/><line x1="84.50" y1="42" x2="84.50" y2="58"/></g></svg>
        """

    private static let recordingSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="10 6 88 88"><defs><clipPath id="k0"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M65.9375 69.5 A17.0625 17.0625 0 1 0 100.0625 69.5 A17.0625 17.0625 0 1 0 65.9375 69.5 Z"/></clipPath></defs><g clip-path="url(#k0)"><g stroke="#000" stroke-width="7" stroke-linecap="round" fill="none"><line x1="15.50" y1="42" x2="15.50" y2="58"/><line x1="27.00" y1="32" x2="27.00" y2="68"/><line x1="38.50" y1="37" x2="38.50" y2="63"/><line x1="50.00" y1="21" x2="50.00" y2="79"/><line x1="61.50" y1="30" x2="61.50" y2="70"/><line x1="73.00" y1="25" x2="73.00" y2="75"/><line x1="84.50" y1="42" x2="84.50" y2="58"/></g></g><path fill="#000" d="M70 69.5 A13 13 0 1 0 96 69.5 A13 13 0 1 0 70 69.5 Z"/></svg>
        """

    private static let mutedSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="10 6 88 88"><defs><clipPath id="k0"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M65.9375 69.5 A17.0625 17.0625 0 1 0 100.0625 69.5 A17.0625 17.0625 0 1 0 65.9375 69.5 Z"/></clipPath></defs><g clip-path="url(#k0)"><g><circle cx="15.50" cy="50" r="3.5" fill="#000"/><circle cx="27.00" cy="50" r="3.5" fill="#000"/><circle cx="38.50" cy="50" r="3.5" fill="#000"/><circle cx="50.00" cy="50" r="3.5" fill="#000"/><circle cx="61.50" cy="50" r="3.5" fill="#000"/><circle cx="73.00" cy="50" r="3.5" fill="#000"/><circle cx="84.50" cy="50" r="3.5" fill="#000"/></g></g><path fill="#000" d="M70 69.5 A13 13 0 1 0 96 69.5 A13 13 0 1 0 70 69.5 Z"/></svg>
        """

    private static let processingSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="10 6 88 88"><defs><clipPath id="k0"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M65.9375 69.5 A17.0625 17.0625 0 1 0 100.0625 69.5 A17.0625 17.0625 0 1 0 65.9375 69.5 Z"/></clipPath><clipPath id="b0"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M81.619 62.188 L81.619 69.500 A1.3812499999999999 1.3812499999999999 0 0 0 84.381 69.500 L84.381 62.188 A1.3812499999999999 1.3812499999999999 0 0 0 81.619 62.188 Z"/></clipPath><clipPath id="b1"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M82.234 70.649 L87.109 73.899 A1.3812499999999999 1.3812499999999999 0 0 0 88.641 71.601 L83.766 68.351 A1.3812499999999999 1.3812499999999999 0 0 0 82.234 70.649 Z"/></clipPath></defs><g clip-path="url(#k0)"><g stroke="#000" stroke-width="7" stroke-linecap="round" fill="none"><line x1="15.50" y1="42" x2="15.50" y2="58"/><line x1="27.00" y1="32" x2="27.00" y2="68"/><line x1="38.50" y1="37" x2="38.50" y2="63"/><line x1="50.00" y1="21" x2="50.00" y2="79"/><line x1="61.50" y1="30" x2="61.50" y2="70"/><line x1="73.00" y1="25" x2="73.00" y2="75"/><line x1="84.50" y1="42" x2="84.50" y2="58"/></g></g><g clip-path="url(#b1)"><g clip-path="url(#b0)"><path fill="#000" d="M70 69.5 A13 13 0 1 0 96 69.5 A13 13 0 1 0 70 69.5 Z"/></g></g></svg>
        """

    private static let failedSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="10 6 88 88"><defs><clipPath id="k0"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M65.9375 69.5 A17.0625 17.0625 0 1 0 100.0625 69.5 A17.0625 17.0625 0 1 0 65.9375 69.5 Z"/></clipPath><clipPath id="b0"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M80.969 62.594 L80.969 71.125 A2.03125 2.03125 0 0 0 85.031 71.125 L85.031 62.594 A2.03125 2.03125 0 0 0 80.969 62.594 Z"/></clipPath><clipPath id="b1"><path clip-rule="evenodd" d="M0 0 H120 V120 H0 Z M80.5625 76.40625 A2.4375 2.4375 0 1 0 85.4375 76.40625 A2.4375 2.4375 0 1 0 80.5625 76.40625 Z"/></clipPath></defs><g clip-path="url(#k0)"><g stroke="#000" stroke-width="7" stroke-linecap="round" fill="none"><line x1="15.50" y1="42" x2="15.50" y2="58"/><line x1="27.00" y1="32" x2="27.00" y2="68"/><line x1="38.50" y1="37" x2="38.50" y2="63"/><line x1="50.00" y1="21" x2="50.00" y2="79"/><line x1="61.50" y1="30" x2="61.50" y2="70"/><line x1="73.00" y1="25" x2="73.00" y2="75"/><line x1="84.50" y1="42" x2="84.50" y2="58"/></g></g><g clip-path="url(#b1)"><g clip-path="url(#b0)"><path fill="#000" d="M70 69.5 A13 13 0 1 0 96 69.5 A13 13 0 1 0 70 69.5 Z"/></g></g></svg>
        """
}

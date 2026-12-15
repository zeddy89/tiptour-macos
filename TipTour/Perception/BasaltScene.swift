import AppKit
import ApplicationServices
import ImageIO
import UniformTypeIdentifiers

/// One local snapshot. Screen coordinates are AppKit points until normalized to top-left origin.
nonisolated struct BasaltScene {
    let pid: pid_t
    let frame: CGRect
    let captured: Date
    let detected: Date
    let thumbnail: [UInt8]
    let change: CGRect?
    let changedAt: Date?
    let focus: String
    let targets: [LocalPerceptionTargetCache.SnapshotTarget]
    var image: CGImage?

    func matches(_ currentPID: pid_t, cursor: CGPoint, at date: Date) -> Bool {
        pid == currentPID && frame.contains(cursor) && date.timeIntervalSince(captured) < 1.1
    }

    static let width = 120, height = 80

    static func thumbnail(of image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    static func changes(from previous: [UInt8], to current: [UInt8]) -> CGRect? {
        guard previous.count == current.count else { return nil }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for i in current.indices where abs(Int(current[i]) - Int(previous[i])) >= 12 {
            minX = min(minX, i % width)
            maxX = max(maxX, i % width)
            minY = min(minY, i / width)
            maxY = max(maxY, i / width)
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: CGFloat(minX) / CGFloat(width), y: CGFloat(minY) / CGFloat(height),
                      width: CGFloat(maxX - minX + 1) / CGFloat(width),
                      height: CGFloat(maxY - minY + 1) / CGFloat(height))
    }

    /// Never read field contents or selected text. Slow applications shouldn't block the UI thread.
    static func focusDescription(pid: pid_t) -> String {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.05)
        func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
            return value
        }
        func element(_ key: String) -> AXUIElement? {
            guard let result = read(application, key), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
            let node = result as! AXUIElement
            AXUIElementSetMessagingTimeout(node, 0.05)
            return node
        }
        var facts = [String]()
        if let window = element(kAXFocusedWindowAttribute), let title = read(window, kAXTitleAttribute) as? String {
            facts.append("window=\(title.prefix(80))")
        }
        if let field = element(kAXFocusedUIElementAttribute), let role = read(field, kAXRoleAttribute) as? String {
            facts.append("focus=\(role.prefix(36))")
            if let value = read(field, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
                var range = CFRange()
                if AXValueGetValue(value as! AXValue, .cfRange, &range), range.length > 0 {
                    facts.append("selected=\(range.length) chars")
                }
            }
        }
        return facts.joined(separator: " ").components(separatedBy: .newlines).joined(separator: " ")
    }

    private static func box(_ r: CGRect) -> [Int] {
        [r.minY, r.minX, r.maxY, r.maxX].map { Int(($0 * 1000).rounded()) }
    }

    func context(app: String, cursor: CGPoint, previous: String?, includeCrop: Bool) -> BasaltContext {
        let x = (cursor.x - frame.minX) / frame.width
        let y = (frame.maxY - cursor.y) / frame.height
        var summary = "app=\(app) \(focus) cursor(y,x)=\(Int(y * 1000)),\(Int(x * 1000))"
        if let change, let changedAt, Date().timeIntervalSince(changedAt) < 4 {
            summary += " changed=\(Self.box(change))"
        }
        if let previous { summary += " last=\(previous.prefix(90))" }
        guard includeCrop, let image else { return BasaltContext(summary: summary) }
        let area = CGRect(x: x - 0.22, y: y - 0.25, width: 0.44, height: 0.50)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let rect = area.applying(CGAffineTransform(scaleX: CGFloat(image.width), y: CGFloat(image.height))).integral
        guard let crop = image.cropping(to: rect) else { return BasaltContext(summary: summary) }
        let scale = min(1, 704 / max(rect.width, rect.height))
        let w = max(1, Int(rect.width * scale)), h = max(1, Int(rect.height * scale))
        let data = NSMutableData()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return BasaltContext(summary: summary) }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let resized = ctx.makeImage() else { return BasaltContext(summary: summary) }
        CGImageDestinationAddImage(dest, resized, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return BasaltContext(summary: summary) }
        return BasaltContext(summary: summary + " image crop=\(Self.box(area))", jpeg: data as Data)
    }
}

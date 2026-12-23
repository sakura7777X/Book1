import CoreText
import UIKit
import UniformTypeIdentifiers

/// 一款可选的正文字体。
struct ReaderFont: Hashable, Identifiable, Sendable {
    var id: String
    var displayName: String
    /// CoreText 使用的字体名。
    var postScriptName: String
    /// 网页（EPUB）使用的字体族名。
    var familyName: String
    /// 用户导入或随 App 打包的字体文件；系统字体为 nil。
    var fileURL: URL?
    /// 随 App 打包的字体不能删除。
    var isBundled = false

    var isImported: Bool { fileURL != nil && !isBundled }

    static let pingFang = ReaderFont(id: "system.pingfang", displayName: "苹方", postScriptName: "PingFangSC-Regular", familyName: "PingFang SC")
    static let songti = ReaderFont(id: "system.songti", displayName: "宋体", postScriptName: "STSongti-SC-Regular", familyName: "Songti SC")
    static let kaiti = ReaderFont(id: "system.kaiti", displayName: "楷体", postScriptName: "STKaitiSC-Regular", familyName: "Kaiti SC")
    static let systemFonts = [pingFang, songti, kaiti]
}

enum FontImportError: LocalizedError {
    case notAFont(String)
    case alreadyImported(String)
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case let .notAFont(name): return "“\(name)”不是可用的字体文件，请选择 .ttf 或 .otf。"
        case let .alreadyImported(name): return "“\(name)”已经导入过了。"
        case let .downloadFailed(name): return "“\(name)”没能下载下来，请检查网络后再试。"
        }
    }
}

/// 字体登记处：系统字体、随包字体与用户导入的字体都在这里查。
@MainActor
final class FontRegistry: ObservableObject {
    @Published private(set) var importedFonts: [ReaderFont] = []
    private(set) var bundledFonts: [ReaderFont] = []

    static let supportedTypes: [UTType] = [.font]
    nonisolated static let supportedExtensions: Set<String> = ["ttf", "otf", "ttc"]

    private let directory: URL

    init(directory: URL = AppPaths.fonts, bundledDirectory: URL? = Bundle.main.url(forResource: "Fonts", withExtension: nil)) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        bundledFonts = Self.fontFiles(in: bundledDirectory).compactMap { Self.register($0, bundled: true) }
        importedFonts = Self.fontFiles(in: directory).compactMap { Self.register($0, bundled: false) }
    }

    var allFonts: [ReaderFont] { ReaderFont.systemFonts + bundledFonts + importedFonts }

    func font(id: String) -> ReaderFont {
        allFonts.first { $0.id == id } ?? .pingFang
    }

    /// 找不到字体时回退到苹方，绝不会返回空。
    func uiFont(id: String, size: CGFloat) -> UIFont {
        Self.uiFont(for: font(id: id), size: size)
    }

    nonisolated static func uiFont(for font: ReaderFont, size: CGFloat) -> UIFont {
        UIFont(name: font.postScriptName, size: size)
            ?? UIFont(name: ReaderFont.pingFang.postScriptName, size: size)
            ?? .systemFont(ofSize: size)
    }

    // MARK: 导入与删除

    @discardableResult
    func importFont(from source: URL) throws -> ReaderFont {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let name = source.lastPathComponent
        guard
            Self.supportedExtensions.contains(source.pathExtension.lowercased()),
            let info = Self.describe(source)
        else { throw FontImportError.notAFont(name) }

        if allFonts.contains(where: { $0.postScriptName == info.postScriptName }) {
            throw FontImportError.alreadyImported(info.displayName)
        }

        let target = directory.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(name)")
        try FileManager.default.copyItem(at: source, to: target)
        guard let font = Self.register(target, bundled: false) else {
            try? FileManager.default.removeItem(at: target)
            throw FontImportError.notAFont(name)
        }
        importedFonts.append(font)
        return font
    }

    func remove(_ font: ReaderFont) {
        guard font.isImported, let url = font.fileURL else { return }
        CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        try? FileManager.default.removeItem(at: url)
        importedFonts.removeAll { $0.id == font.id }
    }

    // MARK: 系统字体

    /// 宋体、楷体在部分机型上没有预装，需要向苹果的字体服务器取一次。
    nonisolated static func isInstalled(_ font: ReaderFont) -> Bool {
        if font.fileURL != nil { return true }
        return UIFont(name: font.postScriptName, size: 12)?.fontName == font.postScriptName
    }

    /// 仅在用户主动点选未安装的系统字体时调用，走的是系统自带的字体下载机制。
    func installSystemFont(_ font: ReaderFont, progress: @escaping @MainActor (Double) -> Void) async throws {
        if Self.isInstalled(font) { return }
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: font.postScriptName] as CFDictionary)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = OneShot { continuation.resume() }
            let started = CTFontDescriptorMatchFontDescriptorsWithProgressHandler([descriptor] as CFArray, nil) { state, parameter in
                switch state {
                case .downloading:
                    let values = parameter as NSDictionary
                    let percentage = (values[kCTFontDescriptorMatchingPercentage] as? NSNumber)?.doubleValue ?? 0
                    Task { @MainActor in progress(percentage / 100) }
                case .didFinish, .didFailWithError:
                    once.fire()
                default:
                    break
                }
                return true
            }
            if !started { once.fire() }
        }
        guard Self.isInstalled(font) else { throw FontImportError.downloadFailed(font.displayName) }
        objectWillChange.send()
    }

    // MARK: 内部

    private static func fontFiles(in directory: URL?) -> [URL] {
        guard
            let directory,
            let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        return files
            .filter { supportedExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private struct Description {
        var postScriptName: String
        var familyName: String
        var displayName: String
    }

    private static func describe(_ url: URL) -> Description? {
        guard
            let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
            let descriptor = descriptors.first,
            let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String,
            let family = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String
        else { return nil }
        let localized = CTFontDescriptorCopyLocalizedAttribute(descriptor, kCTFontDisplayNameAttribute, nil) as? String
        return Description(postScriptName: name, familyName: family, displayName: localized ?? family)
    }

    private static func register(_ url: URL, bundled: Bool) -> ReaderFont? {
        guard let info = describe(url) else { return nil }
        var error: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
            let code = error.map { CFErrorGetCode($0.takeRetainedValue()) }
            guard code == CTFontManagerError.alreadyRegistered.rawValue || code == CTFontManagerError.duplicatedName.rawValue else { return nil }
        }
        return ReaderFont(
            id: "custom.\(info.postScriptName)",
            displayName: info.displayName,
            postScriptName: info.postScriptName,
            familyName: info.familyName,
            fileURL: url,
            isBundled: bundled
        )
    }
}

/// 只触发一次的回调，防止系统多次通知时重复恢复。
private final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (() -> Void)?

    init(_ action: @escaping () -> Void) { self.action = action }

    func fire() {
        lock.lock()
        let action = action
        self.action = nil
        lock.unlock()
        action?()
    }
}

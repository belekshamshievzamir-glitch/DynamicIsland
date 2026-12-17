import AppKit
import PDFKit

/// Конвертер файлов: всё офлайн, средствами macOS и iWork.
///
/// - документы ↔ друг другу — `textutil`; документы → PDF — Pages (лучшее качество вёрстки);
/// - презентации → PDF / PowerPoint / Keynote — Keynote;
/// - таблицы → PDF / Excel / CSV — Numbers;
/// - PDF → PowerPoint / Keynote — каждая страница становится слайдом (через Keynote);
///   PDF → Word / RTF / TXT — извлекаем текст; PDF → PNG / JPG — каждая страница картинкой;
/// - картинки — `sips` и PDFKit; аудио — `afconvert`; видео — `avconvert`.
/// Результат кладётся рядом с исходником, существующие файлы не перезаписываются.
enum FileConverter {
    enum Format: String, CaseIterable, Identifiable {
        case pdf, docx, rtf, txt, html, odt, pages
        case pptx, key
        case xlsx, csv, numbers
        case png, jpg, heic, tiff
        case m4a, wav, aiff
        case mp4, mov

        var id: String { rawValue }
        var title: String {
            switch self {
            case .docx: return "Word"
            case .pptx: return "PowerPoint"
            case .key: return "Keynote"
            case .xlsx: return "Excel"
            case .pages: return "Pages"
            case .numbers: return "Numbers"
            default: return rawValue.uppercased()
            }
        }
        var icon: String {
            switch self {
            case .pdf: return "doc.richtext.fill"
            case .docx, .rtf, .txt, .html, .odt, .pages: return "doc.text.fill"
            case .pptx, .key: return "rectangle.on.rectangle.angled.fill"
            case .xlsx, .csv, .numbers: return "tablecells.fill"
            case .png, .jpg, .heic, .tiff: return "photo.fill"
            case .m4a, .wav, .aiff: return "waveform"
            case .mp4, .mov: return "film.fill"
            }
        }
    }

    enum Kind { case text, pages, slides, sheet, pdf, image, audio, video }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func kind(of url: URL) -> Kind? {
        switch url.pathExtension.lowercased() {
        case "docx", "doc", "rtf", "txt", "text", "md", "html", "htm", "odt", "rtfd", "webarchive": return .text
        case "pages": return .pages
        case "pptx", "ppt", "key", "odp": return .slides
        case "xlsx", "xls", "numbers", "csv", "ods": return .sheet
        case "pdf": return .pdf
        case "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "bmp", "webp": return .image
        case "mp3", "m4a", "wav", "aif", "aiff", "caf", "aac", "flac": return .audio
        case "mov", "mp4", "m4v": return .video
        default: return nil
        }
    }

    /// Во что можно превратить этот файл.
    static func targets(for url: URL) -> [Format] {
        let ext = url.pathExtension.lowercased()
        let list: [Format]
        switch kind(of: url) {
        case .text: list = [.pdf, .docx, .pages, .rtf, .txt, .html, .odt]
        case .pages: list = [.pdf, .docx, .rtf, .txt]
        case .slides: list = [.pdf, .pptx, .key]
        case .sheet: list = [.pdf, .xlsx, .csv, .numbers]
        case .pdf: list = [.pptx, .docx, .key, .png, .jpg, .txt, .rtf]
        case .image: list = [.pdf, .png, .jpg, .heic, .tiff]
        case .audio: list = [.m4a, .wav, .aiff]
        case .video: list = [.mp4, .mov, .m4a]
        case nil: list = []
        }
        // Не предлагаем сконвертировать файл в его же формат.
        let same: Set<String> = [ext, ext == "jpeg" ? "jpg" : ext, ext == "tif" ? "tiff" : ext]
        return list.filter { !same.contains($0.rawValue) }
    }

    /// Конвертирует (долго — вызывать не на главном потоке). Возвращает путь результата.
    static func convert(_ src: URL, to target: Format) throws -> URL {
        let out = uniqueURL(for: src, ext: target.rawValue)
        switch (kind(of: src), target) {
        // Документы
        case (.text, .pdf):
            try viaPages(src, out: out, as: "PDF")
        case (.text, .pages):
            try viaPages(src, out: out, as: nil)
        case (.text, _):
            try textutil(src, out: out, format: target == .txt ? "txt" : target.rawValue)
        case (.pages, .pdf): try viaPages(src, out: out, as: "PDF")
        case (.pages, .docx): try viaPages(src, out: out, as: "Microsoft Word")
        case (.pages, .rtf): try viaPages(src, out: out, as: "formatted text")
        case (.pages, .txt): try viaPages(src, out: out, as: "unformatted text")

        // Презентации и таблицы
        case (.slides, .pdf): try viaKeynote(src, out: out, as: "PDF")
        case (.slides, .pptx): try viaKeynote(src, out: out, as: "Microsoft PowerPoint")
        case (.slides, .key): try viaKeynote(src, out: out, as: nil)
        case (.sheet, .pdf): try viaNumbers(src, out: out, as: "PDF")
        case (.sheet, .xlsx): try viaNumbers(src, out: out, as: "Microsoft Excel")
        case (.sheet, .csv): try viaNumbers(src, out: out, as: "CSV")
        case (.sheet, .numbers): try viaNumbers(src, out: out, as: nil)

        // PDF
        case (.pdf, .pptx): try pdfToSlides(src, out: out, powerPoint: true)
        case (.pdf, .key): try pdfToSlides(src, out: out, powerPoint: false)
        case (.pdf, .png), (.pdf, .jpg): return try pdfToImages(src, out: out, jpeg: target == .jpg)
        case (.pdf, .docx), (.pdf, .rtf), (.pdf, .txt): try pdfToText(src, out: out, format: target)

        // Картинки
        case (.image, .pdf): try imageToPDF(src, out: out)
        case (.image, _):
            let fmt = ["jpg": "jpeg", "png": "png", "heic": "heic", "tiff": "tiff"][target.rawValue] ?? target.rawValue
            try run("/usr/bin/sips", ["-s", "format", fmt, src.path, "--out", out.path])

        // Звук и видео
        case (.audio, _):
            let (f, d) = target == .wav ? ("WAVE", "LEI16") : target == .aiff ? ("AIFF", "BEI16") : ("m4af", "aac")
            var args = [src.path, out.path, "-f", f, "-d", d]
            if target == .m4a { args += ["-b", "256000"] }
            try run("/usr/bin/afconvert", args)
        case (.video, .m4a):
            try run("/usr/bin/avconvert", ["-p", "PresetAppleM4A", "-s", src.path, "-o", out.path])
        case (.video, _):
            try run("/usr/bin/avconvert", ["-p", "PresetHighestQuality", "-s", src.path, "-o", out.path])

        default:
            throw Failure(message: "Can't convert .\(src.pathExtension) to \(target.title)")
        }
        guard FileManager.default.fileExists(atPath: out.path) else {
            throw Failure(message: "Conversion finished but no file was created")
        }
        return out
    }

    // MARK: Пути

    /// «Отчёт.pdf», а если занято — «Отчёт 2.pdf», «Отчёт 3.pdf»…
    static func uniqueURL(for src: URL, ext: String, suffix: String = "") -> URL {
        let dir = src.deletingLastPathComponent()
        let base = src.deletingPathExtension().lastPathComponent + suffix
        var url = dir.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    /// Папка «Имя (pages)», а если занята — «Имя (pages) 2»…
    static func uniqueFolder(for src: URL, suffix: String) -> URL {
        let parent = src.deletingLastPathComponent()
        let base = src.deletingPathExtension().lastPathComponent + suffix
        var url = parent.appendingPathComponent(base)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = parent.appendingPathComponent("\(base) \(n)")
            n += 1
        }
        return url
    }

    private static var tempDir: URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("DynamicIslandConvert-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    // MARK: Утилиты командной строки

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw Failure(message: msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          ? "\((tool as NSString).lastPathComponent) failed" : msg)
        }
    }

    private static func textutil(_ src: URL, out: URL, format: String) throws {
        try run("/usr/bin/textutil", ["-convert", format, "-output", out.path, src.path])
    }

    // MARK: iWork через AppleScript

    private static func appleScript(_ source: String, app: String) throws {
        let wasRunning = NSWorkspace.shared.runningApplications.contains { $0.localizedName == app }
        var error: NSDictionary?
        let script = NSAppleScript(source: source)
        script?.executeAndReturnError(&error)
        // Если приложение запустили мы — закрываем его, чтобы не мешалось.
        if !wasRunning {
            var e2: NSDictionary?
            NSAppleScript(source: "tell application \"\(app)\" to quit")?.executeAndReturnError(&e2)
        }
        if let error {
            let msg = error[NSAppleScript.errorMessage] as? String ?? "\(app) couldn't convert the file"
            if (error[NSAppleScript.errorNumber] as? Int) == -1743 {
                throw Failure(message: "Allow Dynamic Island to control \(app): System Settings → Privacy & Security → Automation")
            }
            throw Failure(message: msg)
        }
    }

    private static func q(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Pages открывает не всё (HTML, ODT, Markdown) — такие сначала переводим в .docx.
    private static func pagesReadable(_ src: URL) throws -> URL {
        let ok = ["docx", "doc", "rtf", "txt", "pages"]
        if ok.contains(src.pathExtension.lowercased()) { return src }
        let tmp = tempDir.appendingPathComponent(src.deletingPathExtension().lastPathComponent).appendingPathExtension("docx")
        try textutil(src, out: tmp, format: "docx")
        return tmp
    }

    private static func viaPages(_ src: URL, out: URL, as type: String?) throws {
        let input = try pagesReadable(src)
        let action = type.map { "export d to (POSIX file \"\(q(out.path))\") as \($0)" }
            ?? "save d in (POSIX file \"\(q(out.path))\")"
        try appleScript("""
        tell application "Pages"
            set d to open (POSIX file "\(q(input.path))")
            \(action)
            close d saving no
        end tell
        """, app: "Pages")
    }

    private static func viaKeynote(_ src: URL, out: URL, as type: String?) throws {
        let action = type.map { "export d to (POSIX file \"\(q(out.path))\") as \($0)" }
            ?? "save d in (POSIX file \"\(q(out.path))\")"
        try appleScript("""
        tell application "Keynote"
            set d to open (POSIX file "\(q(src.path))")
            \(action)
            close d saving no
        end tell
        """, app: "Keynote")
    }

    private static func viaNumbers(_ src: URL, out: URL, as type: String?) throws {
        let action = type.map { "export d to (POSIX file \"\(q(out.path))\") as \($0)" }
            ?? "save d in (POSIX file \"\(q(out.path))\")"
        try appleScript("""
        tell application "Numbers"
            set d to open (POSIX file "\(q(src.path))")
            \(action)
            close d saving no
        end tell
        """, app: "Numbers")
    }

    // MARK: PDF

    private static func openPDF(_ src: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: src), doc.pageCount > 0 else {
            throw Failure(message: "Couldn't open the PDF")
        }
        if doc.isLocked { throw Failure(message: "The PDF is password-protected") }
        return doc
    }

    private static func render(_ page: PDFPage, maxSide: CGFloat) -> NSBitmapImageRep? {
        let box = page.bounds(for: .mediaBox)
        let scale = maxSide / max(box.width, box.height)
        let size = NSSize(width: (box.width * scale).rounded(), height: (box.height * scale).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext
        cg.setFillColor(NSColor.white.cgColor)
        cg.fill(CGRect(origin: .zero, size: size))
        cg.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: cg)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// Каждая страница — картинка. Одна страница — один файл; много — папка «Имя (pages)».
    private static func pdfToImages(_ src: URL, out: URL, jpeg: Bool) throws -> URL {
        let doc = try openPDF(src)
        let type: NSBitmapImageRep.FileType = jpeg ? .jpeg : .png
        let props: [NSBitmapImageRep.PropertyKey: Any] = jpeg ? [.compressionFactor: 0.9] : [:]
        if doc.pageCount == 1, let page = doc.page(at: 0), let rep = render(page, maxSide: 2400),
           let data = rep.representation(using: type, properties: props) {
            try data.write(to: out)
            return out
        }
        let dir = uniqueFolder(for: src, suffix: " (pages)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = src.deletingPathExtension().lastPathComponent
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i), let rep = render(page, maxSide: 2400),
                  let data = rep.representation(using: type, properties: props) else { continue }
            try data.write(to: dir.appendingPathComponent("\(base)-\(i + 1).\(jpeg ? "jpg" : "png")"))
        }
        return dir
    }

    /// PDF → Word/RTF/TXT: только текст (вёрстка PDF не переносится).
    private static func pdfToText(_ src: URL, out: URL, format: Format) throws {
        let doc = try openPDF(src)
        let all = NSMutableAttributedString()
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            if let a = page.attributedString { all.append(a) }
            else if let s = page.string { all.append(NSAttributedString(string: s)) }
            if i < doc.pageCount - 1 { all.append(NSAttributedString(string: "\n\u{0C}")) }   // разрыв страницы
        }
        guard all.length > 0 else { throw Failure(message: "No text found — the PDF is probably scanned images") }
        let range = NSRange(location: 0, length: all.length)
        switch format {
        case .txt:
            try all.string.write(to: out, atomically: true, encoding: .utf8)
        case .rtf:
            try all.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: out)
        default:
            try all.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: out)
        }
    }

    /// PDF → презентация: страницы рендерим в PNG и раскладываем по слайдам в Keynote.
    private static func pdfToSlides(_ src: URL, out: URL, powerPoint: Bool) throws {
        let doc = try openPDF(src)
        let tmp = tempDir
        defer { try? FileManager.default.removeItem(at: tmp) }
        var images: [String] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i), let rep = render(page, maxSide: 2400),
                  let data = rep.representation(using: .png, properties: [:]) else { continue }
            let url = tmp.appendingPathComponent(String(format: "slide-%03d.png", i + 1))
            try data.write(to: url)
            images.append(url.path)
        }
        let box = doc.page(at: 0)!.bounds(for: .mediaBox)
        let w = 1920, h = Int((1920 * box.height / box.width).rounded())
        let list = images.map { "\"\(q($0))\"" }.joined(separator: ", ")
        let action = powerPoint
            ? "export d to (POSIX file \"\(q(out.path))\") as Microsoft PowerPoint"
            : "save d in (POSIX file \"\(q(out.path))\")"
        try appleScript("""
        tell application "Keynote"
            set d to make new document with properties {width:\(w), height:\(h)}
            set imgs to {\(list)}
            tell d
                set blankMaster to missing value
                repeat with m in master slides
                    if name of m is in {"Blank", "Пустой", "Пустая"} then set blankMaster to m
                end repeat
                repeat with p in imgs
                    set s to make new slide
                    if blankMaster is not missing value then set base slide of s to blankMaster
                    tell s
                        set pic to make new image with properties {file:((POSIX file p) as alias)}
                        set width of pic to \(w)
                        set height of pic to \(h)
                        set position of pic to {0, 0}
                    end tell
                end repeat
                delete slide 1
            end tell
            \(action)
            close d saving no
        end tell
        """, app: "Keynote")
    }

    // MARK: Картинки

    private static func imageToPDF(_ src: URL, out: URL) throws {
        guard let img = NSImage(contentsOf: src), let page = PDFPage(image: img) else {
            throw Failure(message: "Couldn't read the image")
        }
        let doc = PDFDocument()
        doc.insert(page, at: 0)
        guard doc.write(to: out) else { throw Failure(message: "Couldn't write the PDF") }
    }
}

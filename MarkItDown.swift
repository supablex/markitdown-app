// MarkItDown — Microsoft MarkItDown için sade bir Mac arayüzü.
import Carbon
import Cocoa
import PDFKit
import ServiceManagement
import UniformTypeIdentifiers
import Vision

// MARK: - Motor (markitdown, özel bir Python venv içinde)

enum Engine {
    static let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MarkItDown")
    static let venv = dir.appendingPathComponent("venv")
    static let python = venv.appendingPathComponent("bin/python").path

    static let script = """
    import sys, warnings
    warnings.filterwarnings("ignore")
    try:
        import requests
        from markitdown import MarkItDown
        session = requests.Session()
        # Varsayılan python-requests kimliğini bazı siteler (Wikipedia vb.) reddediyor.
        session.headers["User-Agent"] = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        result = MarkItDown(requests_session=session).convert(sys.argv[1])
        with open(sys.argv[2], "w", encoding="utf-8") as f:
            f.write(result.markdown or "")
    except Exception as e:
        sys.stderr.write(f"{type(e).__name__}: {e}")
        sys.exit(1)
    """

    struct RunResult { var status: Int32; var err: String }

    static func run(_ exe: String, _ args: [String]) -> RunResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["PYTHONIOENCODING"] = "utf-8"
        env["PYTHONWARNINGS"] = "ignore"
        p.environment = env
        // stderr dosyaya: büyük çıktıda pipe tıkanmasın.
        let errURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errURL) }
        guard let handle = try? FileHandle(forWritingTo: errURL) else { return RunResult(status: -1, err: "") }
        p.standardError = handle
        p.standardOutput = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return RunResult(status: -1, err: error.localizedDescription) }
        p.waitUntilExit()
        try? handle.close()
        return RunResult(status: p.terminationStatus, err: (try? String(contentsOf: errURL, encoding: .utf8)) ?? "")
    }

    static func isReady() -> Bool {
        FileManager.default.isExecutableFile(atPath: python)
            && run(python, ["-c", "import markitdown, markdown_it"]).status == 0
    }

    static func findPython() -> String? {
        let versions = ["3.13", "3.12", "3.11", "3.10"]
        let candidates = versions.flatMap { v in
            ["/opt/homebrew/bin/python\(v)", "/usr/local/bin/python\(v)",
             "/Library/Frameworks/Python.framework/Versions/\(v)/bin/python3"]
        } + ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
        return candidates.first { path in
            FileManager.default.isExecutableFile(atPath: path)
                && run(path, ["-c", "import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)"]).status == 0
        }
    }

    /// Hata mesajı döner; başarılıysa nil.
    static func install() -> String? {
        guard let base = findPython() else {
            return "Python 3.10 veya üstü bulunamadı. Terminal'de şunu çalıştırın: brew install python"
        }
        try? FileManager.default.removeItem(at: venv)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var r = run(base, ["-m", "venv", venv.path])
        if r.status != 0 { return tail(r.err) }
        _ = run(python, ["-m", "pip", "install", "--upgrade", "pip"])
        r = run(python, ["-m", "pip", "install", "markitdown[all]", "markdown-it-py"])
        if r.status != 0 { return "İnternet bağlantınızı kontrol edin.\n\n" + tail(r.err) }
        return nil
    }

    static func convert(_ source: String) -> (markdown: String?, error: String?) {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: out) }
        let r = run(python, ["-c", script, source, out.path])
        if r.status == 0, let md = try? String(contentsOf: out, encoding: .utf8) {
            // Gömülü resimler içerik taşımayan "data:image/...;base64..." yer tutucusu olarak geliyor.
            return (md.replacingOccurrences(of: "!\\[[^\\]]*\\]\\(data:image/[^)]*\\)\\n?", with: "", options: .regularExpression), nil)
        }
        let msg = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
        if msg.hasPrefix("UnsupportedFormatException") { return (nil, "Bu dosya türü desteklenmiyor.") }
        return (nil, msg.isEmpty ? "Dönüştürülemedi." : tail(msg))
    }

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "bmp", "webp"]
    static let officeExtensions: Set<String> = ["odt", "doc", "rtf"]

    // MARK: Markdown → biçimli metin (Word / LibreOffice / Pages)

    static let renderScript = """
    import sys
    sys.path.insert(0, sys.argv[3])
    from markdown_it import MarkdownIt
    from mdlatex import prepare, restore_html
    text = prepare(open(sys.argv[1], encoding="utf-8").read())
    md = MarkdownIt("commonmark", {"breaks": True, "html": True}).enable(["table", "strikethrough"])
    open(sys.argv[2], "w", encoding="utf-8").write(restore_html(md.render(text)))
    """

    /// Markdown işaretlerini kaldırır: listeler • / 1. olur, tablolar sekmeyle ayrılır, bağlantılar "metin (adres)" olur.
    static let plainScript = #"""
    import re, sys
    sys.path.insert(0, sys.argv[3])
    from markdown_it import MarkdownIt
    from markdown_it.tree import SyntaxTreeNode
    from mdlatex import prepare, restore_plain
    text = prepare(open(sys.argv[1], encoding="utf-8").read())
    md = MarkdownIt("commonmark", {"breaks": True, "html": True}).enable(["table", "strikethrough"])

    def inline(node):
        out = []
        for c in node.children:
            if c.type in ("text", "code_inline"):
                out.append(c.content)
            elif c.type in ("softbreak", "hardbreak"):
                out.append("\n")
            elif c.type == "link":
                label, href = inline(c), c.attrs.get("href", "")
                plain = not href or href.startswith("#") or href in (label, "mailto:" + label)
                out.append(label if plain else f"{label} ({href})")
            elif c.type == "image":
                out.append(c.content)
            elif c.type != "html_inline":
                out.append(inline(c))
        return "".join(out)

    def pad(s, indent):
        return "\n".join(indent + line if line else line for line in s.split("\n"))

    def blocks(nodes, indent, depth):
        return [b for b in (block(n, indent, depth) for n in nodes) if b]

    def block(n, indent, depth):
        t = n.type
        if t in ("paragraph", "heading"):
            return pad(inline(n.children[0]), indent)
        if t in ("fence", "code_block"):
            return pad(n.content.rstrip("\n"), indent)
        if t == "blockquote":
            return "\n\n".join(blocks(n.children, indent + "    ", depth))
        if t == "hr":
            return indent + "—" * 20
        if t == "html_block":
            return pad(re.sub(r"<[^>]+>", "", n.content).strip(), indent)
        if t == "table":
            rows = [[inline(td.children[0]) if td.children else "" for td in tr.children]
                    for section in n.children for tr in section.children]
            return "\n".join(indent + "\t".join(r) for r in rows)
        if t in ("bullet_list", "ordered_list"):
            tight = all(p.hidden for item in n.children for p in item.children if p.type == "paragraph")
            sep = "\n" if tight else "\n\n"
            start = int(n.attrs.get("start", 1)) if t == "ordered_list" else 1
            items = []
            for i, item in enumerate(n.children):
                marker = f"{start + i}." if t == "ordered_list" else "•◦▪"[min(depth, 2)]
                inner = indent + " " * (len(marker) + 1)
                body = sep.join(blocks(item.children, inner, depth + 1))
                items.append(indent + marker + " " + body[len(inner):] if body else indent + marker)
            return sep.join(items)
        return "\n\n".join(blocks(n.children, indent, depth))

    result = restore_plain("\n\n".join(blocks(SyntaxTreeNode(md.parse(text)).children, "", 0)))
    open(sys.argv[2], "w", encoding="utf-8").write(result + "\n")
    """#

    static func renderPlain(_ markdown: String) -> String? { render(plainScript, markdown) }

    static func render(_ script: String, _ markdown: String) -> String? {
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".out")
        defer {
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: output)
        }
        guard (try? markdown.write(to: input, atomically: true, encoding: .utf8)) != nil,
              run(python, ["-c", script, input.path, output.path, Bundle.main.resourcePath ?? ""]).status == 0 else { return nil }
        return try? String(contentsOf: output, encoding: .utf8)
    }

    static func renderHTML(_ markdown: String) -> String? {
        guard let body = render(renderScript, markdown) else { return nil }
        // Word tablo kenarlığını CSS'ten her zaman almadığı için HTML öznitelikleri de veriliyor.
        let tables = body.replacingOccurrences(of: "<table>", with: "<table border=\"1\" cellspacing=\"0\" cellpadding=\"6\">")
        return """
        <html><head><meta charset="utf-8"><style>
        body { font-family: Calibri, Carlito, Arial, sans-serif; font-size: 11pt; line-height: 1.3; }
        h1 { font-size: 20pt; } h2 { font-size: 16pt; } h3 { font-size: 13pt; } h4, h5, h6 { font-size: 11pt; }
        table { border-collapse: collapse; }
        th, td { border: 1px solid #999999; padding: 4px 8px; vertical-align: top; }
        th { background: #f2f2f2; font-weight: bold; }
        pre, code { font-family: Menlo, Consolas, monospace; font-size: 10pt; }
        pre { background: #f5f5f5; padding: 8px; }
        blockquote { border-left: 3px solid #cccccc; margin-left: 0; padding-left: 10px; color: #555555; }
        </style></head><body>
        \(tables)
        </body></html>
        """
    }

    static func process(_ item: Item) -> (markdown: String?, error: String?) {
        guard let url = item.fileURL else { return convert(item.source) }
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) { return ocrImage(url) }
        if ext == "pdf" { return pdf(url) }
        if officeExtensions.contains(ext) { return office(url) }
        return convert(item.source)
    }

    // MARK: ODT / DOC / RTF (markitdown desteklemiyor)

    static let soffice = "/Applications/LibreOffice.app/Contents/MacOS/soffice"
    static let officeLock = NSLock()

    /// LibreOffice ile DOCX'e çevirip markitdown'a verir (başlıklar korunur); yoksa textutil → HTML.
    static func office(_ url: URL) -> (markdown: String?, error: String?) {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        if FileManager.default.isExecutableFile(atPath: soffice) {
            // Ayrı profil: açık bir LibreOffice penceresi dönüştürmeyi engellemesin; aynı profil aynı anda iki kez kullanılamaz.
            let profile = dir.appendingPathComponent("LibreOfficeProfile")
            officeLock.lock()
            _ = run(soffice, ["--headless", "--norestore", "-env:UserInstallation=" + profile.absoluteString,
                              "--convert-to", "docx", "--outdir", work.path, url.path])
            officeLock.unlock()
            let docx = work.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".docx")
            if FileManager.default.fileExists(atPath: docx.path) { return convert(docx.path) }
        }
        let html = work.appendingPathComponent("belge.html")
        if run("/usr/bin/textutil", ["-convert", "html", url.path, "-output", html.path]).status == 0 {
            return convert(html.path)
        }
        return (nil, "Belge dönüştürülemedi.")
    }

    // MARK: OCR (Apple Vision, çevrimdışı)

    /// Metin katmanı olmayan (taranmış) sayfalar OCR'lanır; hepsinde metin varsa markitdown kullanılır.
    static func pdf(_ url: URL) -> (markdown: String?, error: String?) {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else { return convert(url.path) }
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0) }
        let hasText = pages.map { ($0.string ?? "").filter { !$0.isWhitespace }.count >= 40 }
        if !hasText.contains(false) { return convert(url.path) }
        var parts: [String] = []
        for (page, text) in zip(pages, hasText) {
            autoreleasepool {
                let content = text ? page.string ?? "" : render(page).flatMap(recognize) ?? ""
                parts.append(content.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return (parts.filter { !$0.isEmpty }.joined(separator: "\n\n"), nil)
    }

    static func render(_ page: PDFPage) -> CGImage? {
        var box = page.bounds(for: .mediaBox).size
        if page.rotation % 180 != 0 { box = NSSize(width: box.height, height: box.width) }
        let scale = min(300.0 / 72.0, 4000 / max(box.width, box.height, 1))
        let image = page.thumbnail(of: NSSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func ocrImage(_ url: URL) -> (markdown: String?, error: String?) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return (nil, "Resim açılamadı.") }
        guard let text = recognize(image) else { return (nil, "Metin tanıma başarısız oldu.") }
        return (text, nil)
    }

    static func recognize(_ image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let supported = Set((try? request.supportedRecognitionLanguages()) ?? [])
        request.recognitionLanguages = ["tr-TR", "nb-NO", "en-US"].filter(supported.contains)
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return nil }
        var text = ""
        var previous: CGRect?
        for observation in request.results ?? [] {
            guard let line = observation.topCandidates(1).first?.string else { continue }
            let box = observation.boundingBox
            if let previous {
                // Satırlar arası boşluk büyükse yeni paragraf.
                text += previous.minY - box.maxY > previous.height * 0.9 ? "\n\n" : "\n"
            }
            text += line
            previous = box
        }
        return text
    }

    static func tail(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > 600 ? "…" + t.suffix(600) : t
    }
}

// MARK: - Model

final class Item {
    enum State { case waiting, working, done, failed }
    let name: String
    let source: String
    let fileURL: URL?
    var state = State.waiting
    var markdown = "" { didSet { searchIndex = nil } }
    var error = ""
    var isPasted = false

    var searchIndex: SearchText?
    var contentIndex: SearchText {
        if let searchIndex { return searchIndex }
        let index = SearchText(markdown)
        searchIndex = index
        return index
    }
    lazy var nameIndex = SearchText(name)
    lazy var folderIndex = SearchText(isPasted ? "" : fileURL?.deletingLastPathComponent().path ?? "")

    init(file: URL, name: String? = nil) {
        fileURL = file
        source = file.path
        self.name = name ?? file.lastPathComponent
    }

    init(link: URL) {
        fileURL = nil
        source = link.absoluteString
        name = link.absoluteString.replacingOccurrences(of: "^https?://(www\\.)?", with: "", options: .regularExpression)
    }

    init(text: String, name: String) {
        fileURL = nil
        source = ""
        self.name = name
        markdown = text
        state = .done
        isPasted = true
    }

    var baseName: String {
        let raw = isPasted ? name : fileURL?.deletingPathExtension().lastPathComponent ?? name
        let cleaned = String(raw.map { "/:?&=#\\".contains($0) ? "-" : $0 }.prefix(80))
        return cleaned.isEmpty ? "belge" : cleaned
    }
}

// MARK: - Arama

/// Büyük/küçük harf, aksan, genişlik ve Türkçe ı/İ farkı gözetmeden aranabilen metin.
/// Bulunan aralıklar her zaman özgün metnin konumlarıyla döner.
final class SearchText {
    let original: NSString
    let folded: NSString
    /// Katlanmış metindeki her UTF-16 konumunun özgün metindeki karşılığı; uzunluk değişmediyse nil.
    private let map: [Int]?

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ı", with: "i")
    }

    /// Karakter karakter katlar: ASCII hızlı yoldan, diğerleri önbellekli. Böylece "ß" → "ss",
    /// ayrışık "é" → "e" gibi uzunluk değiştiren durumlarda da konumlar doğru eşlenir.
    init(_ text: String) {
        original = text as NSString
        var out: [UInt16] = []
        out.reserveCapacity(original.length)
        var positions: [Int]?
        var cache: [UInt32: [UInt16]] = [:]
        var position = 0
        for scalar in text.unicodeScalars {
            let width = scalar.utf16.count
            if scalar.value < 0x80 {
                let c = UInt16(scalar.value)
                out.append(c >= 65 && c <= 90 ? c + 32 : c)
                positions?.append(position)
            } else {
                let f: [UInt16]
                if let hit = cache[scalar.value] { f = hit } else {
                    f = scalar.properties.generalCategory == .nonspacingMark ? [] : Array(Self.fold(String(scalar)).utf16)
                    cache[scalar.value] = f
                }
                if positions == nil, f.count != width { positions = Array(0..<out.count) }
                out.append(contentsOf: f)
                if positions != nil { positions!.append(contentsOf: repeatElement(position, count: f.count)) }
            }
            position += width
        }
        positions?.append(position)
        folded = NSString(characters: out, length: out.count)
        map = positions
    }

    func originalRange(_ r: NSRange) -> NSRange {
        guard let map else { return r }
        let start = map[r.location], end = map[NSMaxRange(r)]
        return NSRange(location: start, length: max(end - start, 1))
    }

    func contains(_ token: String) -> Bool {
        folded.range(of: token, options: .literal).location != NSNotFound
    }

    func firstRange(of token: String) -> NSRange? {
        let r = folded.range(of: token, options: .literal)
        return r.location == NSNotFound ? nil : originalRange(r)
    }

    func ranges(of token: String, limit: Int = 5000) -> [NSRange] {
        var out: [NSRange] = []
        var from = 0
        while out.count < limit, from < folded.length {
            let r = folded.range(of: token, options: .literal, range: NSRange(location: from, length: folded.length - from))
            if r.location == NSNotFound { break }
            out.append(originalRange(r))
            from = NSMaxRange(r)
        }
        return out
    }
}

/// Boşlukla ayrılmış kelimelerin hepsi eşleşmeli; "tırnak içi" ifade tek parça aranır.
struct SearchQuery: Equatable {
    let tokens: [String]

    init(_ raw: String) {
        let folded = SearchText(raw).folded
        let re = try! NSRegularExpression(pattern: "\"([^\"]+)\"|(\\S+)")
        var seen = Set<String>()
        tokens = re.matches(in: folded as String, range: NSRange(location: 0, length: folded.length)).compactMap { m in
            let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
            let t = folded.substring(with: r).trimmingCharacters(in: CharacterSet(charactersIn: "\"").union(.whitespaces))
            return t.isEmpty || !seen.insert(t).inserted ? nil : t
        }
    }

    var isEmpty: Bool { tokens.isEmpty }
}

struct SearchHit {
    var score = 0
    var snippet: String?
    var snippetHits: [NSRange] = []
}

enum Search {
    /// Eşleşmezse nil. Ad başında > kelime başında > adın içinde > klasör > belge içeriği > adda harf sırası.
    static func match(_ item: Item, _ query: SearchQuery) -> SearchHit? {
        let name = item.nameIndex.folded
        var hit = SearchHit()
        var contentHit: NSRange?
        for token in query.tokens {
            var best = 0
            let r = name.range(of: token, options: .literal)
            if r.location != NSNotFound {
                best = r.location == 0 ? 120 : isBoundary(name, r.location - 1) ? 100 : 60
            } else {
                if item.folderIndex.contains(token) { best = 25 }
                if let c = item.contentIndex.firstRange(of: token) {
                    best = max(best, 15)
                    if contentHit == nil || c.location < contentHit!.location { contentHit = c }
                } else if best == 0, (token as NSString).length >= 3, isSubsequence(token as NSString, of: name) {
                    best = 12
                }
            }
            guard best > 0 else { return nil }
            hit.score += best
        }
        if let contentHit {
            let text = snippet(item.contentIndex.original, around: contentHit)
            let index = SearchText(text)
            hit.snippet = text
            hit.snippetHits = query.tokens.flatMap { index.ranges(of: $0, limit: 20) }
        }
        return hit
    }

    static func isBoundary(_ s: NSString, _ i: Int) -> Bool {
        guard let scalar = UnicodeScalar(s.character(at: i)) else { return true }
        return !CharacterSet.alphanumerics.contains(scalar)
    }

    static func isSubsequence(_ token: NSString, of s: NSString) -> Bool {
        var i = 0
        for j in 0..<s.length where i < token.length && s.character(at: j) == token.character(at: i) { i += 1 }
        return i == token.length
    }

    /// Eşleşmenin biraz öncesinden başlayan, tek satırlık, Markdown işaretlerinden arındırılmış önizleme.
    static func snippet(_ s: NSString, around r: NSRange) -> String {
        var start = max(0, r.location - 24)
        if start > 0 {
            let space = s.rangeOfCharacter(from: .whitespacesAndNewlines, options: [],
                                           range: NSRange(location: start, length: r.location - start))
            if space.location != NSNotFound { start = NSMaxRange(space) }
        }
        let end = min(s.length, NSMaxRange(r) + 140)
        let range = s.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        let text = s.substring(with: range)
            .replacingOccurrences(of: "[\\s|#*>`]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return range.location > 0 ? "…" + text : text
    }
}

// MARK: - Görünümler

final class DropView: NSView {
    var onDrop: (([URL]) -> Void)?
    var onDropImage: ((NSPasteboard) -> Bool)?
    private let overlay = Overlay()

    final class Overlay: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func updateLayer() {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
        override var wantsUpdateLayer: Bool { true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .URL, .png, .tiff])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Tüm alt görünümler eklendikten sonra çağrılır; vurgu en üstte kalır.
    func addOverlay() {
        overlay.wantsLayer = true
        overlay.layer?.borderWidth = 2
        overlay.layer?.cornerRadius = 10
        overlay.isHidden = true
        overlay.frame = bounds.insetBy(dx: 4, dy: 4)
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
    }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        let ok = !urls(info).isEmpty || NSImage.canInit(with: info.draggingPasteboard)
        overlay.isHidden = !ok
        return ok ? .copy : []
    }

    override func draggingExited(_ info: NSDraggingInfo?) { overlay.isHidden = true }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        overlay.isHidden = true
        let list = urls(info)
        guard !list.isEmpty else { return onDropImage?(info.draggingPasteboard) ?? false }
        onDrop?(list)
        return true
    }
}

final class DashedBox: NSView {
    var onClick: (() -> Void)?
    override func mouseUp(with event: NSEvent) { onClick?() }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14)
        path.setLineDash([7, 5], count: 2, phase: 0)
        path.lineWidth = 1.5
        NSColor.tertiaryLabelColor.setStroke()
        path.stroke()
    }
}

/// Dosya bırakınca yol metni eklemesin; bırakma pencereye gitsin.
final class PlainTextView: NSTextView {
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }
}

final class ListTable: NSTableView {
    var onDelete: (() -> Void)?
    /// Listedeyken yazmaya başlamak aramayı başlatır.
    var onType: ((String) -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 {
            onDelete?()
        } else if event.modifierFlags.intersection([.command, .control]).isEmpty, let s = event.characters, !s.isEmpty,
                  s.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0)
                      && !CharacterSet.whitespaces.contains($0) && !(0xF700...0xF8FF).contains($0.value) }) {
            onType?(s)
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Liste satırı: durum simgesi, ad ve arama sırasında içerikten bir önizleme; eşleşen kısımlar kalın.
final class ResultCell: NSTableCellView {
    let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    let snippet = NSTextField(labelWithString: "")
    private var titleText = "", titleHits: [NSRange] = []
    private var snippetText = "", snippetHits: [NSRange] = []

    init(_ id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        imageView = icon
        textField = title
        title.lineBreakMode = .byTruncatingMiddle
        snippet.lineBreakMode = .byTruncatingTail
        for l in [title, snippet] { l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let stack = NSStackView(views: [title, snippet])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        for v in [icon, stack] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            stack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, titleHits: [NSRange], snippet: String?, snippetHits: [NSRange]) {
        titleText = title
        self.titleHits = titleHits
        snippetText = snippet ?? ""
        self.snippetHits = snippetHits
        self.snippet.isHidden = snippet == nil
        restyle()
    }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { restyle() } }

    private func restyle() {
        let emphasized = backgroundStyle == .emphasized
        title.attributedStringValue = Self.styled(titleText, titleHits, size: 13, lineBreak: .byTruncatingMiddle,
                                                  color: emphasized ? .alternateSelectedControlTextColor : .labelColor)
        snippet.attributedStringValue = Self.styled(snippetText, snippetHits, size: 11, lineBreak: .byTruncatingTail,
                                                    color: emphasized ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85)
                                                                      : .secondaryLabelColor)
    }

    static func styled(_ text: String, _ hits: [NSRange], size: CGFloat, lineBreak: NSLineBreakMode,
                       color: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = lineBreak
        let s = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: color, .paragraphStyle: paragraph,
        ])
        let bold = NSFont.systemFont(ofSize: size, weight: .bold)
        for r in hits where NSMaxRange(r) <= s.length { s.addAttribute(.font, value: bold, range: r) }
        return s
    }
}

// MARK: - Uygulama

final class AppDelegate: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate,
    NSTextViewDelegate, NSMenuItemValidation, NSWindowDelegate, NSSearchFieldDelegate {
    var window: NSPanel!
    let dropView = DropView()
    let urlField = NSTextField()
    let searchField = NSSearchField()
    let noResultsLabel = NSTextField(labelWithString: "Sonuç yok")
    let table = ListTable()
    let textView = PlainTextView()
    let splitView = NSSplitView()
    let emptyBox = DashedBox()
    let emptyIcon = NSImageView()
    let emptyTitle = NSTextField(labelWithString: "")
    let emptySubtitle = NSTextField(wrappingLabelWithString: "")
    let emptySpinner = NSProgressIndicator()
    let emptyButton = NSButton(title: "", target: nil, action: nil)
    let statusLabel = NSTextField(labelWithString: "")
    let copyButton = NSButton(title: "Markdown Kopyala", target: nil, action: #selector(copyMarkdown))
    let plainButton = NSButton(title: "Düz Metin Kopyala", target: nil, action: #selector(copyPlain))
    let wordButton = NSButton(title: "Word için Kopyala", target: nil, action: #selector(copyForWord))
    let clipboardButton = NSButton(title: "Panoyu Word'e Hazırla", target: nil, action: #selector(convertClipboard))
    let saveButton = NSButton(title: "Kaydet…", target: nil, action: #selector(saveSelected))
    let saveAllButton = NSButton(title: "Tümünü Kaydet…", target: nil, action: #selector(saveAll))

    var items: [Item] = []
    /// Listede görünen satırlar: arama yoksa `items`, varsa eşleşenler (en iyi eşleşme üstte).
    var rows: [Item] = []
    var query = SearchQuery("")
    var hits: [ObjectIdentifier: SearchHit] = [:]
    /// Açık belgedeki eşleşmeler; ↩ / ⇧↩ ile aralarında gezilir.
    var matchRanges: [NSRange] = []
    var matchIndex = -1
    var syncingSelection = false
    static let highlightColor = NSColor.systemYellow.withAlphaComponent(0.45)
    var engineReady = false
    var installing = false
    var installError: String?
    var didPositionSplit = false
    let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        return q
    }()

    var selected: Item? { table.selectedRow >= 0 && table.selectedRow < rows.count ? rows[table.selectedRow] : nil }

    func applicationWillFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin { showWindow() }
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "loginConfigured"), Bundle.main.bundlePath.hasPrefix("/Applications/") {
            defaults.set(true, forKey: "loginConfigured")
            try? SMAppService.mainApp.register()
        }
        checkEngine()
        HotKey.register(keyCode: 3, modifiers: UInt32(optionKey)) { [weak self] in self?.toggleWindow() }
        HotKey.register(keyCode: 22, modifiers: UInt32(optionKey)) { [weak self] in self?.hotKeyPressed() }
    }

    // Pencere kapanınca da çalışmaya devam eder; kısayollar her yerden kullanılabilsin.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func toggleWindow() {
        if window.isVisible && window.isKeyWindow { hideWindow() } else { showWindow() }
    }

    /// Uygulamayı aktive etmeden gösterir; böylece tam ekran uygulamanın Space'inden çıkılmaz
    /// ve pencere onun üzerinde açılır.
    func showWindow() {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
    }

    /// Uygulama hiç aktive edilmediği için odak zaten önceki uygulamada kalır.
    @objc func hideWindow() {
        window.orderOut(nil)
    }

    func hotKeyPressed() {
        guard engineReady else {
            Toast.show("MarkItDown hazırlanıyor, biraz sonra tekrar deneyin")
            return
        }
        prepareClipboard(report: Toast.show)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        showWindow()
        add(urls)
    }

    // MARK: Kurulum

    func checkEngine() {
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = Engine.isReady()
            DispatchQueue.main.async {
                if ok {
                    self.engineReady = true
                    self.startPending()
                    self.refresh()
                } else {
                    self.install()
                }
            }
        }
    }

    @objc func install() {
        installing = true
        installError = nil
        refresh()
        DispatchQueue.global(qos: .userInitiated).async {
            let err = Engine.install()
            DispatchQueue.main.async {
                self.installing = false
                if let err { self.installError = err } else {
                    self.engineReady = true
                    self.startPending()
                }
                self.refresh()
            }
        }
    }

    // MARK: Dönüştürme

    func add(_ urls: [URL]) {
        var fresh: [Item] = []
        var existing: Item?
        for url in urls {
            if url.isFileURL {
                for file in expand(url) {
                    if let old = items.first(where: { $0.fileURL == file }) { existing = existing ?? old; continue }
                    fresh.append(Item(file: file))
                }
            } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                fresh.append(Item(link: url))
            }
        }
        items += fresh
        if let first = fresh.first ?? existing {
            reveal(first)
        } else {
            applyFilter()
        }
        fresh.forEach(start)
        showSelected()
    }

    func expand(_ url: URL) -> [URL] {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return [url] }
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        return e.compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: Set(keys)))?.isRegularFile == true }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func start(_ item: Item) {
        guard engineReady else { return }
        item.state = .working
        reload(item)
        queue.addOperation {
            let result = Engine.process(item)
            let index = result.markdown.map(SearchText.init)
            DispatchQueue.main.async {
                if let md = result.markdown {
                    item.markdown = md
                    item.searchIndex = index
                    item.state = .done
                } else {
                    item.error = result.error ?? "Dönüştürülemedi."
                    item.state = .failed
                }
                self.reload(item)
                if !self.query.isEmpty { self.applyFilter() }
                if self.selected === item { self.showSelected() } else { self.refresh() }
            }
        }
        refresh()
    }

    func startPending() { items.filter { $0.state == .waiting }.forEach(start) }

    func reload(_ item: Item) {
        guard let row = rows.firstIndex(where: { $0 === item }) else { return }
        table.reloadData(forRowIndexes: [row], columnIndexes: [0])
    }

    // MARK: Arama

    @objc func focusSearch() {
        guard !items.isEmpty else { return }
        window.makeFirstResponder(searchField)
    }

    @objc func searchChanged() { applyFilter() }

    /// Öğeyi seçer; arama onu gizliyorsa aramayı temizler.
    func reveal(_ item: Item) {
        if !query.isEmpty, Search.match(item, query) == nil { searchField.stringValue = "" }
        applyFilter(select: item)
    }

    /// Listeyi aramaya göre yeniden kurar; `target` verilmezse önceki seçim korunur.
    func applyFilter(select target: Item? = nil) {
        let previous = selected
        let newQuery = SearchQuery(searchField.stringValue)
        let queryChanged = newQuery != query
        query = newQuery
        hits = [:]
        if query.isEmpty {
            rows = items
        } else {
            var scored: [(score: Int, order: Int, item: Item)] = []
            for (order, item) in items.enumerated() {
                guard let hit = Search.match(item, query) else { continue }
                hits[ObjectIdentifier(item)] = hit
                scored.append((hit.score, order, item))
            }
            rows = scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }.map(\.item)
        }

        syncingSelection = true
        table.reloadData()
        var row = (target ?? previous).flatMap { want in rows.firstIndex { $0 === want } }
        if row == nil, !query.isEmpty, !rows.isEmpty { row = 0 }
        if let row {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else {
            table.deselectAll(nil)
        }
        syncingSelection = false

        if selected !== previous || target != nil {
            showSelected()
        } else {
            if queryChanged { highlightMatches(scroll: true) }
            refresh()
        }
    }

    /// Açık belgedeki eşleşmeleri boyar; `scroll` ise ilkini ortaya getirir.
    func highlightMatches(scroll: Bool) {
        matchRanges = []
        matchIndex = -1
        guard let layout = textView.layoutManager else { return }
        let length = (textView.string as NSString).length
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: length))
        guard !query.isEmpty, let item = selected, item.state == .done, item.markdown == textView.string else { return }
        matchRanges = query.tokens.flatMap { item.contentIndex.ranges(of: $0) }
            .filter { NSMaxRange($0) <= length }
            .sorted { $0.location < $1.location }
        for r in matchRanges {
            layout.addTemporaryAttribute(.backgroundColor, value: Self.highlightColor, forCharacterRange: r)
        }
        if scroll, let first = matchRanges.first { center(first) }
    }

    func center(_ range: NSRange) {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let visible = textView.visibleRect
        let y = rect.midY + textView.textContainerOrigin.y - visible.height / 2
        textView.scrollToVisible(NSRect(x: 0, y: max(0, y), width: 1, height: visible.height))
    }

    /// ↩ sonraki, ⇧↩ önceki eşleşme; belgede eşleşme yoksa belgeye geçer.
    func jumpToMatch(_ step: Int) {
        guard !matchRanges.isEmpty else {
            if selected?.state == .done { window.makeFirstResponder(textView) } else { NSSound.beep() }
            return
        }
        let n = matchRanges.count
        matchIndex = matchIndex < 0 ? (step > 0 ? 0 : n - 1) : (matchIndex + step + n) % n
        let r = matchRanges[matchIndex]
        center(r)
        textView.showFindIndicator(for: r)
        refresh()
    }

    func moveSelection(_ step: Int) {
        guard !rows.isEmpty else { return }
        let current = table.selectedRow
        let row = current < 0 ? (step > 0 ? 0 : rows.count - 1) : max(0, min(rows.count - 1, current + step))
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === searchField else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)): moveSelection(1)
        case #selector(NSResponder.moveUp(_:)): moveSelection(-1)
        case #selector(NSResponder.insertNewline(_:)):
            jumpToMatch(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1)
        case #selector(NSResponder.cancelOperation(_:)):
            if searchField.stringValue.isEmpty {
                window.makeFirstResponder(table)
            } else {
                searchField.stringValue = ""
                applyFilter()
            }
        default: return false
        }
        return true
    }

    func showSelected() {
        defer { refresh() }
        guard let item = selected else {
            textView.isEditable = false
            textView.string = ""
            highlightMatches(scroll: false)
            return
        }
        switch item.state {
        case .done:
            textView.isEditable = true
            if textView.string != item.markdown { textView.string = item.markdown }
            textView.textColor = .labelColor
        case .waiting, .working:
            textView.isEditable = false
            textView.string = "Dönüştürülüyor…"
            textView.textColor = .secondaryLabelColor
        case .failed:
            textView.isEditable = false
            textView.string = item.error
            textView.textColor = .systemRed
        }
        textView.scrollToBeginningOfDocument(nil)
        highlightMatches(scroll: true)
    }

    func refresh() {
        let showEmpty = !engineReady || items.isEmpty
        emptyBox.isHidden = !showEmpty
        splitView.isHidden = showEmpty
        if !showEmpty && !didPositionSplit {
            didPositionSplit = true
            splitView.layoutSubtreeIfNeeded()
            splitView.setPosition(250, ofDividerAt: 0)
        }

        emptySpinner.isHidden = true
        emptyButton.isHidden = false
        emptyIcon.isHidden = false
        if let installError {
            emptyIcon.image = symbol("exclamationmark.triangle")
            emptyTitle.stringValue = "Kurulum tamamlanamadı"
            emptySubtitle.stringValue = installError
            emptyButton.title = "Tekrar Dene"
            emptyButton.action = #selector(install)
        } else if !engineReady {
            emptyIcon.isHidden = true
            emptySpinner.isHidden = false
            emptySpinner.startAnimation(nil)
            emptyTitle.stringValue = "Hazırlanıyor…"
            emptySubtitle.stringValue = installing
                ? "MarkItDown ilk açılışta bir kez kuruluyor. Bu bir iki dakika sürebilir."
                : ""
            emptyButton.isHidden = true
        } else {
            emptyIcon.image = symbol("arrow.down.doc")
            emptyTitle.stringValue = "Dosyaları buraya sürükleyin"
            emptySubtitle.stringValue = "PDF (taranmış dahil) · Word · ODT · PowerPoint · Excel · HTML · CSV · EPUB · ZIP · ses · resim\n⌘V ile ekran görüntüsü, resim ya da Markdown metni yapıştırın\nya da yukarıya bir web sayfası / YouTube bağlantısı girin\n\nHer yerden: ⌥F pencereyi açar / gizler · ⌥6 panodaki Markdown'u Word'e hazırlar"
            emptyButton.title = "Dosya Seç…"
            emptyButton.action = #selector(openFiles)
        }

        let item = selected
        let isDone = item?.state == .done
        copyButton.isEnabled = isDone
        plainButton.isEnabled = isDone && engineReady
        wordButton.isEnabled = isDone && engineReady
        clipboardButton.isEnabled = engineReady
        saveButton.isEnabled = isDone
        saveAllButton.isHidden = items.filter { $0.state == .done }.count < 2

        let busy = items.filter { $0.state == .working || $0.state == .waiting }.count
        var status: String
        if busy > 0 {
            status = "\(busy) belge dönüştürülüyor…"
        } else if let item, item.state == .done {
            let text = item.markdown
            if !matchRanges.isEmpty {
                status = matchIndex < 0 ? "Bu belgede \(matchRanges.count.formatted()) eşleşme · ↩ sonraki"
                    : "Eşleşme \((matchIndex + 1).formatted()) / \(matchRanges.count.formatted()) · ↩ sonraki · ⇧↩ önceki"
            } else {
                status = text.isEmpty ? "Bu belgede metin bulunamadı"
                    : "\(text.split(separator: "\n", omittingEmptySubsequences: false).count.formatted()) satır · \(text.count.formatted()) karakter"
            }
        } else if item?.state == .failed {
            status = "Dönüştürülemedi"
        } else {
            status = ""
        }
        if !query.isEmpty {
            status = "\(rows.count) / \(items.count) belge" + (status.isEmpty ? "" : " · " + status)
        }
        statusLabel.stringValue = status
        noResultsLabel.isHidden = !(rows.isEmpty && !query.isEmpty)
    }

    func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 44, weight: .light))
    }

    // MARK: Eylemler

    @objc func openFiles() {
        guard engineReady || installing else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Dönüştür"
        panel.beginSheetModal(for: window) { response in
            if response == .OK { self.add(panel.urls) }
        }
    }

    @objc func convertLink() {
        var text = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !text.lowercased().hasPrefix("http") { text = "https://" + text }
        guard let url = URL(string: text), url.host?.contains(".") == true else {
            NSSound.beep()
            return
        }
        urlField.stringValue = ""
        add([url])
    }

    @objc func focusLink() { window.makeFirstResponder(urlField) }

    static let pasteDir = FileManager.default.temporaryDirectory.appendingPathComponent("MarkItDown-Yapistirilan")

    /// Panodaki resmi PNG olarak kaydedip listeye ekler.
    @discardableResult
    func addImage(from pasteboard: NSPasteboard) -> Bool {
        var data = pasteboard.data(forType: .png)
        if data == nil, let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation {
            data = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        }
        guard let data else { return false }
        try? FileManager.default.createDirectory(at: Self.pasteDir, withIntermediateDirectories: true)
        let stamp = Date().formatted(.dateTime.hour().minute().second())
        let url = Self.pasteDir.appendingPathComponent(UUID().uuidString + ".png")
        guard (try? data.write(to: url)) != nil else { return false }
        let item = Item(file: url, name: "Yapıştırılan resim \(stamp)")
        item.isPasted = true
        items.append(item)
        reveal(item)
        start(item)
        showSelected()
        return true
    }

    /// ⌘V: dosya / resim / bağlantı yapıştırır; metin alanında yazı varsa normal yapıştırma yapar.
    @objc func smartPaste(_ sender: Any?) {
        let pb = NSPasteboard.general
        let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let responder = window.firstResponder as? NSTextView
        let inLinkField = responder?.delegate === urlField || responder?.delegate === searchField
        let editing = (responder === textView && textView.isEditable) || (inLinkField && !text.contains("\n"))
        let files = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty {
            add(files)
        } else if (!editing || text.isEmpty), NSImage.canInit(with: pb), addImage(from: pb) {
            return
        } else if !editing, !text.isEmpty, !text.contains(" "), !text.contains("\n"), text.contains(".") {
            urlField.stringValue = text
            convertLink()
        } else if !editing, !text.isEmpty {
            let stamp = Date().formatted(.dateTime.hour().minute().second())
            let item = Item(text: text, name: "Yapıştırılan metin \(stamp)")
            items.append(item)
            reveal(item)
        } else {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: sender)
        }
    }

    @objc func copyMarkdown() {
        guard let item = selected, item.state == .done else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.markdown, forType: .string)
        let old = copyButton.title
        copyButton.title = "Kopyalandı ✓"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.copyButton.title = old }
    }

    @objc func copyForWord() {
        guard let item = selected, item.state == .done else { return }
        copyRich(item.markdown) { ok in
            guard ok else { return }
            let old = self.wordButton.title
            self.wordButton.title = "Kopyalandı ✓"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.wordButton.title = old }
        }
    }

    @objc func copyPlain() {
        guard let item = selected, item.state == .done else { return }
        let markdown = item.markdown
        DispatchQueue.global(qos: .userInitiated).async {
            let plain = Engine.renderPlain(markdown)
            DispatchQueue.main.async {
                guard let plain else {
                    self.flash("Düz metne çevrilemedi")
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(plain, forType: .string)
                let old = self.plainButton.title
                self.plainButton.title = "Kopyalandı ✓"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.plainButton.title = old }
            }
        }
    }

    /// Panodaki Markdown metnini yerinde biçimli metne çevirir.
    @objc func convertClipboard() {
        prepareClipboard { self.flash($0) }
    }

    func prepareClipboard(report: @escaping (String) -> Void) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            report("Panoda metin yok")
            return
        }
        copyRich(text) { ok in
            report(ok ? "Pano hazır ✓ Word / LibreOffice belgesine yapıştırabilirsiniz" : "Biçimli metne çevrilemedi")
        }
    }

    /// Panoya HTML + RTF + düz Markdown koyar; her uygulama en iyi okuduğu biçimi alır.
    func copyRich(_ markdown: String, done: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let html = Engine.renderHTML(markdown)
            DispatchQueue.main.async {
                guard let html else {
                    done(false)
                    return
                }
                // RTF için resimler çıkarılıyor: HTML içe aktarıcısı uzak resimleri eşzamanlı indirir.
                let noImages = html.replacingOccurrences(of: "<img[^>]*>", with: "", options: .regularExpression)
                let rtf = NSAttributedString(html: Data(noImages.utf8),
                                             options: [.characterEncoding: String.Encoding.utf8.rawValue],
                                             documentAttributes: nil)
                    .flatMap { $0.rtf(from: NSRange(location: 0, length: $0.length),
                                      documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.declareTypes(rtf == nil ? [.html, .string] : [.html, .rtf, .string], owner: nil)
                pb.setString(html, forType: .html)
                if let rtf { pb.setData(rtf, forType: .rtf) }
                pb.setString(markdown, forType: .string)
                done(true)
            }
        }
    }

    func flash(_ message: String) {
        statusLabel.stringValue = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if self.statusLabel.stringValue == message { self.refresh() }
        }
    }

    @objc func saveSelected() {
        guard let item = selected, item.state == .done else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.baseName + ".md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        if !item.isPasted, let dir = item.fileURL?.deletingLastPathComponent() { panel.directoryURL = dir }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            self.write(item.markdown, to: url)
        }
    }

    @objc func saveAll() {
        let done = items.filter { $0.state == .done }
        guard !done.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Buraya Kaydet"
        panel.message = "\(done.count) Markdown dosyası bu klasöre kaydedilecek"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let dir = panel.url else { return }
            var written: [URL] = []
            for item in done {
                var url = dir.appendingPathComponent(item.baseName + ".md")
                var n = 2
                while FileManager.default.fileExists(atPath: url.path) {
                    url = dir.appendingPathComponent("\(item.baseName) \(n).md")
                    n += 1
                }
                if self.write(item.markdown, to: url) { written.append(url) }
            }
            NSWorkspace.shared.activateFileViewerSelecting(written)
        }
    }

    @discardableResult
    func write(_ text: String, to url: URL) -> Bool {
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            NSAlert(error: error).beginSheetModal(for: window)
            return false
        }
    }

    var targetRow: Int { table.clickedRow >= 0 ? table.clickedRow : table.selectedRow }

    @objc func removeSelected() {
        let row = targetRow
        guard row >= 0, row < rows.count else { return }
        let item = rows.remove(at: row)
        items.removeAll { $0 === item }
        table.reloadData()
        if !rows.isEmpty { table.selectRowIndexes([min(row, rows.count - 1)], byExtendingSelection: false) }
        showSelected()
    }

    @objc func retrySelected() {
        let row = targetRow
        guard row >= 0, row < rows.count, !rows[row].source.isEmpty,
              rows[row].state == .failed || rows[row].state == .done else { return }
        start(rows[row])
        if row == table.selectedRow { showSelected() }
    }

    @objc func revealSelected() {
        let row = targetRow
        guard row >= 0, row < rows.count, !rows[row].isPasted, let url = rows[row].fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc func showGearMenu(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: "Girişte Başlat", action: #selector(toggleLogin), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Pencereyi Gizle (⌥F)", action: #selector(hideWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "MarkItDown Hakkında", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "MarkItDown'dan Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).beginSheetModal(for: window)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let row = targetRow
        let item = row >= 0 && row < rows.count ? rows[row] : nil
        switch menuItem.action {
        case #selector(toggleLogin):
            menuItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
            return true
        case #selector(copyMarkdown), #selector(saveSelected): return selected?.state == .done
        case #selector(copyForWord), #selector(copyPlain): return engineReady && selected?.state == .done
        case #selector(convertClipboard): return engineReady
        case #selector(saveAll): return items.contains { $0.state == .done }
        case #selector(removeSelected): return item != nil
        case #selector(retrySelected):
            return engineReady && item?.source.isEmpty == false && (item?.state == .failed || item?.state == .done)
        case #selector(revealSelected): return item?.fileURL != nil && item?.isPasted == false
        case #selector(openFiles): return engineReady || installing
        case #selector(focusSearch): return !items.isEmpty
        default: return true
        }
    }

    // MARK: Tablo

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        row < rows.count && hits[ObjectIdentifier(rows[row])]?.snippet != nil ? 40 : 26
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("result")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? ResultCell) ?? ResultCell(id)
        let item = rows[row]
        let hit = hits[ObjectIdentifier(item)]
        cell.configure(title: item.name, titleHits: query.tokens.flatMap { item.nameIndex.ranges(of: $0, limit: 20) },
                       snippet: hit?.snippet, snippetHits: hit?.snippetHits ?? [])
        cell.toolTip = item.source
        let (name, color): (String, NSColor) = switch item.state {
        case .waiting: ("clock", .tertiaryLabelColor)
        case .working: ("arrow.triangle.2.circlepath", .secondaryLabelColor)
        case .done: ("checkmark.circle.fill", .systemGreen)
        case .failed: ("exclamationmark.triangle.fill", .systemOrange)
        }
        cell.imageView?.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        cell.imageView?.contentTintColor = color
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !syncingSelection { showSelected() }
    }

    func textDidChange(_ notification: Notification) {
        guard let item = selected, item.state == .done else { return }
        item.markdown = textView.string
        if !query.isEmpty { highlightMatches(scroll: false) }
        refresh()
    }

    // MARK: Arayüz kurulumu

    func buildWindow() {
        window = Panel(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
                       styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                       backing: .buffered, defer: false)
        window.title = "MarkItDown"
        window.isReleasedWhenClosed = false
        // BelgeBul ile aynı: uygulamayı aktive etmeyen, tam ekran uygulamalar dahil
        // her şeyin üzerinde ve tüm masaüstülerinde görünen panel.
        window.isFloatingPanel = true
        window.level = .statusBar
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]
        window.delegate = self
        window.minSize = NSSize(width: 760, height: 420)
        window.contentView = dropView
        window.center()
        window.setFrameAutosaveName("Main")
        dropView.onDrop = { [weak self] in self?.add($0) }
        dropView.onDropImage = { [weak self] in self?.addImage(from: $0) ?? false }
        try? FileManager.default.removeItem(at: Self.pasteDir)

        // Üst çubuk
        let addButton = NSButton(title: "Dosya Ekle…", target: self, action: #selector(openFiles))
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        addButton.imagePosition = .imageLeading
        urlField.placeholderString = "Web sayfası / YouTube bağlantısı + Enter"
        urlField.target = self
        urlField.action = #selector(convertLink)
        urlField.lineBreakMode = .byTruncatingTail
        urlField.usesSingleLineMode = true
        let pasteButton = NSButton(title: "Yapıştır", target: self, action: #selector(smartPaste(_:)))
        pasteButton.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
        pasteButton.imagePosition = .imageLeading
        pasteButton.toolTip = "Panodaki resmi, dosyayı ya da bağlantıyı dönüştür (⌘V)"
        let linkButton = NSButton(title: "Dönüştür", target: self, action: #selector(convertLink))
        clipboardButton.target = self
        clipboardButton.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)
        clipboardButton.imagePosition = .imageLeading
        clipboardButton.toolTip = "Panodaki Markdown'u biçimli metne çevirir; sonra Word / LibreOffice'e ⌘V ile yapıştırın.\nUygulama arka plandayken her yerden: ⌥6"
        let gearButton = NSButton(image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Ayarlar")!,
                                  target: self, action: #selector(showGearMenu(_:)))
        gearButton.toolTip = "Ayarlar"
        let top = NSStackView(views: [addButton, pasteButton, clipboardButton, urlField, linkButton, gearButton])
        top.spacing = 8
        urlField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        // Liste + metin
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 26
        table.addTableColumn(NSTableColumn(identifier: .init("name")))
        table.dataSource = self
        table.delegate = self
        table.onDelete = { [weak self] in self?.removeSelected() }
        table.onType = { [weak self] text in
            guard let self else { return }
            window.makeFirstResponder(searchField)
            (searchField.currentEditor() as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            applyFilter()
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "Finder'da Göster", action: #selector(revealSelected), keyEquivalent: "")
        menu.addItem(withTitle: "Yeniden Dönüştür", action: #selector(retrySelected), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Listeden Kaldır", action: #selector(removeSelected), keyEquivalent: "")
        table.menu = menu
        let listScroll = NSScrollView()
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.drawsBackground = false

        searchField.placeholderString = "Ara  ⌘K"
        searchField.toolTip = "Dosya adında, klasöründe ve dönüştürülen metnin içinde arar.\nBüyük/küçük harf ve Türkçe karakter farkı gözetmez; birden çok kelime yazabilirsiniz.\n↑↓ belge seç · ↩ sonraki eşleşme · ⇧↩ önceki · esc temizle"
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.lineBreakMode = .byTruncatingTail
        noResultsLabel.textColor = .secondaryLabelColor
        noResultsLabel.isHidden = true
        let listPane = NSView()
        for v in [searchField, listScroll, noResultsLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            listPane.addSubview(v)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: listPane.topAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: listPane.leadingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: listPane.trailingAnchor, constant: -8),
            listScroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6),
            listScroll.leadingAnchor.constraint(equalTo: listPane.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: listPane.trailingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: listPane.bottomAnchor),
            noResultsLabel.centerXAnchor.constraint(equalTo: listScroll.centerXAnchor),
            noResultsLabel.topAnchor.constraint(equalTo: listScroll.topAnchor, constant: 24),
        ])
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isEditable = false
        textView.delegate = self
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        let textScroll = NSScrollView()
        textScroll.documentView = textView
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true

        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.addArrangedSubview(listPane)
        splitView.addArrangedSubview(textScroll)
        splitView.setHoldingPriority(.init(260), forSubviewAt: 0)
        listPane.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        textScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true

        // Boş durum
        emptyIcon.contentTintColor = .secondaryLabelColor
        emptyTitle.font = .systemFont(ofSize: 20, weight: .semibold)
        emptySubtitle.alignment = .center
        emptySubtitle.textColor = .secondaryLabelColor
        emptySubtitle.preferredMaxLayoutWidth = 460
        emptySpinner.style = .spinning
        emptySpinner.controlSize = .regular
        emptyButton.target = self
        emptyButton.controlSize = .large
        let emptyStack = NSStackView(views: [emptyIcon, emptySpinner, emptyTitle, emptySubtitle, emptyButton])
        emptyStack.orientation = .vertical
        emptyStack.spacing = 10
        emptyStack.setCustomSpacing(18, after: emptySubtitle)
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyBox.addSubview(emptyStack)
        emptyBox.onClick = { [weak self] in
            if self?.emptyButton.action == #selector(AppDelegate.openFiles) { self?.openFiles() }
        }
        NSLayoutConstraint.activate([
            emptyStack.centerXAnchor.constraint(equalTo: emptyBox.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: emptyBox.centerYAnchor),
            emptyStack.widthAnchor.constraint(lessThanOrEqualTo: emptyBox.widthAnchor, constant: -40),
        ])

        // Alt çubuk
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyButton.toolTip = "Markdown metni olarak kopyala (⇧⌘C)"
        wordButton.image = NSImage(systemSymbolName: "doc.richtext", accessibilityDescription: nil)
        wordButton.toolTip = "Biçimli kopyala: Word, LibreOffice, Pages, e-posta… (⌥⌘C)"
        plainButton.image = NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: nil)
        plainButton.toolTip = "Markdown işaretleri olmadan kopyala: Notlar, mesajlar, formlar… (⌃⌘C)"
        saveButton.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
        for b in [copyButton, plainButton, wordButton, saveButton, saveAllButton] {
            b.target = self
            b.imagePosition = .imageLeading
        }
        let bottom = NSStackView(views: [statusLabel, NSView(), saveAllButton, saveButton, copyButton, plainButton, wordButton])
        bottom.spacing = 8

        let main = NSView()
        for v in [splitView, emptyBox] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            main.addSubview(v)
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: main.topAnchor),
                v.bottomAnchor.constraint(equalTo: main.bottomAnchor),
                v.leadingAnchor.constraint(equalTo: main.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: main.trailingAnchor),
            ])
        }
        splitView.wantsLayer = true
        splitView.layer?.cornerRadius = 8
        splitView.layer?.borderWidth = 1
        splitView.layer?.borderColor = NSColor.separatorColor.cgColor

        for v in [top, main, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            dropView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: dropView.topAnchor, constant: 12),
            top.leadingAnchor.constraint(equalTo: dropView.leadingAnchor, constant: 14),
            top.trailingAnchor.constraint(equalTo: dropView.trailingAnchor, constant: -14),
            main.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            main.leadingAnchor.constraint(equalTo: dropView.leadingAnchor, constant: 14),
            main.trailingAnchor.constraint(equalTo: dropView.trailingAnchor, constant: -14),
            bottom.topAnchor.constraint(equalTo: main.bottomAnchor, constant: 10),
            bottom.leadingAnchor.constraint(equalTo: dropView.leadingAnchor, constant: 14),
            bottom.trailingAnchor.constraint(equalTo: dropView.trailingAnchor, constant: -14),
            bottom.bottomAnchor.constraint(equalTo: dropView.bottomAnchor, constant: -12),
        ])
        dropView.addOverlay()
        refresh()
    }

    func buildMenu() {
        let bar = NSMenu()
        func item(_ title: String, _ action: Selector?, _ key: String = "",
                  _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.tag = tag
            return i
        }
        func sub(_ title: String, _ entries: [NSMenuItem]) {
            let m = NSMenu(title: title)
            entries.forEach(m.addItem)
            let holder = NSMenuItem()
            holder.submenu = m
            bar.addItem(holder)
        }
        sub("MarkItDown", [
            item("MarkItDown Hakkında", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Girişte Başlat", #selector(toggleLogin)),
            .separator(),
            item("MarkItDown'ı Gizle", #selector(hideWindow), "h"),
            item("Diğerlerini Gizle", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            .separator(),
            item("MarkItDown'dan Çık", #selector(NSApplication.terminate(_:)), "q"),
        ])
        sub("Dosya", [
            item("Dosya Ekle…", #selector(openFiles), "o"),
            item("Bağlantı Gir", #selector(focusLink), "l"),
            .separator(),
            item("Kaydet…", #selector(saveSelected), "s"),
            item("Tümünü Kaydet…", #selector(saveAll), "s", [.command, .option]),
            .separator(),
            item("Yeniden Dönüştür", #selector(retrySelected), "r"),
            item("Listeden Kaldır", #selector(removeSelected)),
            .separator(),
            item("Kapat", #selector(NSWindow.performClose(_:)), "w"),
        ])
        sub("Düzen", [
            item("Geri Al", Selector(("undo:")), "z"),
            item("Yinele", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Kes", #selector(NSText.cut(_:)), "x"),
            item("Kopyala", #selector(NSText.copy(_:)), "c"),
            item("Yapıştır", #selector(smartPaste(_:)), "v"),
            item("Tümünü Seç", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Markdown'u Kopyala", #selector(copyMarkdown), "c", [.command, .shift]),
            item("Word için Kopyala", #selector(copyForWord), "c", [.command, .option]),
            item("Düz Metin Olarak Kopyala", #selector(copyPlain), "c", [.command, .control]),
            item("Panodaki Markdown'u Word'e Hazırla", #selector(convertClipboard), "v", [.command, .option]),
            .separator(),
            item("Bul…", #selector(NSTextView.performFindPanelAction(_:)), "f", tag: 1),
            item("Sonrakini Bul", #selector(NSTextView.performFindPanelAction(_:)), "g", tag: 2),
            item("Belgelerde Ara", #selector(focusSearch), "k"),
        ])
        sub("Pencere", [
            item("Küçült", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        NSApp.mainMenu = bar
    }
}

// MARK: - Genel kısayol ve bildirim

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

enum HotKey {
    static var handlers: [UInt32: () -> Void] = [:]
    static var refs: [EventHotKeyRef?] = []

    static func register(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        if handlers.isEmpty {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hotKey = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
                let number = hotKey.id
                DispatchQueue.main.async { HotKey.handlers[number]?() }
                return noErr
            }, 1, &spec, nil, nil)
        }
        let number = UInt32(handlers.count + 1)
        handlers[number] = handler
        var ref: EventHotKeyRef?
        RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x4D_44_4B_59), id: number),
                            GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
    }
}

/// Uygulama arka plandayken kısa süreliğine ekranın üstünde görünen mesaj.
enum Toast {
    static var panel: NSPanel?

    static func show(_ text: String) {
        panel?.orderOut(nil)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        let size = label.fittingSize
        let rect = NSRect(x: 0, y: 0, width: size.width + 40, height: size.height + 24)
        let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let fx = NSVisualEffectView(frame: rect)
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 12
        fx.layer?.masksToBounds = true
        label.frame = NSRect(x: 20, y: 12, width: size.width, height: size.height)
        fx.addSubview(label)
        p.contentView = fx
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: frame.midX - rect.width / 2, y: frame.maxY - rect.height - 40))
        }
        p.orderFrontRegardless()
        panel = p
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            guard panel === p else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; p.animator().alphaValue = 0 }) {
                p.orderOut(nil)
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

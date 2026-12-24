import UIKit

/// Who took a photo and under what license, as recorded on Wikimedia Commons.
struct PhotoCredit: Codable, Hashable {
    /// Commons file name, e.g. "Red_Panda_(24986761703).jpg".
    let file: String
    let author: String
    let license: String
    let licenseURL: URL?
    /// The file's page on Commons, which carries the full attribution.
    let pageURL: URL

    /// "Photo: Jane Smith, CC BY-SA 4.0"
    var line: String {
        let who = author.isEmpty ? "Wikimedia Commons" : author
        return license.isEmpty ? "Photo: \(who)" : "Photo: \(who), \(license)"
    }
}

/// Finds the lead photo of a Wikipedia article, checks that it is a freely licensed file on
/// Wikimedia Commons (not a 'fair use' upload, which can't be reused), records its author and
/// license, and loads it at a standard width with memory and disk caching.
actor WikiImages {
    static let shared = WikiImages()

    /// Wikimedia serves thumbnails at a set of standard widths.
    enum Size: Int { case card = 500, hero = 1280, full = 1920 }

    /// Everything needed to load and credit one article's photo.
    private struct Source: Codable {
        let original: URL
        let width: Int
        let credit: PhotoCredit
    }

    private let session: URLSession
    /// For the sizes that are saved in the photo folder: this one keeps no URL cache, or the
    /// same bytes would be stored twice.
    private let uncached: URLSession
    private let memory = NSCache<NSString, UIImage>()
    private var sources: [String: Source]
    /// The Commons file each saved photo is a copy of, by cache key ("Okapi#500"). When an
    /// article's photo is replaced, the copies of the old file are dropped, so a photo is never
    /// shown under another photo's credit.
    private var savedFrom: [String: String]
    /// Saved copies to fetch again from their article's photo as it is now, by cache key: ones an
    /// earlier version saved without noting their file, and ones deleted because their photo was
    /// replaced. Kept until a fetch works, so being offline loses nothing.
    private var refetch: Set<String>
    private var refetching = false
    private var inflight: [String: Task<UIImage?, Never>] = [:]
    private var resolving: [String: Task<Source?, Never>] = [:]
    /// Wikipedia rate-limits bursts, so at most a few lookups run at once.
    private var activeLookups = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let maxLookups = 3
    private static let defaultsKey = "WikiImages.sources.v2"
    private static let savedFromKey = "WikiImages.savedFrom.v1"
    private static let refetchKey = "WikiImages.refetch.v1"

    init() {
        let config = URLSessionConfiguration.default
        // The URL cache is for full-size photos and Wikipedia lookups. Card and hero photos
        // have the photo folder instead (see `download`).
        config.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 200 << 20)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpAdditionalHeaders = ["User-Agent": "Creaturely/1.0 (iOS; daily animal reader)"]
        config.timeoutIntervalForRequest = 20
        // Wikimedia sets a year-long ID cookie (WMF-Uniq) and others; photos and lookups need
        // none, so none are kept or sent: the requests carry nothing about the reader.
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        // Earlier builds kept them in the shared store: forget them.
        let jar = HTTPCookieStorage.shared
        for cookie in jar.cookies ?? [] where cookie.domain.hasSuffix("wikimedia.org") || cookie.domain.hasSuffix("wikipedia.org") {
            jar.deleteCookie(cookie)
        }
        session = URLSession(configuration: config)
        // A session copies its configuration, so this only changes the second one.
        config.urlCache = nil
        uncached = URLSession(configuration: config)
        memory.countLimit = 80
        // A decoded hero is several megabytes: limit the total as well as the count.
        memory.totalCostLimit = 128 << 20
        // Photo files and credits are resolved at build time (scripts/fetch_photos.py) and
        // bundled, so the app doesn't need to look them up. Runtime lookup is the fallback.
        var known: [String: Source] = [:]
        if let url = Bundle.main.url(forResource: "photos", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let bundled = try? JSONDecoder().decode([String: Source].self, from: data) {
            known = bundled
        }
        // A newer published copy (see ContentSync) covers animals added since this build.
        if let data = ContentSync.cachedPhotos(),
           let published = try? JSONDecoder().decode([String: Source].self, from: data) {
            known.merge(published) { _, published in published }
        }
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode([String: Source].self, from: data) {
            known.merge(saved) { bundled, _ in bundled }
        }
        // Earlier versions kept no note of which file a saved photo came from. Theirs are taken
        // to be copies of the photos known now, so nothing is downloaded a second time.
        let noted = UserDefaults.standard.dictionary(forKey: Self.savedFromKey) as? [String: String]
        var copies = noted ?? [:]
        if noted == nil {
            for (title, source) in known {
                for size in [Size.card, .hero] { copies["\(title)#\(size.rawValue)"] = source.credit.file }
            }
        }
        let listed = UserDefaults.standard.stringArray(forKey: Self.refetchKey)
        var again = Set(listed ?? [])
        // The first time this list is kept, no copy on disk has had its file checked: versions
        // before it went on showing a photo's old copy after the photo was replaced. Each is
        // shown as it is until a copy of the photo known now has been fetched.
        if listed == nil {
            again.formUnion(copies.keys.filter(Self.isSaved))
        }
        // A photo replaced since its copies were saved (by an app update, say): the copies go,
        // and are fetched again from the new photo.
        let current = known.mapValues { $0.credit.file }
        for key in Self.outdatedCopies(savedFrom: copies, current: current) {
            if Self.isSaved(key), let file = Self.diskURL(for: key) {
                try? FileManager.default.removeItem(at: file)
                again.insert(key)
            }
            copies[key] = nil
        }
        if copies != noted { UserDefaults.standard.set(copies, forKey: Self.savedFromKey) }
        if listed.map({ Set($0) }) != again { UserDefaults.standard.set(again.sorted(), forKey: Self.refetchKey) }
        savedFrom = copies
        refetch = again
        sources = known
    }

    // MARK: Public

    func image(for title: String, size: Size) async -> UIImage? {
        let key = "\(title)#\(size.rawValue)"
        if let hit = memory.object(forKey: key as NSString) { return hit }
        if let running = inflight[key] { return await running.value }
        // A saved copy of a file that is no longer this article's photo is passed over.
        let file = savedCopyIsCurrent(key, title: title) ? Self.diskURL(for: key) : nil
        let task = Task<UIImage?, Never> {
            // Card and hero photos are kept on disk, so animals already prepared show their
            // photos without a connection.
            if let file, let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
                return await image.byPreparingForDisplay() ?? image
            }
            guard let data = await self.download(title, size: size),
                  let image = UIImage(data: data) else { return nil }
            return await image.byPreparingForDisplay() ?? image
        }
        inflight[key] = task
        let image = await task.value
        inflight[key] = nil
        if let image {
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            memory.setObject(image, forKey: key as NSString, cost: cost)
        }
        return image
    }

    /// Author and license for the article's photo, or nil if it has no reusable photo.
    func credit(for title: String) async -> PhotoCredit? {
        await source(for: title)?.credit
    }

    /// Whether an animal's card and hero photos are already saved on the device.
    nonisolated func isAvailableOffline(_ title: String) -> Bool {
        [Size.card, .hero].allSatisfy { Self.isSaved("\(title)#\($0.rawValue)") }
    }

    /// Downloads card and hero photos for these animals, one at a time so Wikimedia isn't
    /// flooded. Returns how many of them are now fully available offline.
    @discardableResult
    func makeAvailableOffline(_ titles: [String]) async -> Int {
        var ready = 0
        for title in titles {
            if Task.isCancelled { break }
            if !isAvailableOffline(title) {
                // Only the bytes are saved: decoding photos nobody is looking at yet would fill
                // memory for nothing.
                for size in [Size.card, .hero] { await save(title, size: size) }
            }
            if isAvailableOffline(title) { ready += 1 }
        }
        return ready
    }

    /// Fetches again, one at a time, the saved copies on the `refetch` list, whichever animals
    /// they belong to (met and bookmarked ones too, which the offline list doesn't cover). A copy
    /// is only replaced by a fetch that worked; one an earlier build left in the URL cache costs
    /// no download.
    func refetchCopies() async {
        guard !refetching else { return }
        refetching = true
        defer { refetching = false }
        var tried: Set<String> = []
        while let key = refetch.subtracting(tried).min(), !Task.isCancelled {
            tried.insert(key)
            guard let copy = Self.copy(named: key), copy.size != .full else {
                refetch.remove(key)
                continue
            }
            await save(copy.title, size: copy.size)
        }
        UserDefaults.standard.set(refetch.sorted(), forKey: Self.refetchKey)
    }

    /// Adopts newly published photo files and credits (see ContentSync).
    func updateSources(from data: Data) {
        guard let published = try? JSONDecoder().decode([String: Source].self, from: data) else { return }
        sources.merge(published) { _, published in published }
        // Copies of a photo that has just been replaced go, so the old photo is never shown
        // under the new one's credit. Memory is simply emptied: it fills again from the folder.
        let outdated = Self.outdatedCopies(savedFrom: savedFrom, current: sources.mapValues { $0.credit.file })
        guard !outdated.isEmpty else { return }
        memory.removeAllObjects()
        var dropped = false
        for key in outdated {
            if Self.isSaved(key), let file = Self.diskURL(for: key) {
                try? FileManager.default.removeItem(at: file)
                // Saved again from the new photo straight away: this list has just been
                // downloaded, so there is a connection.
                refetch.insert(key)
                dropped = true
            }
            savedFrom[key] = nil
        }
        UserDefaults.standard.set(savedFrom, forKey: Self.savedFromKey)
        UserDefaults.standard.set(refetch.sorted(), forKey: Self.refetchKey)
        if dropped { Task(priority: .utility) { await self.refetchCopies() } }
    }

    /// Warms the cache for animals the reader is about to see.
    func prefetch(_ titles: [String], size: Size) {
        for title in titles {
            Task { _ = await image(for: title, size: size) }
        }
    }

    // MARK: Loading

    /// Whether the saved copy under `key`, if there is one, is of the file that is the article's
    /// photo now.
    private func savedCopyIsCurrent(_ key: String, title: String) -> Bool {
        guard let from = savedFrom[key], let now = sources[title]?.credit.file else { return true }
        return from == now
    }

    /// Saves one photo for reading offline, without decoding it or keeping it in memory.
    private func save(_ title: String, size: Size) async {
        let key = "\(title)#\(size.rawValue)"
        // Already being loaded for the screen: that saves it too.
        if let running = inflight[key] {
            _ = await running.value
            return
        }
        if savedCopyIsCurrent(key, title: title), !refetch.contains(key), Self.isSaved(key) { return }
        _ = await download(title, size: size)
    }

    /// Fetches a photo's bytes. Card and hero sizes are saved in the photo folder, with a note
    /// of the file they are a copy of.
    private func download(_ title: String, size: Size) async -> Data? {
        guard let source = await self.source(for: title) else { return nil }
        let url = Self.url(for: source, width: size.rawValue)
        if size == .full {
            let answer = try? await session.data(from: url)
            return Self.photo(answer)
        }
        // An earlier build may have left this photo in the URL cache. That copy is used before
        // anything is downloaded, so what loaded without a connection still does.
        var kept = URLRequest(url: url)
        kept.cachePolicy = .returnCacheDataDontLoad
        let cached = try? await session.data(for: kept)
        var bytes = Self.photo(cached)
        if bytes == nil {
            let fresh = try? await uncached.data(from: url)
            bytes = Self.photo(fresh)
        }
        guard let data = bytes else { return nil }
        // The article's photo was replaced while this one was on its way (see `updateSources`):
        // the new one is fetched instead, so the old photo is neither saved nor shown under the
        // new credit.
        if let now = sources[title], now.credit.file != source.credit.file {
            return await download(title, size: size)
        }
        let key = "\(title)#\(size.rawValue)"
        if let file = Self.diskURL(for: key), (try? data.write(to: file, options: .atomic)) != nil {
            savedFrom[key] = source.credit.file
            UserDefaults.standard.set(savedFrom, forKey: Self.savedFromKey)
            if refetch.remove(key) != nil {
                UserDefaults.standard.set(refetch.sorted(), forKey: Self.refetchKey)
                // Anything drawn from the old copy is loaded again from this one.
                memory.removeObject(forKey: key as NSString)
            }
        }
        return data
    }

    /// The body of an answer from Wikimedia, if it is a photo.
    private static func photo(_ answer: (Data, URLResponse)?) -> Data? {
        guard let (data, response) = answer,
              (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
              UIImage(data: data) != nil else { return nil }
        return data
    }

    // MARK: Resolving

    private func source(for title: String) async -> Source? {
        if let known = sources[title] { return known }
        if let running = resolving[title] { return await running.value }
        let task = Task<Source?, Never> { await self.resolve(title) }
        resolving[title] = task
        let source = await task.value
        resolving[title] = nil
        if let source {
            sources[title] = source
            if let data = try? JSONEncoder().encode(sources) {
                UserDefaults.standard.set(data, forKey: Self.defaultsKey)
            }
        }
        return source
    }

    private func resolve(_ title: String) async -> Source? {
        await acquireLookup()
        defer { releaseLookup() }
        let path = Self.pathComponent(title)

        // 1. The article's lead image.
        var file: String?
        if let summary: Summary = await fetch("https://en.wikipedia.org/api/rest_v1/page/summary/\(path)"),
           let lead = summary.originalimage?.source, lead.contains("/wikipedia/commons/") {
            file = Self.fileName(fromUploadURL: lead)
        }
        // 2. A lead image hosted on English Wikipedia itself is usually 'fair use' and can't be
        //    reused, so take the first Commons photo in the article instead.
        if file == nil, let media: MediaList = await fetch("https://en.wikipedia.org/api/rest_v1/page/media-list/\(path)") {
            file = media.items.first { item in
                item.type == "image" && (item.srcset?.contains { $0.src.contains("/wikipedia/commons/") } ?? false)
            }?.title.replacingOccurrences(of: "File:", with: "")
        }
        guard let file else { return nil }

        // 3. Size and license from Commons.
        let fileTitle = "File:" + file
        guard let encoded = fileTitle.addingPercentEncoding(withAllowedCharacters: Self.querySafe),
              let info: CommonsQuery = await fetch("https://commons.wikimedia.org/w/api.php?action=query&format=json&formatversion=2&prop=imageinfo&iiprop=url%7Csize%7Cextmetadata&titles=\(encoded)"),
              let ii = info.query?.pages.first?.imageinfo?.first,
              let original = URL(string: ii.url) else { return nil }
        let meta = ii.extmetadata ?? [:]
        let license = Self.plain(meta["LicenseShortName"]?.value)
        guard !license.lowercased().contains("fair use"), !license.lowercased().contains("non-free") else { return nil }
        // Some files name their author only in the attribution line their license asks for.
        var author = Self.plain(meta["Artist"]?.value)
        if author.isEmpty { author = Self.plain(meta["Attribution"]?.value) }
        let credit = PhotoCredit(
            file: file,
            author: Self.shortened(author),
            license: license,
            licenseURL: meta["LicenseUrl"]?.value.flatMap { URL(string: Self.plain($0)) },
            pageURL: URL(string: ii.descriptionurl ?? "") ?? URL(string: "https://commons.wikimedia.org/wiki/\(Self.pathComponent(fileTitle))")!)
        return Source(original: original, width: ii.width ?? 0, credit: credit)
    }

    private func fetch<T: Decodable>(_ urlString: String) async -> T? {
        guard let url = URL(string: urlString) else { return nil }
        for attempt in 0..<4 {
            guard let (data, response) = try? await session.data(from: url) else { return nil }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            if status == 429 || status >= 500 {
                try? await Task.sleep(for: .seconds(Double(1 << attempt)))
                continue
            }
            return try? JSONDecoder().decode(T.self, from: data)
        }
        return nil
    }

    private func acquireLookup() async {
        if activeLookups < maxLookups {
            activeLookups += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func releaseLookup() {
        if waiting.isEmpty {
            activeLookups -= 1
        } else {
            waiting.removeFirst().resume()
        }
    }

    // MARK: Helpers

    /// Saved photos live in Application Support (not Caches, which iOS may empty) and are
    /// excluded from backups, since they can always be downloaded again.
    private static let photoDirectory: URL? = {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                          appropriateFor: nil, create: true) else { return nil }
        var dir = support.appendingPathComponent("Photos", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }()

    private static func diskURL(for key: String) -> URL? {
        photoDirectory?.appendingPathComponent(ContentSync.hash(Data(key.utf8)) + ".img")
    }

    /// Whether a copy is saved in the photo folder under this cache key.
    private static func isSaved(_ key: String) -> Bool {
        diskURL(for: key).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    private static let pathSafe = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.()'")

    private static let querySafe = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.~:()")

    private static func pathComponent(_ title: String) -> String {
        title.replacingOccurrences(of: " ", with: "_")
            .addingPercentEncoding(withAllowedCharacters: pathSafe) ?? title
    }

    /// ".../commons/a/ab/File.jpg" or ".../commons/thumb/a/ab/File.jpg/320px-File.jpg" -> "File.jpg"
    private static func fileName(fromUploadURL s: String) -> String? {
        guard let url = URL(string: s) else { return nil }
        let parts = url.pathComponents
        if let i = parts.firstIndex(of: "thumb"), parts.count > i + 3 { return parts[i + 3] }
        return parts.last
    }

    private static func url(for source: Source, width: Int) -> URL {
        photoURL(original: source.original, originalWidth: source.width, width: width)
    }

    /// Original when it's already small enough; otherwise a standard-width Commons thumbnail.
    static func photoURL(original address: URL, originalWidth: Int, width: Int) -> URL {
        // Wikimedia now appends tracking parameters (?utm_source=...) to file URLs; a thumbnail
        // path built on top of them is rejected, so drop the query first.
        var bare = URLComponents(url: address, resolvingAgainstBaseURL: false)
        bare?.query = nil
        let original = bare?.url ?? address
        // An SVG is never loaded as it is, however small: UIImage can't read one. Commons draws
        // it as a PNG at any width (the ".png" below).
        let isSVG = original.pathExtension.lowercased() == "svg"
        if originalWidth > 0, originalWidth <= width, !isSVG { return original }
        var s = original.absoluteString
        guard let range = s.range(of: "/wikipedia/commons/") else { return original }
        s.replaceSubrange(range, with: "/wikipedia/commons/thumb/")
        let name = original.lastPathComponent
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? original.lastPathComponent
        let suffix = name.lowercased().hasSuffix(".svg") || name.lowercased().hasSuffix(".tif")
            || name.lowercased().hasSuffix(".tiff") ? ".png" : ""
        return URL(string: s + "/\(width)px-" + name + suffix) ?? original
    }

    /// Commons metadata is HTML; reduce it to plain text.
    private static func plain(_ html: String?) -> String {
        guard var s = html else { return "" }
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, char) in [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">")] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A long author line is cut at a word and marked as cut, not stopped mid-name.
    static func shortened(_ s: String, to limit: Int = 80) -> String {
        guard s.count > limit else { return s }
        var head = s.prefix(limit)
        if let space = head.lastIndex(of: " ") { head = head[..<space] }
        while let last = head.last, " ,;:".contains(last) { head.removeLast() }
        return String(head) + "…"
    }

    /// The article and size a cache key names: "Okapi#500" -> ("Okapi", .card).
    static func copy(named key: String) -> (title: String, size: Size)? {
        guard let mark = key.lastIndex(of: "#"), let width = Int(key[key.index(after: mark)...]),
              let size = Size(rawValue: width) else { return nil }
        return (String(key[..<mark]), size)
    }

    /// The saved copies (by cache key, "Okapi#500") that are of a different file from the one
    /// that is now their article's photo (`current`, by article title).
    static func outdatedCopies(savedFrom: [String: String], current: [String: String]) -> [String] {
        var outdated: [String] = []
        for (key, from) in savedFrom {
            guard let mark = key.lastIndex(of: "#"), let now = current[String(key[..<mark])],
                  now != from else { continue }
            outdated.append(key)
        }
        return outdated
    }

    // MARK: API shapes

    private struct Summary: Decodable {
        struct Image: Decodable { let source: String }
        let originalimage: Image?
    }

    private struct MediaList: Decodable {
        struct Item: Decodable {
            struct Src: Decodable { let src: String }
            let title: String
            let type: String
            let srcset: [Src]?
        }
        let items: [Item]
    }

    private struct CommonsQuery: Decodable {
        struct Query: Decodable { let pages: [Page] }
        struct Page: Decodable { let imageinfo: [Info]? }
        struct Info: Decodable {
            let url: String
            let descriptionurl: String?
            let width: Int?
            let extmetadata: [String: Meta]?
        }
        /// Values are almost always strings; anything else is ignored rather than failing the decode.
        struct Meta: Decodable {
            let value: String?
            private enum Key: CodingKey { case value }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Key.self)
                value = try? c.decode(String.self, forKey: .value)
            }
        }
        let query: Query?
    }
}

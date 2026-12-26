import Foundation

struct Package: Identifiable, Hashable {
    enum Kind: String { case formula, cask }
    let name: String
    /// Every installed version, in the order `brew list --versions` prints them (not sorted).
    let versions: [String]
    let kind: Kind
    var latest: String?
    /// The version in use: the target of `<prefix>/opt/<name>` for formulae. Nil when unknown.
    var active: String?
    var pinned = false
    /// Installed from a tap that is neither official nor trusted: brew refuses to load it.
    var untrusted = false
    /// Ids ("formula:openssl@4") of the packages it needs directly, from its install receipt.
    var deps: [String] = []
    /// False when brew installed it only as a dependency.
    var onRequest = true
    /// A dependency nothing installed needs, that brew would let go (see `Brew.markNotNeeded`).
    var notNeeded = false
    var tap: String?
    /// Earliest known install date (Cellar/Caskroom folder creation, or active receipt time).
    var installedAt: Date?
    /// When the active installed version was installed/updated (from its install receipt).
    var updatedAt: Date?
    var pouredFromBottle: Bool?
    /// Local formula/cask `.rb` path from the receipt, used for third-party tap metadata.
    var sourcePath: String?
    var id: String { "\(kind.rawValue):\(name)" }
    var version: String { versions.joined(separator: " ") }
    /// Active version first, then the others, so the version in use is always the first one shown.
    var displayVersions: [String] {
        guard let active, versions.contains(active) else { return versions }
        return [active] + versions.filter { $0 != active }
    }
    /// brew calls it outdated, yet its latest version is older than every installed one: Homebrew moved the
    /// formula back on purpose (openssl@3 went from 3.6 to the 3.5 LTS series).
    // ponytail: plain numeric string compare; "1.0.0" sorts below "1.0.0-rc1", parse versions if that ever shows up.
    var isDowngrade: Bool {
        guard let latest else { return false }
        return versions.allSatisfy { latest.compare($0, options: .numeric) == .orderedAscending }
    }
}

/// A label on a Discover row: license, status, warnings. `help` is the hover text.
struct Tag: Hashable {
    enum Tone { case plain, warning, error }
    let text: String
    var tone = Tone.plain
    var help = ""
}

struct SearchResult: Identifiable, Hashable {
    let name: String
    let kind: Package.Kind
    let desc: String
    var homepage = ""
    var version = ""
    var tags: [Tag] = []
    /// The GitHub/GitLab/Codeberg project the download comes from, when the homepage is elsewhere.
    var forge = ""
    /// Why brew refuses to install it; nil when it can be installed.
    var disabled: String?
    /// Lowercased once here: lowercasing 16,000 entries on every keystroke made typing lag.
    let lowerName: String, lowerDesc: String
    init(name: String, kind: Package.Kind, desc: String = "", homepage: String = "") {
        self.name = name; self.kind = kind; self.desc = desc; self.homepage = homepage
        lowerName = String(name.split(separator: "/").last ?? Substring(name)).lowercased()
        lowerDesc = desc.lowercased()
    }
    var id: String { "\(kind.rawValue):\(name)" }
    /// brew list shows short names, so "installed" is decided on the part after the last "/".
    var shortName: String { String(name.split(separator: "/").last ?? Substring(name)) }
}

struct BrewResult {
    let status: Int32
    let output: String
}

struct CleanupPreview {
    let count: Int
    /// brew's own line, e.g. "This operation would free approximately 17.6GB of disk space."
    let summary: String?
}

/// What `brew uninstall --dry-run` says an uninstall would do.
struct UninstallPreview {
    let packages: [Package]
    let command: [String]
    /// Formulae nothing else needs once they are gone: brew removes them too (unless HOMEBREW_NO_AUTOREMOVE is set).
    var autoremove: [String] = []
    /// Why brew refuses, e.g. "It is required by graphviz and librsvg, which are currently installed."
    var refusal: String?
}

/// What `brew upgrade --dry-run` says a `brew upgrade …` would do.
struct UpgradePreview {
    var command = ["upgrade"]             // what Confirm runs
    var upgrades: [String] = []           // packages asked for: "llvm@21 21.1.8 -> 21.1.8_1", or "tree 2.3.2" to install
    var dependencyUpgrades: [String] = [] // pulled in: "node 26.8.2 -> 26.12.0"
    var dependentUpgrades: [String] = []  // packages that use it: "codeburn 0.9.24 -> 0.9.27"
    var newDependencies: [String] = []    // "esbuild 0.28.2"
    var deprecated: [String] = []         // "gemini-cli (deprecated)"
    /// brew's one-line warnings, e.g. "pkgconf would be reinstalled due to macOS version mismatch".
    var notes: [String] = []
    /// Formulae that would compile; nil when that could not be checked.
    var sourceBuilds: [String]? = []

    /// Every formula/cask name the command would touch (first word of each entry).
    var names: [String] {
        (upgrades + dependencyUpgrades + dependentUpgrades + newDependencies)
            .compactMap { $0.split(separator: " ").first.map(String.init) }
    }

    /// Only the one package asked for changes, from a bottle, with nothing for brew to warn about.
    var isPlainSingleUpdate: Bool {
        upgrades.count == 1 && dependencyUpgrades.isEmpty && dependentUpgrades.isEmpty && newDependencies.isEmpty
            && deprecated.isEmpty && notes.isEmpty && sourceBuilds == []
    }

    var headline: String {
        let verb = command.first == "install" ? "Install" : "Update"
        guard !upgrades.isEmpty else { return "Nothing to \(verb.lowercased())" }
        let targets = command.dropFirst().filter { !$0.hasPrefix("-") }
        if targets.count == 1 { return "\(verb) \(targets[0])?" }
        return "\(verb) \(upgrades.count) \(upgrades.count == 1 ? "package" : "packages")?"
    }
}

enum Brew {
    /// `BODEGA_BREW` swaps in a stand-in script for tests (e.g. to see whether a confirmation fires).
    static let path = ProcessInfo.processInfo.environment["BODEGA_BREW"]
        ?? ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
        ?? "/opt/homebrew/bin/brew"

    /// Runs brew; stdout and stderr are merged so the log shows everything brew says.
    /// `onStart` hands out the process (for Cancel); `onLine` gets each line as brew prints it.
    static func run(_ args: [String],
                    onStart: @MainActor (Process) -> Void = { _ in },
                    onLine: @MainActor (String) -> Void = { _ in }) async -> BrewResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["HOMEBREW_NO_COLOR"] = "1"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        // Set before run() so an early exit cannot be missed; AsyncStream buffers the value.
        let exited = AsyncStream<Int32> { c in
            p.terminationHandler = { c.yield($0.terminationStatus); c.finish() }
        }
        do { try p.run() } catch {
            return BrewResult(status: -1, output: "Failed to launch \(path): \(error)")
        }
        await onStart(p)
        var lines: [String] = []
        do {
            for try await line in pipe.fileHandleForReading.bytes.lines {
                lines.append(line)
                await onLine(line)
            }
        } catch {
            lines.append("Reading brew output failed: \(error)")
        }
        var status: Int32 = -1
        for await s in exited { status = s }
        return BrewResult(status: status, output: lines.joined(separator: "\n"))
    }

    /// stdout only, for JSON commands (brew prints progress on stderr).
    static func json(_ args: [String]) async throws -> [String: Any] {
        let (_, data) = try await stdout(args)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// Exit status + stdout; stderr is dropped so brew's errors can never be parsed as data.
    static func stdout(_ args: [String], onStart: @MainActor (Process) -> Void = { _ in }) async throws -> (Int32, Data) {
        let r = try await capture(args, onStart: onStart)
        return (r.status, r.out)
    }

    /// stdout and stderr kept apart. Both pipes are read on detached tasks so a full pipe cannot stall brew.
    /// `onStart` hands out the process before waiting for exit so Cancel can interrupt long dry runs.
    static func capture(_ args: [String],
                        onStart: @MainActor (Process) -> Void = { _ in }) async throws -> (status: Int32, out: Data, err: Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let exited = AsyncStream<Int32> { c in
            p.terminationHandler = { c.yield($0.terminationStatus); c.finish() }
        }
        try p.run()
        await onStart(p)
        let outHandle = out.fileHandleForReading, errHandle = err.fileHandleForReading
        async let outData = Task.detached { outHandle.readDataToEndOfFile() }.value
        async let errData = Task.detached { errHandle.readDataToEndOfFile() }.value
        let (data, errBytes) = await (outData, errData)
        var status: Int32 = -1
        for await s in exited { status = s }
        return (status, data, errBytes)
    }

    static let cacheDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOMEBREW_CACHE"]
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/Homebrew").path)

    /// Every formula and cask in Homebrew's official taps, read from the package list `brew update` keeps in
    /// its cache, so search is instant and runs no brew process. Falls back to the names-only lists; empty when
    /// neither is there yet. Third-party taps are not in it.
    /// ponytail: reads brew's internal cache format (api/internal/packages.<tag>.jws.json); if brew changes it,
    /// only names show until this is updated.
    static func catalog() -> [SearchResult] {
        let api = cacheDir.appendingPathComponent("api")
        let internalDir = api.appendingPathComponent("internal")
        let files = (try? FileManager.default.contentsOfDirectory(at: internalDir, includingPropertiesForKeys: nil)) ?? []
        if let file = files.first(where: { $0.lastPathComponent.hasPrefix("packages.") && $0.pathExtension == "json" }),
           let data = try? Data(contentsOf: file) {
            let all = parseCatalog(data)
            if !all.isEmpty { return all }
        }
        func names(_ file: String, _ kind: Package.Kind) -> [SearchResult] {
            let text = (try? String(contentsOf: api.appendingPathComponent(file), encoding: .utf8)) ?? ""
            return parseNames(text).map { SearchResult(name: $0, kind: kind) }
        }
        return (names("formula_names.txt", .formula) + names("cask_names.txt", .cask)).sorted { $0.name < $1.name }
    }

    /// The signed package list: {"payload": "<JSON text>"}, whose "formulae" and "casks" map name → details.
    /// About 2,600 casks, nearly all fonts, have no description: their display name ("names") stands in.
    /// `today` (YYYY-MM-DD) decides whether a dated deprecation or disabling has started.
    static func parseCatalog(_ data: Data, today: String = String(ISO8601DateFormatter().string(from: Date()).prefix(10)))
        -> [SearchResult] {
        guard let outer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = (outer["payload"] as? String)?.data(using: .utf8),
              let p = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return [] }
        func entries(_ key: String, _ kind: Package.Kind) -> [SearchResult] {
            (p[key] as? [String: [String: Any]] ?? [:]).map { catalogEntry($0.key, kind, $0.value, today: today) }
        }
        return (entries("formulae", .formula) + entries("casks", .cask)).sorted { $0.name < $1.name }
    }

    static func catalogEntry(_ name: String, _ kind: Package.Kind, _ v: [String: Any], today: String) -> SearchResult {
        var desc = v["desc"] as? String ?? ""
        if desc.isEmpty, let display = (v["names"] as? [String])?.first {
            desc = name.hasPrefix("font-") ? "\(display) (font)" : display
        }
        let homepage = v["homepage"] as? String ?? ""
        var r = SearchResult(name: name, kind: kind, desc: desc, homepage: homepage)
        let formula = kind == .formula
        r.version = (formula ? v["stable_version"] : v["version"]).map { "\($0)" }?
            .split(separator: ",").first.map(String.init) ?? ""

        if formula, let license = v["license"], !(license is NSNull) {
            let (full, count) = licenseText(license)
            var short = full.count <= 30 ? full
                : count > 1 ? "\(count) licenses"
                : full.components(separatedBy: " with ").first.map { "\($0) + exception" } ?? full
            if short.count > 30 { short = "license" }  // a few very long SPDX names: the hover text has it
            r.tags.append(Tag(text: short, help: short == full ? "" : full))
        }
        // Dated deprecations announce the future: only one whose date has passed counts.
        func started(_ key: String) -> String? {
            guard let args = v[key] as? [String: Any] else { return nil }
            if let date = args[":date"] as? String, date > today { return nil }
            return reason(args[":because"])
        }
        if let why = started("disable_args") {
            r.disabled = why
            r.tags.append(Tag(text: why.count <= 22 ? "disabled: \(why)" : "disabled", tone: .error,
                              help: "brew will not install it: \(why)"))
        } else if let why = started("deprecate_args") {
            r.tags.append(Tag(text: why.count <= 22 ? "deprecated: \(why)" : "deprecated", tone: .warning,
                              help: "Deprecated: \(why). brew may disable it later."))
        }
        if formula {
            if v["bottle_checksum"] == nil {
                r.tags.append(Tag(text: "no bottle for this Mac", tone: .warning,
                                  help: "No ready-made build for this Mac: brew would compile it, or refuse it (Linux-only)"))
            }
            if v["keg_only_args"] != nil {
                r.tags.append(Tag(text: "keg-only", help: "Not linked into Homebrew's bin folder; use its full path"))
            }
            if v["service_args"] != nil || v["service_run_args"] != nil {
                r.tags.append(Tag(text: "runs a service", help: "Can run in the background with brew services"))
            }
        } else {
            if v["caveats_rosetta"] as? Bool == true {
                r.tags.append(Tag(text: "needs Rosetta", tone: .warning, help: "Intel-only app: runs through Rosetta 2"))
            }
            if v["auto_updates"] as? Bool == true {
                r.tags.append(Tag(text: "updates itself", help: "The app updates itself; Update all leaves it alone"))
            }
        }
        if !isForge(homepage), let url = ((formula ? v["stable_url_args"] : v["url_args"]) as? [Any])?.first as? String {
            r.forge = forgeProject(url) ?? ""
        }
        return r
    }

    /// SPDX text of brew's license value, and how many licenses it names.
    /// "MIT"; {":any_of": [a, b]} → "a or b"; {":all_of": …} → "a and b"; {"GPL-3.0": {":with": x}} → "GPL-3.0 with x".
    static func licenseText(_ v: Any) -> (String, Int) {
        if let s = v as? String { return (s.hasPrefix(":") ? reason(s) : s, 1) }
        guard let d = v as? [String: Any], let (key, value) = d.first else { return ("", 0) }
        if key == ":any_of" || key == ":all_of", let list = value as? [Any] {
            let parts = list.map(licenseText)
            return (parts.map(\.0).joined(separator: key == ":any_of" ? " or " : " and "), parts.map(\.1).reduce(0, +))
        }
        if let with = (value as? [String: Any])?[":with"] as? String { return ("\(key) with \(with)", 1) }
        return (key, 1)
    }

    /// ":fails_gatekeeper_check" → "fails gatekeeper check"; a custom message stays as written.
    static func reason(_ v: Any?) -> String {
        guard let s = v as? String, !s.isEmpty else { return "no reason given" }
        return s.hasPrefix(":") ? s.dropFirst().replacingOccurrences(of: "_", with: " ") : s
    }

    static let forgeHosts = ["github.com", "gitlab.com", "codeberg.org"]
    static func siteName(_ url: String) -> String {
        url.contains("codeberg.org") ? "Codeberg" : url.contains("gitlab.com") ? "GitLab" : "GitHub"
    }

    static func isForge(_ url: String) -> Bool {
        URL(string: url)?.host().map { forgeHosts.contains($0.replacingOccurrences(of: "www.", with: "")) } ?? false
    }

    /// "https://github.com/OSGeo/gdal/releases/download/…" → "https://github.com/OSGeo/gdal".
    static func forgeProject(_ url: String) -> String? {
        guard isForge(url), let u = URL(string: url), let host = u.host() else { return nil }
        let parts = u.path.split(separator: "/").prefix(2)
        guard parts.count == 2 else { return nil }
        let repo = parts[1].hasSuffix(".git") ? parts[1].dropLast(4) : parts[1]
        return "https://\(host.replacingOccurrences(of: "www.", with: ""))/\(parts[0])/\(repo)"
    }

    /// What a link shows: the domain, or "github.com/owner/repo" for a project page.
    static func linkLabel(_ url: String) -> String {
        guard let u = URL(string: url), let host = u.host()?.replacingOccurrences(of: "www.", with: "") else { return url }
        guard forgeHosts.contains(host) else { return host }
        return ([host] + u.path.split(separator: "/").prefix(2).map(String.init)).joined(separator: "/")
    }

    /// Name matches first (an exact one on top), then packages whose description mentions the query.
    static func match(_ all: [SearchResult], _ query: String) -> [SearchResult] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        let byName = all.filter { $0.lowerName.contains(q) }
        let byDesc = all.filter { !$0.lowerName.contains(q) && $0.lowerDesc.contains(q) }
        return exactFirst(byName, q) + byDesc
    }

    /// An exact name match goes on top: searching "tree" should not bury `tree` under `as-tree`.
    static func exactFirst(_ results: [SearchResult], _ query: String) -> [SearchResult] {
        let q = query.lowercased()
        return results.filter { $0.shortName.lowercased() == q } + results.filter { $0.shortName.lowercased() != q }
    }

    /// `brew upgrade --dry-run` (and `brew install --dry-run`) stdout: "==> " section headers, then entries. Hint lines mixed into a
    /// section ("Some casks with `auto_updates true` …") are skipped because they do not have an entry's shape.
    /// brew's own "would build from source" section is ignored: it only covers the packages asked for,
    /// not their dependencies (see `sourceBuilds(_:)`).
    /// `err` is brew's stderr: one-line warnings become notes; block headers ("…not trusted:") are skipped.
    static func parseUpgradeDryRun(_ out: String, err: String = "") -> UpgradePreview {
        enum Section { case upgrades, dependencyUpgrades, dependentUpgrades, dependencies, deprecated }
        var p = UpgradePreview()
        var section: Section?
        for line in parseNames(out) {
            if line.hasPrefix("==>") {
                section = line.contains("Deprecated or disabled") ? .deprecated
                    : line.contains("Would install") ? (line.contains("dependenc") ? .dependencies : .upgrades)
                    : !line.contains("Would upgrade") ? nil
                    : line.contains("dependent") ? .dependentUpgrades
                    : line.contains("dependenc") ? .dependencyUpgrades : .upgrades
                continue
            }
            let words = line.split(separator: " ").map(String.init)
            let upgrade = words.count >= 4 && words[2] == "->" ? words.prefix(4).joined(separator: " ") : nil
            switch section {
            case .upgrades:
                // brew install --dry-run lists what it installs as "tree 2.3.2" (formula) or "iterm2" (cask).
                if let upgrade { p.upgrades.append(upgrade) } else if words.count <= 2 { p.upgrades.append(words.joined(separator: " ")) }
            case .dependencyUpgrades: if let upgrade { p.dependencyUpgrades.append(upgrade) }
            case .dependentUpgrades: if let upgrade { p.dependentUpgrades.append(upgrade) }
            case .dependencies where words.count == 2: p.newDependencies.append(words.joined(separator: " "))
            case .deprecated where words.count <= 2 && !line.contains("`"): p.deprecated.append(line)
            default: break
            }
        }
        p.notes = parseWarnings(err)
        return p
    }

    /// Parses `Warning:` blocks from brew's stderr, keeping multi-line warnings intact and skipping
    /// the boilerplate untrusted-taps block (already labelled in the table).
    static func parseWarnings(_ err: String) -> [String] {
        var notes: [String] = []
        var current: [String]?
        func flush() {
            guard let lines = current else { return }
            if !lines[0].hasPrefix("The following taps are not trusted:") {
                notes.append(lines.joined(separator: "\n"))
            }
            current = nil
        }
        for raw in err.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("Error: ") {
                flush()
            } else if trimmed.hasPrefix("Warning: ") {
                flush()
                current = [String(trimmed.dropFirst("Warning: ".count))]
            } else if current != nil {
                current?.append(String(raw))
            }
        }
        flush()
        return notes
    }

    /// A formula compiles when it comes from an official tap and brew has no bottle it would pour on this Mac.
    /// brew decides that itself (`Formula#bottled?`): on macOS it also takes a bottle built for an older macOS,
    /// which a check of the bottle list against this Mac's tag missed. Third-party taps are skipped: they
    /// download ready-made binaries rather than bottles. A formula brew cannot load is skipped too.
    /// Names are passed as arguments, never put into the Ruby code.
    static let sourceBuildScript = """
        ARGV.each do |n|
          f = begin
            Formula[n]
          rescue StandardError
            next
          end
          puts "source: #{f.name}" if f.tap&.official? && !f.bottled?
        end
        puts "checked"
        """

    static func sourceBuilds(_ names: [String], onStart: @MainActor (Process) -> Void = { _ in }) async -> [String]? {
        guard let (_, out) = try? await stdout(["ruby", "-e", sourceBuildScript] + names, onStart: onStart) else { return nil }
        return parseSourceBuilds(String(decoding: out, as: UTF8.self))
    }

    /// nil when the script did not get to its last line (brew failed): "could not check", never "none".
    static func parseSourceBuilds(_ out: String) -> [String]? {
        let lines = parseNames(out)
        guard lines.last == "checked" else { return nil }
        return lines.compactMap { $0.hasPrefix("source: ") ? String($0.dropFirst("source: ".count)) : nil }
    }

    /// Dry run of `command` plus the bottle check over every formula it would touch.
    static func previewUpgrade(_ command: [String],
                               onStart: @MainActor (Process) -> Void = { _ in },
                               isCancelled: @MainActor () -> Bool = { false }) async -> UpgradePreview {
        let r = try? await capture(command + ["--dry-run"], onStart: onStart)
        var p = parseUpgradeDryRun(String(decoding: r?.out ?? Data(), as: UTF8.self),
                                   err: String(decoding: r?.err ?? Data(), as: UTF8.self))
        p.command = command
        guard !p.names.isEmpty, await !isCancelled() else { return p }
        p.sourceBuilds = await sourceBuilds(p.names, onStart: onStart)
        return p
    }

    /// One name per line (`brew search`, `brew list --pinned`). A search with no match exits 1 with empty stdout.
    static func parseNames(_ out: String) -> [String] {
        out.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// `brew cleanup -n`: one "Would remove: …" line per entry, plus a summary line when anything is found.
    static func parseCleanup(_ out: String) -> CleanupPreview {
        let lines = parseNames(out)
        let summary = lines.first { $0.contains("would free approximately") }
        return CleanupPreview(count: lines.filter { $0.hasPrefix("Would remove:") }.count,
                              summary: summary.map { $0.replacingOccurrences(of: "==> ", with: "") })
    }

    /// `brew autoremove -n`: empty when nothing is unneeded; otherwise "==> Would autoremove N unneeded …:"
    /// followed by one formula name per line (see Homebrew's `Cleanup.autoremove`).
    static func parseAutoremove(_ out: String) -> [String] {
        var inList = false
        var names: [String] = []
        for line in parseNames(out) {
            if line.hasPrefix("==>") {
                inList = line.contains("Would autoremove")
                continue
            }
            if inList { names.append(line) }
        }
        return names
    }

    /// `brew uninstall --dry-run`: stdout ends with the same list as `brew autoremove -n` (the files it would
    /// remove come first). A refusal comes on stderr: "Error: Refusing to uninstall <keg>\nbecause it is
    /// required by …, which are currently installed.\nYou can override this and force removal with: …".
    /// Single-package refusals drop the leading path (the title already names it); multi-package refusals keep
    /// the refused formula names so the user sees which package(s) in the selection blocked removal.
    static func parseUninstallDryRun(_ packages: [Package], command: [String] = [], out: String, err: String) -> UninstallPreview {
        let cmd = command.isEmpty ? Self.command("uninstall", packages) : command
        var p = UninstallPreview(packages: packages, command: cmd, autoremove: parseAutoremove(out))
        guard let error = err.range(of: "Error: ") else { return p }
        let text = shortenNames(err[error.upperBound...].components(separatedBy: "You can override")[0]
            .split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces))
        if packages.count == 1, let because = text.range(of: "because ") {
            let reason = text[because.upperBound...]
            p.refusal = reason.prefix(1).uppercased() + reason.dropFirst()
        } else {
            p.refusal = text.replacingOccurrences(of: #"/\S+/Cellar/([^/\s]+)/[^\s,]+"#, with: "$1", options: .regularExpression)
        }
        return p
    }

    /// "required to build a, b, c, d, e, f and g, which are…" → "…a, b, c, d, e and 2 more, which are…"
    /// (cmake's list named 41 packages). Also "required by …"; any other text stays as it is.
    static func shortenNames(_ text: String, keep: Int = 5) -> String {
        guard let start = text.range(of: "required to build ") ?? text.range(of: "required by "),
              let end = text.range(of: ", which ", range: start.upperBound..<text.endIndex) else { return text }
        let names = text[start.upperBound..<end.lowerBound].replacingOccurrences(of: " and ", with: ", ")
            .components(separatedBy: ", ")
        guard names.count > keep + 1 else { return text }  // "and 1 more" would save nothing
        return text.replacingCharacters(in: start.upperBound..<end.lowerBound,
                                        with: names.prefix(keep).joined(separator: ", ") + " and \(names.count - keep) more")
    }

    /// `brew uninstall --dry-run` for one or more packages; nil when brew could not be started.
    static func uninstallDryRun(_ packages: [Package], coreFormulae: Set<String>? = nil,
                                onStart: @MainActor (Process) -> Void = { _ in }) async -> UninstallPreview? {
        guard !packages.isEmpty else { return nil }
        let cmd = command("uninstall", packages, coreFormulae: coreFormulae)
        guard let r = try? await capture(cmd + ["--dry-run"], onStart: onStart) else { return nil }
        return parseUninstallDryRun(packages, command: cmd,
                                    out: String(decoding: r.out, as: UTF8.self),
                                    err: String(decoding: r.err, as: UTF8.self))
    }

    /// The list comes from `brew list --versions` (reads the Cellar/Caskroom), not `brew info --installed`,
    /// which silently drops formulae from untrusted taps.
    static func installed() async throws -> [Package] {
        async let formulae = run(["list", "--formula", "--versions"])
        async let casks = run(["list", "--cask", "--versions"])
        async let outJ = json(["outdated", "--json=v2"])
        async let pinnedR = run(["list", "--pinned"])
        async let trustJ = json(["trust", "--json=v1"])
        async let prefixR = stdout(["--prefix"])
        async let autoremoveR = stdout(["autoremove", "-n"])
        let (f, c, outdated) = try await (formulae, casks, outJ)
        guard f.status == 0 else { throw BrewError(message: f.output) }
        let pinned = Set(parseNames(await pinnedR.output))
        let trust = (try? await trustJ) ?? [:]
        let prefixPath = (try? await prefixR).map { String(decoding: $0.1, as: UTF8.self) }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Ask brew rather than derive it from `path`, which may be a stand-in script (BODEGA_BREW).
        let prefix = prefixPath.isEmpty
            ? URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
            : URL(fileURLWithPath: prefixPath)

        let latest = parseOutdated(outdated)
        let optDir = prefix.appendingPathComponent("opt").path
        let caskPkgs = c.status == 0
            ? parseList(c.output, .cask, latest: latest)
            : casksFromCaskroom(prefix.appendingPathComponent("Caskroom"), latest: latest)
        var pkgs = parseList(f.output, .formula, latest: latest) + caskPkgs
        for i in pkgs.indices where pkgs[i].kind == .formula {
            let name = pkgs[i].name
            let link = try? FileManager.default.destinationOfSymbolicLink(atPath: "\(optDir)/\(name)")
            pkgs[i].active = link.map { ($0 as NSString).lastPathComponent }
            pkgs[i].pinned = pinned.contains(name)
            let keg = pkgs[i].active ?? pkgs[i].versions.last ?? ""
            let dir = prefix.appendingPathComponent("Cellar/\(name)")
            let r = receipt(dir.appendingPathComponent("\(keg)/INSTALL_RECEIPT.json"))
            pkgs[i].untrusted = isUntrusted(tap: r?.tap, name: name, trust: trust)
            applyReceipt(r, dir: dir, to: &pkgs[i])
        }
        for i in pkgs.indices where pkgs[i].kind == .cask {
            let dir = prefix.appendingPathComponent("Caskroom/\(pkgs[i].name)")
            let r = receipt(dir.appendingPathComponent(".metadata/INSTALL_RECEIPT.json"))
            pkgs[i].untrusted = isUntrusted(tap: r?.tap, name: pkgs[i].name, kind: .cask, trust: trust)
            applyReceipt(r, dir: dir, to: &pkgs[i])
        }
        let autoremove = (try? await autoremoveR).map { parseAutoremove(String(decoding: $0.1, as: UTF8.self)) } ?? []
        markNotNeeded(&pkgs, autoremove: autoremove)
        return pkgs.sorted { $0.name < $1.name }
    }

    /// "not needed": installed as a dependency, and no installed package's receipt asks for it directly.
    /// A formula must also be in `brew autoremove -n` (`autoremove`), since brew keeps more and refuses to
    /// uninstall it: build dependencies of formulae built from source, and every dependency a receipt lists.
    /// The receipt rule still applies: brew lists formulae only other removable ones need, and cannot see
    /// formulae from untrusted taps. Casks keep the receipt rule alone: brew autoremove never lists them.
    static func markNotNeeded(_ pkgs: inout [Package], autoremove: [String]) {
        let needs = needed(pkgs)
        let removable = Set(autoremove.map { $0.split(separator: "/").last.map(String.init) ?? $0 })
        for i in pkgs.indices {
            let p = pkgs[i]
            pkgs[i].notNeeded = !p.onRequest && !needs.contains(p.id) && (p.kind == .cask || removable.contains(p.name))
        }
    }

    /// Fallback when `brew list --cask --versions` exits non-zero on an untrusted cask: reads `<prefix>/Caskroom`
    /// directly, keeping symlinks inside `Caskroom` and deduplicating renamed cask symlinks (`old -> new`).
    static func casksFromCaskroom(_ caskroom: URL, latest: [String: String]) -> [Package] {
        let fm = FileManager.default
        let root = caskroom.resolvingSymlinksInPath().standardizedFileURL
        let entries = (try? fm.contentsOfDirectory(at: caskroom, includingPropertiesForKeys: nil)) ?? []
        func subdirs(_ dir: URL) -> [String] {
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? [])
                .filter {
                    let n = $0.lastPathComponent
                    let v = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    return !n.hasPrefix(".") && !n.hasPrefix("-") && v?.isDirectory == true && v?.isSymbolicLink != true
                }
                .map(\.lastPathComponent)
                .sorted()
        }
        var seen: Set<String> = []
        var out: [Package] = []
        for entry in entries {
            let raw = entry.lastPathComponent
            guard !raw.hasPrefix("."), !raw.hasPrefix("-") else { continue }
            let real = entry.resolvingSymlinksInPath().standardizedFileURL
            let token = real.lastPathComponent
            guard real.deletingLastPathComponent() == root, !token.hasPrefix("."), !token.hasPrefix("-"),
                  (try? real.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  seen.insert(token).inserted else { continue }
            let meta = subdirs(real.appendingPathComponent(".metadata"))
            let versions = meta.isEmpty ? subdirs(real) : meta
            guard !versions.isEmpty else { continue }
            out.append(Package(name: token, versions: versions, kind: .cask, latest: latest["cask:\(token)"]))
        }
        return out.sorted { $0.name < $1.name }
    }

    private static func applyReceipt(_ r: Receipt?, dir: URL, to pkg: inout Package) {
        pkg.deps = r?.deps ?? []
        pkg.onRequest = r?.onRequest ?? true
        pkg.tap = r?.tap
        pkg.updatedAt = r?.time
        pkg.pouredFromBottle = r?.pouredFromBottle
        pkg.sourcePath = r?.sourcePath
        let birth = (try? dir.resourceValues(forKeys: [.creationDateKey]))?.creationDate
        pkg.installedAt = [birth, r?.time].compactMap { $0 }.min()
    }

    struct Receipt: Equatable {
        var tap: String?
        var deps: [String] = []
        var onRequest = true
        var time: Date? = nil
        var pouredFromBottle: Bool? = nil
        var sourcePath: String? = nil
    }

    static func receipt(_ url: URL) -> Receipt? {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parseReceipt(json)
    }

    /// INSTALL_RECEIPT.json, read without brew (brew would skip formulae from untrusted taps).
    /// "runtime_dependencies" is a list for a formula and {"formula": […], "cask": […]} for a cask; only the
    /// ones declared directly count, so each package shows under the packages that really asked for it.
    /// A receipt from before brew marked direct ones lists them all. Unknown "installed_on_request": treated
    /// as installed on request, so nothing is called unneeded by mistake.
    static func parseReceipt(_ json: [String: Any]) -> Receipt {
        func direct(_ list: Any?, _ kind: Package.Kind) -> [String] {
            let all = list as? [[String: Any]] ?? []
            let marked = all.contains { $0["declared_directly"] != nil }
            return all.compactMap { d in
                guard !marked || d["declared_directly"] as? Bool == true, let n = d["full_name"] as? String else { return nil }
                return "\(kind.rawValue):\(n.split(separator: "/").last.map(String.init) ?? n)"
            }
        }
        let runtime = json["runtime_dependencies"]
        let deps = (runtime as? [String: Any]).map { direct($0["formula"], .formula) + direct($0["cask"], .cask) }
            ?? direct(runtime, .formula)
        let source = json["source"] as? [String: Any]
        let time = (json["time"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        return Receipt(tap: source?["tap"] as? String, deps: deps,
                       onRequest: json["installed_on_request"] as? Bool ?? true,
                       time: time, pouredFromBottle: json["poured_from_bottle"] as? Bool,
                       sourcePath: source?["path"] as? String)
    }

    /// Best-effort description, links and license from a third-party tap's local `.rb` file
    /// (used for installed packages not in Homebrew's official cached catalog, including untrusted taps).
    static func parseRubyMeta(_ text: String, name: String, kind: Package.Kind) -> SearchResult {
        func field(_ key: String) -> String {
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard line.hasPrefix("\(key) ") else { continue }
                let rest = line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
                guard let quote = rest.first, quote == "\"" || quote == "'" else { continue }
                var out = "", escaped = false
                for ch in rest.dropFirst() {
                    if escaped { out.append(ch); escaped = false }
                    else if ch == "\\" { escaped = true }
                    else if ch == quote { return out }
                    else { out.append(ch) }
                }
            }
            return ""
        }
        let homepage = field("homepage")
        var r = SearchResult(name: name, kind: kind, desc: field("desc"), homepage: homepage)
        let license = field("license")
        if !license.isEmpty { r.tags.append(Tag(text: license)) }
        if !isForge(homepage) { r.forge = forgeProject(field("url")) ?? "" }
        return r
    }

    /// Post-install caveats from `brew info --json=v2` (not present in Homebrew's cached catalog or receipts).
    /// Returns nil if brew fails so transient errors are not cached as "no caveats"; skips untrusted taps.
    static func caveats(_ p: Package) async -> String? {
        guard !p.untrusted else { return nil }
        let target = p.tap.map { $0.hasPrefix("homebrew/") ? p.name : "\($0)/\(p.name)" } ?? p.name
        guard let json = try? await json(["info", "--json=v2", p.kind == .cask ? "--cask" : "--formula", target])
        else { return nil }
        return parseCaveats(json, kind: p.kind)
    }

    static func parseCaveats(_ json: [String: Any], kind: Package.Kind) -> String {
        let key = kind == .cask ? "casks" : "formulae"
        let raw = (json[key] as? [[String: Any]])?.first?["caveats"] as? String ?? ""
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ids of the packages another installed package needs directly.
    static func needed(_ pkgs: [Package]) -> Set<String> { Set(pkgs.flatMap(\.deps)) }

    /// The tree's top level: the packages nothing else needs (what `brew leaves` lists, plus casks).
    static func treeRoots(_ pkgs: [Package]) -> [Package] {
        let n = needed(pkgs)
        return pkgs.filter { !n.contains($0.id) }
    }

    /// Official taps are always trusted; others only when the tap or the package is in `brew trust --json=v1`.
    static func isUntrusted(tap: String?, name: String, kind: Package.Kind = .formula, trust: [String: Any]) -> Bool {
        guard let tap, !tap.hasPrefix("homebrew/") else { return false }
        let taps = trust["taps"] as? [String] ?? []
        let items = trust[kind == .cask ? "casks" : "formulae"] as? [String] ?? []
        return !taps.contains(tap) && !items.contains("\(tap)/\(name)")
    }

    /// `brew outdated --json=v2` → "kind:shortname" → newest version.
    /// Outdated names can be tap-qualified (datadog-labs/pack/pup); brew list shows the short name.
    static func parseOutdated(_ json: [String: Any]) -> [String: String] {
        var latest: [String: String] = [:]
        for (kind, key) in [("formula", "formulae"), ("cask", "casks")] {
            for o in json[key] as? [[String: Any]] ?? [] {
                if let n = o["name"] as? String, let short = n.split(separator: "/").last {
                    latest["\(kind):\(short)"] = o["current_version"] as? String
                }
            }
        }
        return latest
    }

    /// One `brew list --versions` line per package: "name v1 v2 …".
    static func parseList(_ out: String, _ kind: Package.Kind, latest: [String: String]) -> [Package] {
        out.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ").map(String.init)
            guard let name = parts.first else { return nil }
            return Package(name: name, versions: Array(parts.dropFirst()), kind: kind,
                           latest: latest["\(kind.rawValue):\(name)"])
        }
    }

    static func packageID(_ rowID: String) -> Package.ID {
        rowID.components(separatedBy: " › ").last ?? rowID
    }

    static func selectedPackages(_ rowIDs: Set<String>, in packages: [Package]) -> [Package] {
        let wanted = Set(rowIDs.map(packageID))
        return packages.filter { wanted.contains($0.id) }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    static func upgradablePackages(_ packages: [Package]) -> [Package] {
        packages.filter { $0.latest != nil && !$0.pinned }
    }

    static func batchUpdateTitle(_ upgradable: [Package]) -> String {
        upgradable.count == 1 ? "Update \(upgradable[0].name)" : "Update \(upgradable.count) Outdated…"
    }

    static func pinnableFormulae(_ packages: [Package]) -> [Package] {
        packages.filter { $0.kind == .formula && !$0.pinned && !$0.untrusted }
    }

    static func unpinnableFormulae(_ packages: [Package]) -> [Package] {
        packages.filter { $0.kind == .formula && $0.pinned && !$0.untrusted }
    }

    // shortcut: mixed third-party cask sharing a core formula's short name stays bare so untrusted taps are never auto-trusted, act on casks alone (--cask) if one collides.
    static func command(_ verb: String, _ packages: [Package], coreFormulae: Set<String>? = nil) -> [String] {
        guard !packages.isEmpty else { return [verb] }
        if packages.allSatisfy({ $0.kind == .formula }) { return [verb, "--formula"] + packages.map(\.name) }
        if packages.allSatisfy({ $0.kind == .cask }) { return [verb, "--cask"] + packages.map(\.name) }
        return [verb] + packages.map { p in
            if p.kind == .cask, p.tap == "homebrew/cask" { return "homebrew/cask/\(p.name)" }
            if p.kind == .formula, p.tap == "homebrew/core", coreFormulae?.contains(p.name) ?? true {
                return "homebrew/core/\(p.name)"
            }
            return p.name
        }
    }
}

struct BrewError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

import Distribution
import Foundation

/// The pages `sbm publish` writes beside the index: the homepage (the install command and every
/// project, each with a copy button) and `install.sh` (bootstraps the client with `sh`, `curl`,
/// `shasum` and `tar` alone). Both are derived from the index on every publish.
public enum DistributionPages {
    public static func homepage(index: DistributionIndex, settings: DistributionSettings) -> String {
        let client = settings.client.flatMap { index.project($0) }
        let title = html(settings.title)
        var body: [String] = []

        body.append("<header class=\"masthead\">")
        body.append("  <h1>\(title)</h1>")
        if client != nil {
            body.append("  <p class=\"lede\">Tools for the team's Macs. Set up once, then install any of them with one line.</p>")
        } else {
            body.append("  <p class=\"lede\">Download a tool below.</p>")
        }
        body.append("</header>")

        if let client {
            let install = "curl -fsSL \(settings.url)/\(DistributionTree.installer) | sh"
            body.append("""
            <section class="setup" aria-labelledby="setup-heading">
              <h2 id="setup-heading" class="setup-heading">On a new Mac, paste this in Terminal</h2>
              \(command(install, hero: true))
              <p class="aside">Then keep everything current with \(inlineCommand("\(client.name.raw) upgrade")). It asks before it changes anything.</p>
            </section>
            """)
        }

        if index.projects.contains(where: { $0.name != client?.name }) {
            body.append("""
            <div class="filter">
              <label for="filter">Find a tool</label>
              <input id="filter" type="search" autocomplete="off" spellcheck="false" placeholder="name or what it does" aria-describedby="filter-count">
              <span class="hint" aria-hidden="true">Press / to search</span>
              <p id="filter-count" class="count" role="status" aria-live="polite"></p>
            </div>
            """)
        }

        if !index.suites.isEmpty {
            body.append("<section class=\"shelf\" aria-labelledby=\"suites-heading\">")
            body.append("  <h2 id=\"suites-heading\" class=\"shelf-heading\">Sets</h2>")
            for suite in index.suites {
                let members = suite.projects.map { "<a href=\"#\(attribute($0.raw))\">\(html($0.raw))</a>" }.joined(separator: ", ")
                var lines = [
                    "<article class=\"drawer suite\" id=\"\(attribute(suite.name.raw))\" data-search=\"\(attribute(([suite.name.raw, suite.summary] + suite.projects.map(\.raw)).joined(separator: " ").lowercased()))\">",
                    "  <div class=\"label\"><h3>\(html(suite.name.raw))</h3><p class=\"version\">\(suite.projects.count) tool\(suite.projects.count == 1 ? "" : "s")</p></div>",
                    "  <div class=\"contents\">",
                ]
                if !suite.summary.isEmpty {
                    lines.append("    <p class=\"summary\">\(html(suite.summary))</p>")
                }
                lines.append("    <p class=\"meta\">Installs \(members).</p>")
                if let client {
                    lines.append("    " + command("\(client.name.raw) install \(suite.name.raw)"))
                }
                lines.append("  </div>")
                lines.append("</article>")
                body.append(lines.joined(separator: "\n"))
            }
            body.append("</section>")
        }

        // the client is set up by the strip above, not installed from the list
        let tools = index.projects.filter { $0.name != client?.name }
        if tools.isEmpty {
            body.append("<p class=\"empty\">Nothing is published yet. Publish a package with <code>sbm publish</code> and it appears here.</p>")
        } else {
            body.append("<section class=\"shelf\" aria-labelledby=\"tools-heading\">")
            body.append("  <h2 id=\"tools-heading\" class=\"shelf-heading\">Tools</h2>")
            for project in tools {
                let latest = project.latest
                let platforms = latest.artifacts.map { platformName($0.platform) }
                let minimum = latest.artifacts.compactMap(\.minimum).max().map { ", macOS \($0.major) or newer" } ?? ""
                var lines = [
                    "<article class=\"drawer\" id=\"\(attribute(project.name.raw))\" data-search=\"\(attribute("\(project.name.raw) \(project.summary)".lowercased()))\">",
                    "  <div class=\"label\"><h3><a href=\"#\(attribute(project.name.raw))\">\(html(project.name.raw))</a></h3><p class=\"version\">\(html(latest.version.raw))</p></div>",
                    "  <div class=\"contents\">",
                ]
                if !project.summary.isEmpty {
                    lines.append("    <p class=\"summary\">\(html(project.summary))</p>")
                }
                let apps = Set(latest.artifacts.flatMap(\.apps)).map { String($0.raw.dropLast(".app".count)) }.sorted()
                if !apps.isEmpty {
                    lines.append("    <p class=\"includes\">Includes the \(html(list(apps))) app\(apps.count == 1 ? "" : "s") in Applications.</p>")
                }
                let extras = Set(latest.artifacts.flatMap(\.extraProducts)).map(\.raw).sorted()
                if !extras.isEmpty {
                    lines.append("    <p class=\"includes\">Extra with --extras: \(html(list(extras))).</p>")
                }
                if let client {
                    lines.append("    " + command("\(client.name.raw) install \(project.name.raw)"))
                } else {
                    for artifact in latest.artifacts {
                        lines.append("    <p><a href=\"\(attribute(artifact.path.raw))\">\(html(artifact.path.components.last ?? artifact.path.raw))</a></p>")
                    }
                }
                let size = latest.artifacts.map(\.size).max().map(sizeText) ?? ""
                lines.append("    <p class=\"meta\" title=\"commit \(attribute(String(latest.commit.prefix(12))))\">Updated \(html(day(latest.published))), for \(html(list(platforms)))\(html(minimum)). \(html(size)) download.</p>")
                lines.append("  </div>")
                lines.append("</article>")
                body.append(lines.joined(separator: "\n"))
            }
            body.append("<p class=\"no-match\" hidden>No tool matches that. Try part of a name, or what it does.</p>")
            body.append("</section>")
        }
        body.append("<footer><p>Generated \(html(day(index.generated))) from <a href=\"\(DistributionIndex.fileName)\">\(DistributionIndex.fileName)</a>.</p></footer>")

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark">
        <title>\(title)</title>
        <style>
        :root {
          --page: #e3e8ec;
          --label: #f8fafb;
          --ink: #15233a;
          --graphite: #5a6676;
          --rule: #c3ccd5;
          --signal: #f2c230;
          --on-signal: #15233a;
          --round: ui-rounded, "SF Pro Rounded", -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif;
          --mono: ui-monospace, "SF Mono", Menlo, monospace;
        }
        @media (prefers-color-scheme: dark) {
          :root { --page: #15233a; --label: #1e3150; --ink: #e3e8ec; --graphite: #9aa8b8; --rule: #2f4566; }
        }
        * { box-sizing: border-box; }
        [hidden] { display: none !important; }
        .visually-hidden { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
        html { background: var(--page); }
        body { margin: 0 auto; max-width: 50rem; padding: 4.5rem 1.5rem 4rem; color: var(--ink); font: 17px/1.5 var(--round); -webkit-font-smoothing: antialiased; }
        h1, h2, h3, p { margin: 0; }
        a { color: inherit; text-decoration-color: var(--graphite); text-underline-offset: 0.18em; }
        a:hover { text-decoration-color: var(--ink); }
        :focus-visible { outline: 3px solid var(--signal); outline-offset: 2px; border-radius: 4px; }

        .masthead { margin-bottom: 3rem; }
        h1 { font-size: 3.25rem; line-height: 1; font-weight: 800; letter-spacing: -0.035em; }
        .lede { margin-top: 0.9rem; font-size: 1.3rem; line-height: 1.4; color: var(--graphite); max-width: 32ch; }

        .setup { margin-bottom: 3.5rem; }
        .setup-heading { font-size: 1rem; font-weight: 600; margin-bottom: 0.6rem; }
        .aside { margin-top: 1rem; color: var(--graphite); font-size: 0.95rem; max-width: 60ch; }
        .aside code { white-space: nowrap; font: 0.88em var(--mono); color: var(--ink); background: var(--label); padding: 0.1em 0.35em; border-radius: 4px; }

        .command { display: flex; align-items: stretch; background: var(--label); border: 1px solid var(--rule); border-radius: 6px; margin-top: 0.85rem; }
        .command code { flex: 1; min-width: 0; padding: 0.6rem 0.85rem; font: 0.9rem/1.45 var(--mono); white-space: pre; overflow-x: auto; }
        .command code::before { content: "$ "; color: var(--graphite); }
        .command button { flex: none; border: 0; border-left: 1px solid var(--rule); background: transparent; color: var(--ink); font: 600 0.85rem var(--round); padding: 0 1rem; cursor: pointer; border-radius: 0 5px 5px 0; }
        .command button:hover { background: var(--page); }
        .command button.copied { background: var(--signal); color: var(--on-signal); }
        .command.hero { border: 3px solid var(--ink); border-radius: 10px; margin-top: 0; }
        .command.hero code { padding: 1.15rem 1.25rem; font-size: 1.2rem; }
        .command.hero button { border-left-width: 3px; border-left-color: var(--ink); font-size: 1rem; padding: 0 1.4rem; border-radius: 0 7px 7px 0; }

        .filter { display: grid; grid-template-columns: auto 1fr auto; align-items: center; gap: 0.75rem; margin-bottom: 2rem; }
        .filter label { font-weight: 600; font-size: 0.95rem; }
        .filter input { width: 100%; font: 1rem var(--round); color: var(--ink); background: var(--label); border: 1px solid var(--rule); border-radius: 6px; padding: 0.55rem 0.75rem; }
        .filter input::placeholder { color: var(--graphite); }
        .hint { color: var(--graphite); font-size: 0.85rem; }
        .count { grid-column: 2 / -1; margin: 0; color: var(--graphite); font-size: 0.85rem; min-height: 1.3em; }
        .label h3 a { text-decoration: none; }
        .label h3 a:hover { text-decoration: underline; text-decoration-color: var(--graphite); }
        .includes { margin-top: 0.35rem; font-weight: 600; font-size: 0.95rem; }

        .shelf { margin-bottom: 2.5rem; }
        .shelf-heading { font-size: 1rem; font-weight: 600; color: var(--graphite); padding-bottom: 0.6rem; border-bottom: 2px solid var(--ink); }
        .drawer { display: grid; grid-template-columns: 11rem 1fr; gap: 1.5rem; padding: 1.4rem 0; border-bottom: 1px solid var(--rule); scroll-margin-top: 1rem; }
        .drawer:target .label h3 { box-shadow: inset 0 -0.35em 0 var(--signal); }
        .label h3 { font-size: 1.3rem; font-weight: 700; letter-spacing: -0.01em; overflow-wrap: anywhere; }
        .version { color: var(--graphite); font-size: 0.9rem; margin-top: 0.15rem; font-variant-numeric: tabular-nums; }
        .summary { max-width: 60ch; }
        .meta { color: var(--graphite); font-size: 0.85rem; margin-top: 0.7rem; }
        .drawer .meta + .command { margin-top: 0.85rem; }
        .no-match, .empty { color: var(--graphite); padding: 1.4rem 0; }
        .empty code { font: 0.9em var(--mono); color: var(--ink); }

        footer { margin-top: 3rem; color: var(--graphite); font-size: 0.85rem; }

        @media (max-width: 40rem) {
          body { padding-top: 2.75rem; }
          h1 { font-size: 2.4rem; }
          .drawer { grid-template-columns: 1fr; gap: 0.5rem; }
          .filter { grid-template-columns: 1fr; gap: 0.4rem; }
          .count { grid-column: 1; }
          .hint { display: none; }
          .command.hero code { font-size: 1rem; padding: 0.95rem 1rem; white-space: pre-wrap; overflow-wrap: anywhere; }
        }
        @media (prefers-reduced-motion: no-preference) {
          .command button { transition: background-color 120ms ease; }
        }
        </style>
        </head>
        <body>
        \(body.joined(separator: "\n"))
        <p id="announcer" class="visually-hidden" role="status" aria-live="polite"></p>
        <script>
        for (const button of document.querySelectorAll("button[data-copy]")) {
          button.addEventListener("click", async () => {
            const text = button.dataset.copy;
            try {
              await navigator.clipboard.writeText(text);
            } catch {
              const range = document.createRange();
              range.selectNodeContents(button.previousElementSibling);
              const selection = getSelection();
              selection.removeAllRanges();
              selection.addRange(range);
              document.execCommand("copy");
            }
            button.textContent = "Copied";
            button.classList.add("copied");
            const announcer = document.getElementById("announcer");
            if (announcer) announcer.textContent = "Copied: " + text;
            setTimeout(() => { button.textContent = "Copy"; button.classList.remove("copied"); }, 1500);
          });
        }
        const filter = document.getElementById("filter");
        if (filter) {
          const drawers = [...document.querySelectorAll(".drawer[data-search]")];
          const tools = drawers.filter((drawer) => !drawer.classList.contains("suite"));
          const none = document.querySelector(".no-match");
          const count = document.getElementById("filter-count");
          const apply = () => {
            const query = filter.value.trim();
            const words = query.toLowerCase().split(/\\s+/).filter(Boolean);
            let shown = 0;
            for (const drawer of drawers) {
              const match = words.every((word) => drawer.dataset.search.includes(word));
              drawer.hidden = !match;
              if (match && !drawer.classList.contains("suite")) shown += 1;
            }
            if (none) none.hidden = shown > 0;
            if (count) count.textContent = words.length ? `${shown} of ${tools.length} tool${tools.length === 1 ? "" : "s"}` : "";
            const url = new URL(window.location.href);
            if (query) url.searchParams.set("q", query); else url.searchParams.delete("q");
            history.replaceState(null, "", url);
          };
          filter.addEventListener("input", apply);
          filter.addEventListener("keydown", (event) => {
            if (event.key === "Escape" && filter.value) {
              event.preventDefault();
              filter.value = "";
              apply();
            }
          });
          document.addEventListener("keydown", (event) => {
            if (event.key === "/" && document.activeElement !== filter) {
              event.preventDefault();
              filter.focus();
            }
          });
          const initial = new URL(window.location.href).searchParams.get("q");
          if (initial) {
            filter.value = initial;
            apply();
          }
        }
        </script>
        </body>
        </html>

        """
    }

    /// `218 KB`, `5.4 MB`, `109 MB`: decimal units, one decimal below ten, the same in every
    /// locale (ByteCountFormatter follows the machine's, which put `108,8` on an English page).
    @_spi(Testing) public static func sizeText(_ bytes: Int) -> String {
        let units = ["bytes", "KB", "MB", "GB"]
        var value = Double(bytes)
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        guard unit > 0 else { return "\(bytes) bytes" }
        let rounded = value < 10 ? (value * 10).rounded() / 10 : value.rounded()
        let text = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded)
        return "\(text) \(units[unit])"
    }

    /// People's names for platforms.
    static func platformName(_ platform: Platform) -> String {
        switch platform {
        case .darwin_arm64: "Apple silicon"
        case .darwin_x86_64: "Intel Macs"
        case .linux_arm64: "Linux on ARM"
        case .linux_x86_64: "Linux on x86"
        }
    }

    /// "a", "a and b", "a, b and c".
    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }

    static func inlineCommand(_ text: String) -> String {
        "<code>\(html(text))</code>"
    }

    /// `install.sh`: picks this machine's platform, checks its macOS version, downloads the
    /// client's newest archive from `<client>/latest`, verifies the SHA-256 and hands the
    /// archive to the client, which remembers where it came from:
    /// `<client> install <client> --bootstrap <archive> --source <url>`.
    public static func installer(client: Project, settings: DistributionSettings) -> String {
        let minimums = LatestFile.entries(for: client).compactMap { entry -> String? in
            guard entry.platform.system == .darwin,
                  let minimum = client.release(entry.version)?.artifact(for: entry.platform)?.minimum
            else { return nil }
            return "  \(entry.platform.rawValue)) minimum=\(minimum.raw) ;;"
        }
        let name = client.name.raw
        return """
        #!/bin/sh
        # Installs \(name) from \(settings.url). Generated by sbm publish; edits are overwritten.
        set -eu

        base='\(settings.url)'
        client='\(name)'

        fail() {
          printf 'install: %s\\n' "$*" >&2
          exit 1
        }

        case "$(uname -s)-$(uname -m)" in
          Darwin-arm64) platform=darwin-arm64 ;;
          Darwin-x86_64) platform=darwin-x86_64 ;;
          Linux-aarch64 | Linux-arm64) platform=linux-arm64 ;;
          Linux-x86_64) platform=linux-x86_64 ;;
          *) fail "no builds for $(uname -s) $(uname -m)" ;;
        esac

        minimum=
        case "$platform" in
        \(minimums.joined(separator: "\n"))
          *) ;;
        esac
        if [ -n "$minimum" ]; then
          have=$(sw_vers -productVersion)
          if ! printf '%s\\n%s\\n' "$minimum" "$have" | awk -F. '
            NR == 1 { for (i = 1; i <= 3; i++) need[i] = $i + 0 }
            NR == 2 { for (i = 1; i <= 3; i++) { if ($i + 0 > need[i]) exit 0; if ($i + 0 < need[i]) exit 1 } exit 0 }
          '; then
            fail "$client needs macOS $minimum or newer; this Mac runs $have"
          fi
        fi

        latest=$(curl -fsSL "$base/$client/latest") || fail "can't reach $base (is the VPN on?)"
        line=$(printf '%s\\n' "$latest" | awk -v platform="$platform" '$1 == platform { print; exit }')
        [ -n "$line" ] || fail "$client has no $platform build"
        set -- $line
        version=$2
        sha=$3
        path=$4

        work=$(mktemp -d "${TMPDIR:-/tmp}/$client-install.XXXXXX")
        trap 'rm -rf "$work"' EXIT INT TERM

        printf 'Downloading %s %s\\n' "$client" "$version"
        curl -fsSL -o "$work/archive.tar.gz" "$base/$path" || fail "download failed: $base/$path"
        actual=$(shasum -a 256 "$work/archive.tar.gz" | awk '{ print $1 }')
        [ "$actual" = "$sha" ] || fail "checksum mismatch for $path"
        tar -xzf "$work/archive.tar.gz" -C "$work" bin
        "$work/bin/$client" install "$client" --bootstrap "$work/archive.tar.gz" --source "$base"

        """
    }

    static func command(_ text: String, hero: Bool = false) -> String {
        "<div class=\"command\(hero ? " hero" : "")\"><code>\(html(text))</code><button type=\"button\" data-copy=\"\(attribute(text))\" aria-label=\"Copy: \(attribute(text))\">Copy</button></div>"
    }

    static func html(_ text: String) -> String {
        var escaped = ""
        for character in text {
            switch character {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            default: escaped.append(character)
            }
        }
        return escaped
    }

    static func attribute(_ text: String) -> String {
        html(text).replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }
}

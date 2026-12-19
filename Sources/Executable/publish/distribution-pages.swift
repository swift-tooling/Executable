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

        body.append("<header><h1>\(title)</h1></header>")
        if let client {
            let install = "curl -fsSL \(settings.url)/\(DistributionTree.installer) | sh"
            body.append("""
            <section class="setup">
              <p>Once per machine:</p>
              \(command(install))
              <p>Then install any project below, and keep everything current with:</p>
              \(command("\(client.name.raw) upgrade"))
            </section>
            """)
        }

        if !index.suites.isEmpty {
            body.append("<section class=\"suites\">")
            for suite in index.suites {
                var lines = [
                    "<article class=\"suite\" id=\"\(attribute(suite.name.raw))\">",
                    "  <h2>\(html(suite.name.raw)) <span class=\"version\">suite</span></h2>",
                ]
                if !suite.summary.isEmpty {
                    lines.append("  <p>\(html(suite.summary))</p>")
                }
                if let client {
                    lines.append("  " + command("\(client.name.raw) install \(suite.name.raw)"))
                }
                let members = suite.projects.map { "<a href=\"#\(attribute($0.raw))\">\(html($0.raw))</a>" }.joined(separator: ", ")
                lines.append("  <p class=\"meta\">\(members)</p>")
                lines.append("</article>")
                body.append(lines.joined(separator: "\n"))
            }
            body.append("</section>")
        }

        if index.projects.isEmpty {
            body.append("<p class=\"empty\">Nothing is published yet.</p>")
        } else {
            body.append("<section class=\"projects\">")
            for project in index.projects {
                let latest = project.latest
                let platforms = latest.artifacts.map(\.platform.rawValue).joined(separator: ", ")
                var lines = [
                    "<article id=\"\(attribute(project.name.raw))\">",
                    "  <h2>\(html(project.name.raw)) <span class=\"version\">\(html(latest.version.raw))</span></h2>",
                ]
                if !project.summary.isEmpty {
                    lines.append("  <p>\(html(project.summary))</p>")
                }
                if let client {
                    lines.append("  " + command("\(client.name.raw) install \(project.name.raw)"))
                } else {
                    for artifact in latest.artifacts {
                        lines.append("  <p><a href=\"\(attribute(artifact.path.raw))\">\(html(artifact.path.components.last ?? artifact.path.raw))</a></p>")
                    }
                }
                lines.append("  <p class=\"meta\">\(html(day(latest.published))) · \(html(platforms)) · \(html(String(latest.commit.prefix(7))))</p>")
                lines.append("</article>")
                body.append(lines.joined(separator: "\n"))
            }
            body.append("</section>")
        }
        body.append("<footer><p>Generated \(html(day(index.generated))) · <a href=\"\(DistributionIndex.fileName)\">\(DistributionIndex.fileName)</a></p></footer>")

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(title)</title>
        <style>
        :root { color-scheme: light dark; --fg: #1d1d1f; --muted: #6e6e73; --bg: #fbfbfd; --code: #f0f0f3; --line: #d9d9de; --accent: #2a62d6; }
        @media (prefers-color-scheme: dark) { :root { --fg: #f2f2f5; --muted: #a1a1a8; --bg: #141416; --code: #222226; --line: #36363c; --accent: #7aa2ff; } }
        * { box-sizing: border-box; }
        body { margin: 0 auto; max-width: 46rem; padding: 3rem 1.25rem 4rem; background: var(--bg); color: var(--fg); font: 16px/1.55 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
        h1 { font-size: 2rem; margin: 0 0 2rem; letter-spacing: -0.02em; }
        h2 { font-size: 1.15rem; margin: 0 0 0.35rem; }
        .version { color: var(--muted); font-weight: 400; font-size: 0.95rem; margin-left: 0.35rem; }
        .setup { margin-bottom: 2.5rem; }
        .setup p { margin: 0 0 0.5rem; }
        .setup .command + p { margin-top: 1.25rem; }
        article { padding: 1.25rem 0; border-top: 1px solid var(--line); }
        .suites { margin-bottom: 1.5rem; }
        .suite h2 .version { text-transform: uppercase; font-size: 0.7rem; letter-spacing: 0.08em; }
        article p { margin: 0 0 0.6rem; }
        .meta { color: var(--muted); font-size: 0.85rem; margin: 0.6rem 0 0; }
        .command { display: flex; align-items: stretch; border: 1px solid var(--line); border-radius: 8px; background: var(--code); overflow: hidden; }
        .command code { flex: 1; padding: 0.7rem 0.9rem; font: 0.92rem/1.4 ui-monospace, "SF Mono", Menlo, monospace; white-space: pre; overflow-x: auto; }
        .command button { border: 0; border-left: 1px solid var(--line); background: transparent; color: var(--accent); font: inherit; font-size: 0.9rem; padding: 0 1rem; cursor: pointer; }
        .command button:hover { background: var(--line); }
        .empty, footer { color: var(--muted); }
        footer { margin-top: 2.5rem; font-size: 0.85rem; }
        a { color: var(--accent); }
        </style>
        </head>
        <body>
        \(body.joined(separator: "\n"))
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
            setTimeout(() => { button.textContent = "Copy"; }, 1500);
          });
        }
        </script>
        </body>
        </html>

        """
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

    static func command(_ text: String) -> String {
        "<div class=\"command\"><code>\(html(text))</code><button type=\"button\" data-copy=\"\(attribute(text))\">Copy</button></div>"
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
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

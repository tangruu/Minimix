#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out=build
case "${1:-}" in
    --release) out=build/release ;;
    ""|--window-switcher) ;;
    *) echo "用法：bash build.sh [--release | --window-switcher]" >&2; exit 2 ;;
esac
if (( $# > 1 )); then echo "构建选项不能组合使用。" >&2; exit 2; fi
app="$out/Minimix.app"
icons="$out/AppIcon.iconset"
if [[ -L "$out" || -L "$app" || -L "$icons" ]]; then
    echo "构建输出路径不能是符号链接：$out" >&2
    exit 1
fi

# Opt in per checkout. A missing or expired configured certificate must not
# silently change the identity that macOS uses for privacy permissions.
identity=-
if [[ ${1:-} != --release ]] && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    configured=$(git config --local --get minimix.developmentIdentity || true)
    if [[ -n "$configured" ]]; then
        if ! security find-identity -v -p codesigning | awk -v id="$configured" '
            $2 == id && $3 == "\"Apple" && $4 == "Development:" { found = 1 }
            END { exit !found }'; then
            echo "本仓库配置的 Apple Development 证书不可用，请检查登录钥匙串。" >&2
            exit 1
        fi
        identity=$configured
    fi
fi

# The version number is set in Resources/Info.plist. Each build also carries its build time.
built=$(date +%Y%m%d.%H%M)

mkdir -p "$icons" "$app/Contents/MacOS" "$app/Contents/Resources"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Resources/AppIcon.png --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size*2))" "$((size*2))" Resources/AppIcon.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
# Without a target the app would only open on the macOS version it was built on.
swiftc -O -target "$(uname -m)-apple-macos14.0" -module-name Minimix Sources/*.swift -o "$app/Contents/MacOS/Minimix"
cp Resources/Info.plist "$app/Contents/"
plutil -replace CFBundleVersion -string "$built" "$app/Contents/Info.plist"
codesign --force --sign "$identity" "$app"
codesign --verify --strict "$app"
# Notify Finder when rebuilding an existing bundle in place.
touch "$app"
"$app/Contents/MacOS/Minimix" --check
echo "已构建 ${app}，构建时间 $built"

# A release shares the bundle ID with the daily app. Never enter its restart path.
if [[ ${1:-} == --release ]]; then
    exit 0
fi

# An ordinary open can reactivate a previous process with the same bundle ID.
swift - "$PWD/$app" "${1:-}" <<'SWIFT'
import AppKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
func waitUntil(_ ready: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(10)
    while !ready() {
        guard Date() < deadline else { return false }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    return true
}

let url = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
      let executable = bundle.executableURL?.resolvingSymlinksInPath() else {
    fail("无法识别构建产物，保留当前进程。")
}
// Match the previous build at this exact path even if its bundle identifier changed.
let old = NSWorkspace.shared.runningApplications.filter {
    $0.executableURL?.lastPathComponent == executable.lastPathComponent &&
        ($0.bundleIdentifier == id || $0.executableURL?.resolvingSymlinksInPath() == executable)
}
for instance in old where !instance.isTerminated {
    print("正在退出旧版 Minimix，PID \(instance.processIdentifier)")
    guard instance.terminate() || instance.isTerminated else { fail("旧版拒绝退出，请检查未关闭的对话框。") }
}
guard waitUntil({ old.allSatisfy { $0.isTerminated } }) else {
    fail("等待旧版退出超时，未强制结束进程。")
}
var launched: NSRunningApplication?
let configuration = NSWorkspace.OpenConfiguration()
if CommandLine.arguments.last == "--window-switcher" { configuration.arguments = ["--window-switcher"] }
NSWorkspace.shared.openApplication(at: url, configuration: configuration) { instance, error in
    guard let instance else { fail(error?.localizedDescription ?? "新版启动失败。") }
    launched = instance
}
guard waitUntil({ launched?.isFinishedLaunching == true }), let app = launched,
      !app.isTerminated, app.bundleIdentifier == id, app.executableURL?.resolvingSymlinksInPath() == executable,
      !old.contains(where: { $0.processIdentifier == app.processIdentifier }) else {
    fail("未能确认新版 Minimix 已从构建目录启动。")
}
print("已启动新版 Minimix，PID \(app.processIdentifier) · \(url.path)")
SWIFT

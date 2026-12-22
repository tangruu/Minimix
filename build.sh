#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=build/Minimix.app
icons=build/AppIcon.iconset

# Version is the build date plus that day's build count, for example 2026.12.21.3.
# The count is kept in build/ and only advances after a build passes its checks.
today=$(date +%Y.%-m.%-d)
counter=build/last-version
last=$(cat "$counter" 2>/dev/null || true)
count=1
if [[ "$last" == "$today".* ]]; then count=$((${last##*.} + 1)); fi
version="$today.$count"

mkdir -p "$icons" "$app/Contents/MacOS" "$app/Contents/Resources"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Resources/AppIcon.png --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size*2))" "$((size*2))" Resources/AppIcon.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
swiftc -O -module-name Minimix Sources/*.swift -o "$app/Contents/MacOS/Minimix"
cp Resources/Info.plist "$app/Contents/"
plutil -replace CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$version" "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
# Notify Finder when rebuilding an existing bundle in place.
touch "$app"
"$app/Contents/MacOS/Minimix" --check
echo "$version" > "$counter"
echo "已构建 Minimix $version"

# An ordinary open can reactivate a previous process with the same bundle ID.
swift - "$PWD/$app" <<'SWIFT'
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

let url = URL(fileURLWithPath: CommandLine.arguments.last!).resolvingSymlinksInPath()
guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
      let executable = bundle.executableURL?.resolvingSymlinksInPath() else {
    fail("无法识别构建产物，保留当前进程。")
}
let old = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
    // "MiniHub" is the executable name used before the app was renamed.
    [executable.lastPathComponent, "MiniHub"].contains($0.executableURL?.lastPathComponent)
}
for instance in old where !instance.isTerminated {
    print("正在退出旧版 Minimix，PID \(instance.processIdentifier)")
    guard instance.terminate() || instance.isTerminated else { fail("旧版拒绝退出，请检查未关闭的对话框。") }
}
guard waitUntil({ old.allSatisfy { $0.isTerminated } }) else {
    fail("等待旧版退出超时，未强制结束进程。")
}
var launched: NSRunningApplication?
NSWorkspace.shared.openApplication(at: url, configuration: .init()) { instance, error in
    guard let instance else { fail(error?.localizedDescription ?? "新版启动失败。") }
    launched = instance
}
guard waitUntil({ launched?.isFinishedLaunching == true }), let app = launched,
      !app.isTerminated, app.executableURL?.resolvingSymlinksInPath() == executable,
      !old.contains(where: { $0.processIdentifier == app.processIdentifier }) else {
    fail("未能确认新版 Minimix 已从构建目录启动。")
}
print("已启动新版 Minimix，PID \(app.processIdentifier) · \(url.path)")
SWIFT

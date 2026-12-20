#!/bin/zsh
# Builds CleanMac.app and wraps it in dist/CleanMac.dmg. Pass --install to also copy it to /Applications.
# Pass --release for a disk image to publish: signed ad hoc, so your certificate's email address stays out of it.
set -euo pipefail
cd "$(dirname "$0")/.."

mode="${1:-}"
if (( $# > 1 )) || [[ -n "$mode" && "$mode" != "--install" && "$mode" != "--release" ]]; then
    echo "用法：$0 [--install | --release]" >&2
    exit 2
fi

if [[ "$mode" == "--release" ]]; then
    if [[ -n "$(git status --porcelain)" ]]; then
        echo "有尚未 commit 的修改，請先處理再打包發布版本。" >&2
        exit 1
    fi
    scripts/build_app.sh --adhoc
    signature="$(codesign -dvv dist/CleanMac.app 2>&1)"
    if [[ "$signature" != *"Signature=adhoc"* || "$signature" == *"Authority="* ]]; then
        echo "簽署中含有憑證資料，已停止打包。" >&2
        exit 1
    fi
else
    scripts/build_app.sh
fi

stage="$(mktemp -d)"
cp -R dist/CleanMac.app "$stage/"
ln -s /Applications "$stage/Applications"
rm -f dist/CleanMac.dmg
hdiutil create -quiet -volname CleanMac -srcfolder "$stage" -format UDZO dist/CleanMac.dmg
rm -rf "$stage"
hdiutil verify -quiet dist/CleanMac.dmg
echo "安裝映像：$PWD/dist/CleanMac.dmg"

if [[ "$mode" == "--release" ]]; then
    echo "版本：$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' -c 'Print CFBundleVersion' dist/CleanMac.app/Contents/Info.plist | paste -sd ' ' -)"
    echo "SHA-256：$(shasum -a 256 dist/CleanMac.dmg | cut -d' ' -f1)"
fi

if [[ "$mode" == "--install" ]]; then
    if pgrep -x CleanMac >/dev/null; then
        echo "請先結束 CleanMac 再安裝。" >&2
        exit 1
    fi
    rm -rf /Applications/CleanMac.app
    ditto dist/CleanMac.app /Applications/CleanMac.app
    echo "已安裝：/Applications/CleanMac.app"
fi

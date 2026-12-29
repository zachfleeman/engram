cask "engram" do
  version "0.1.0"
  sha256 "4f9ccd88b44f992488c9878d70c0f6387f98cef573fd8c75d22226cf1f02d060"

  url "https://github.com/zachfleeman/engram/releases/download/v#{version}/Engram-#{version}.zip"
  name "Engram"
  desc "Native Swift Markdown notes app for macOS with live TextKit 2 rendering and iCloud sync"
  homepage "https://github.com/zachfleeman/engram"

  depends_on macos: ">= :sequoia"

  app "Engram.app"
  binary "#{appdir}/Engram.app/Contents/MacOS/engram-cli"

  uninstall quit: "com.zfleeman.engram"

  zap trash: [
    "~/Library/Application Support/Engram",
    "~/Library/Caches/com.zfleeman.engram",
    "~/Library/Group Containers/52D8QSC59S.com.zfleeman.engram",
    "~/Library/Preferences/com.zfleeman.engram.plist",
    "~/Library/Saved Application State/com.zfleeman.engram.savedState",
  ]

  caveats <<~EOS
    Engram installs both the macOS app and the `engram-cli` tool (including its MCP server).
    Sign in to iCloud in System Settings to sync notes across Mac, iPhone, and iPad.
    To run the read-only MCP server in Claude or Cursor:
      engram-cli mcp-server
  EOS
end

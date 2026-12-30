cask "engram" do
  version "0.1.2"
  sha256 "f146ca02e8ce168eada715d000a3a816c62af5a7b8137eda882a6c4f5334fe8a"

  url "https://github.com/zachfleeman/engram/releases/download/v#{version}/Engram-#{version}.zip"
  name "Engram"
  desc "Native Swift Markdown notes app for macOS with live TextKit 2 rendering and iCloud sync"
  homepage "https://github.com/zachfleeman/engram"

  depends_on macos: :sequoia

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

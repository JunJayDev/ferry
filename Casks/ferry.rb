# Scripts/package.sh records the version and SHA-256 of the signed disk image.
cask "ferry" do
  version "0.5.0"
  sha256 "2f185737bd9364585ef422875351b61217288f0e91dc1a27239e281c4430cb3a"

  url "https://github.com/JunJayDev/ferry/releases/download/v#{version}/Ferry-#{version}.dmg"
  name "Ferry"
  desc "Use single windows of another computer as if they were local"
  homepage "https://github.com/JunJayDev/ferry"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Ferry.app"

  uninstall quit: [
    "com.whyeung.ferry",
    "com.whyeung.ferry.host",
  ]

  zap trash: [
    "~/Library/Application Support/Ferry",
    "~/Library/Caches/Ferry",
    "~/Library/Logs/Ferry",
    "~/Library/Preferences/com.whyeung.ferry.host.plist",
    "~/Library/Preferences/com.whyeung.ferry.plist",
  ]
end

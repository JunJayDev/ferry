# Scripts/package.sh records the version and SHA-256 of the signed disk image.
cask "paperboat" do
  version "0.5.0"
  sha256 "2f185737bd9364585ef422875351b61217288f0e91dc1a27239e281c4430cb3a"

  url "https://github.com/JunJayDev/paperboat/releases/download/v#{version}/Paperboat-#{version}.dmg"
  name "Paperboat"
  desc "Use single windows of another computer as if they were local"
  homepage "https://github.com/JunJayDev/paperboat"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Paperboat.app"

  uninstall quit: [
    "com.whyeung.ferry",
    "com.whyeung.ferry.host",
  ]

  zap trash: [
    "~/Library/Application Support/Paperboat",
    "~/Library/Caches/Paperboat",
    "~/Library/Logs/Paperboat",
    "~/Library/Preferences/com.whyeung.ferry.host.plist",
    "~/Library/Preferences/com.whyeung.ferry.plist",
  ]
end

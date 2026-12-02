cask "msnip" do
  arch arm: "arm64", intel: "x86_64"

  version "1.0.11"
  sha256 arm:   "8720747799ba8e2b99da75f79fbcc7d1937e3e444b0b13f028d59f56c0e02397",
         intel: "a43f39766f85eb0180ab4e857dbdae7df7e6828d214eb4e19428cbed5d08393d"

  url "https://github.com/xy-tuoren/MSnip/releases/download/v#{version}/MSnip-v#{version}-macOS-#{arch}.zip"
  name "MSnip"
  name "麦截"
  desc "Screenshot, annotation, pinning, recording, OCR and translation tool"
  homepage "https://github.com/xy-tuoren/MSnip"

  depends_on macos: :sonoma

  app "MSnip.app"

  postflight_steps do
    run "/usr/bin/xattr",
        args:           ["-dr", "com.apple.quarantine", "{{appdir}}/MSnip.app"],
        writable_paths: ["MSnip.app"],
        writable_base:  :appdir
  end

  zap trash: [
    "~/Library/Application Support/MSnip",
    "~/Library/Caches/top.xy.msnip",
    "~/Library/LaunchAgents/top.xy.msnip.launch.plist",
  ]
end

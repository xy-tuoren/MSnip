cask "msnip" do
  arch arm: "arm64", intel: "x86_64"

  version "1.0.12"
  sha256 arm:   "b865340de7535ae1bccfadb8d46c25a39483839d39931be1d0b2d9a4734ade5e",
         intel: "62c333dc204bbbac36ba30cb4b90c7e85c7c8b6cf93a7f7469f05e5faca4c311"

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

cask "msnip" do
  arch arm: "arm64", intel: "x86_64"

  version "1.0.9"
  sha256 arm:   "2006b743a990207867e3b27ac394d5e206e1385bf3c3fe33f23623bbe6cd4344",
         intel: "f7cb6d2b2d4e65efe206b51fbe6738e506cd78b7a7ec1a5d486b6bdea1385ca1"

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

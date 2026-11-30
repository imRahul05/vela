# Homebrew Cask for Vela
# Publish this file as `Casks/vela.rb` in `https://github.com/imRahul05/homebrew-tap`
# Users can then install & update via:
#   brew tap imRahul05/tap
#   brew install --cask vela
# (Or with --no-quarantine until Developer ID notarization is enabled:
#   brew install --cask --no-quarantine imRahul05/tap/vela)

cask "vela" do
  version "1.5.0"
  sha256 :no_check # Replace with exact SHA-256 from Vela.dmg.sha256 on each release

  url "https://github.com/imRahul05/vela/releases/download/v#{version}/Vela.dmg",
      verified: "github.com/imRahul05/vela/"
  name "Vela"
  desc "Lightweight native Swift 6 MacBook notch companion for AI coding agents"
  homepage "https://rhl-ai.com/products/vela"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :tahoe"

  app "Vela.app"

  zap trash: [
    "~/Library/Application Support/Vela",
    "~/Library/Preferences/com.local.vela.plist",
    "~/.vela",
  ]
end

cask "dictazero" do
  version "0.7.9"
  sha256 "9b054b37364215ad4b7d325f2b72ab21ad59a505d02346b9eb9016242213bb6f"

  url "https://github.com/nasadunadu/DictaZero/releases/download/v#{version}/DictaZero-v#{version}-macOS-arm64.dmg"
  name "DictaZero"
  name "言说输入法"
  desc "Ultra-low-latency native macOS AI voice dictation with Seed-ASR 2.0, OpenAI/Groq ASR & offline SenseVoice FP32 failover"
  homepage "https://dictazero.mykkai.com/"

  depends_on macos: ">= :sonoma"
  depends_on arch: :arm64

  app "TypeZero.app"

  zap trash: [
    "~/Library/Application Support/TypeZero",
    "~/Library/Preferences/io.github.typezero.macos.plist",
  ]
end

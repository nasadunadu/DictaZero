cask "dictazero" do
  version "0.7.8"
  sha256 "a8e47abb1e15ed96f3603a6cad1186c3a7d0f78b9de8d59fb6ffc6b9e7145c12"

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

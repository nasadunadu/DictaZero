cask "dictazero" do
  version "0.7.7"
  sha256 "534eff9cac358adc955706b14c39fae7268ea208a220c1041d0be2820ff15354"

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

cask "dictazero" do
  version "0.7.0"
  sha256 "e49eae4710a99579e93aeaa556601825b6c70088496c083c288aad9559675044"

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

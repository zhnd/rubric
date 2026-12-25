// Generate a Homebrew Cask (`Casks/rubric.rb`) for a Rubric release.
// CLI: `node scripts/homebrew-cask.mjs --version <semver> --sha256 <hex> [--asset <filename>] [--repo <owner/repo>] [--out <path>]`

import { mkdirSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";

const SEMVER_RE = /^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$/;
const SHA256_RE = /^[0-9a-f]{64}$/;

function parseArgs(argv) {
  const opts = {
    version: "",
    sha256: "",
    asset: "",
    repo: "zhnd/rubric",
    out: "",
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--version") opts.version = (argv[++i] ?? "").trim().replace(/^v/, "");
    else if (a === "--sha256") opts.sha256 = (argv[++i] ?? "").trim().toLowerCase();
    else if (a === "--asset") opts.asset = (argv[++i] ?? "").trim();
    else if (a === "--repo") opts.repo = (argv[++i] ?? "").trim();
    else if (a === "--out") opts.out = (argv[++i] ?? "").trim();
  }
  return opts;
}

const opts = parseArgs(process.argv.slice(2));
if (!SEMVER_RE.test(opts.version)) {
  console.error(`invalid --version '${opts.version}': expected SemVer like 0.1.0`);
  process.exit(1);
}
if (opts.sha256 !== ":no_check" && !SHA256_RE.test(opts.sha256)) {
  console.error(`invalid --sha256 '${opts.sha256}': expected 64 lowercase hex chars or :no_check`);
  process.exit(1);
}

const asset = opts.asset || `Rubric_${opts.version}_arm64.dmg`;
const assetTemplate = asset.includes(opts.version) ? asset.replaceAll(opts.version, "#{version}") : asset;
const shaLine = opts.sha256 === ":no_check" ? "sha256 :no_check" : `sha256 "${opts.sha256}"`;

const cask = `cask "rubric" do
  version "${opts.version}"
  ${shaLine}

  url "https://github.com/${opts.repo}/releases/download/v#{version}/${assetTemplate}"
  name "Rubric"
  desc "Native macOS PDF reader for papers and ebooks with A2A AI agent and system translation"
  homepage "https://github.com/${opts.repo}"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Rubric.app"

  caveats <<~EOS
    Rubric is not notarized by Apple. If macOS blocks opening the app, run:
      xattr -dr com.apple.quarantine /Applications/Rubric.app
  EOS

  zap trash: [
    "~/Library/Caches/dev.rubric.app",
    "~/Library/HTTPStorages/dev.rubric.app",
    "~/Library/Preferences/dev.rubric.app.plist",
    "~/Library/Saved Application State/dev.rubric.app.savedState",
    "~/Library/WebKit/dev.rubric.app",
  ]
end
`;

if (opts.out) {
  mkdirSync(dirname(opts.out), { recursive: true });
  writeFileSync(opts.out, cask);
} else {
  process.stdout.write(cask);
}

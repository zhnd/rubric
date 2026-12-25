// Read, compute, and update the workspace version across:
// - apps/apple/Rubric.xcodeproj/project.pbxproj (MARKETING_VERSION & CURRENT_PROJECT_VERSION)
// - apps/agent-web/package.json
// - packages/bridge-schema/package.json
//
// CLI:
//   node scripts/release-version.mjs --current
//   node scripts/release-version.mjs <patch|minor|major|X.Y.Z> [--write]

import { readFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const ROOT = fileURLToPath(new URL("..", import.meta.url));
const PBXPROJ = resolve(ROOT, "apps/apple/Rubric.xcodeproj/project.pbxproj");
const PACKAGE_JSONS = [
  resolve(ROOT, "apps/agent-web/package.json"),
  resolve(ROOT, "packages/bridge-schema/package.json"),
];

const SEMVER_RE = /^(\d+)\.(\d+)\.(\d+)(-[0-9A-Za-z.-]+)?$/;
const MARKETING_VERSION_RE = /MARKETING_VERSION = ([^;\s]+);/g;
const BUILD_NUMBER_RE = /CURRENT_PROJECT_VERSION = (\d+);/g;

export const VERSION_FILES = [
  "apps/apple/Rubric.xcodeproj/project.pbxproj",
  "apps/agent-web/package.json",
  "packages/bridge-schema/package.json",
];

export function readCurrentVersion() {
  const text = readFileSync(PBXPROJ, "utf8");
  const matches = [...text.matchAll(MARKETING_VERSION_RE)];
  if (matches.length === 0) {
    throw new Error("project.pbxproj has no MARKETING_VERSION entries");
  }
  const versions = new Set(matches.map((m) => m[1]));
  if (versions.size > 1) {
    throw new Error(
      `project.pbxproj has inconsistent MARKETING_VERSION values: ${[...versions].join(", ")}`,
    );
  }
  return matches[0][1];
}

export function computeNextVersion(current, spec) {
  const cleanSpec = (spec ?? "").trim().replace(/^v/, "");
  if (!cleanSpec) {
    throw new Error("usage: release-version.mjs <patch|minor|major|X.Y.Z|--current> [--write]");
  }

  let next;
  if (cleanSpec === "patch" || cleanSpec === "minor" || cleanSpec === "major") {
    const match = current.match(SEMVER_RE);
    if (!match) throw new Error(`current version '${current}' is not SemVer`);
    const major = Number(match[1]);
    const minor = Number(match[2]);
    const patch = Number(match[3]);
    if (cleanSpec === "major") next = `${major + 1}.0.0`;
    else if (cleanSpec === "minor") next = `${major}.${minor + 1}.0`;
    else next = `${major}.${minor}.${patch + 1}`;
  } else {
    if (!SEMVER_RE.test(cleanSpec)) {
      throw new Error(`invalid version '${spec}': expected SemVer like 0.2.0 or 0.2.0-beta.1`);
    }
    next = cleanSpec;
  }

  if (next === current) {
    throw new Error(`version is already ${next}`);
  }
  return next;
}

export function bumpWorkspaceVersion(version) {
  if (!SEMVER_RE.test(version)) {
    throw new Error(`invalid version '${version}': expected SemVer like 0.2.0 or 0.2.0-beta.1`);
  }

  const pbxText = readFileSync(PBXPROJ, "utf8");
  const marketingMatches = [...pbxText.matchAll(MARKETING_VERSION_RE)];
  if (marketingMatches.length === 0) {
    throw new Error("project.pbxproj has no MARKETING_VERSION entries");
  }
  const existingVersions = new Set(marketingMatches.map((m) => m[1]));
  if (existingVersions.size > 1) {
    throw new Error(
      `project.pbxproj has inconsistent MARKETING_VERSION values: ${[...existingVersions].join(", ")}`,
    );
  }
  if (marketingMatches[0][1] === version) {
    throw new Error(`project.pbxproj already has MARKETING_VERSION = ${version}`);
  }

  const buildMatches = [...pbxText.matchAll(BUILD_NUMBER_RE)];
  if (buildMatches.length === 0) {
    throw new Error("project.pbxproj has no CURRENT_PROJECT_VERSION entries");
  }
  const maxBuild = Math.max(...buildMatches.map((m) => Number(m[1])));
  const nextBuild = maxBuild + 1;

  const updatedPbx = pbxText
    .replaceAll(MARKETING_VERSION_RE, `MARKETING_VERSION = ${version};`)
    .replaceAll(BUILD_NUMBER_RE, `CURRENT_PROJECT_VERSION = ${nextBuild};`);
  writeFileSync(PBXPROJ, updatedPbx);

  for (const pkgPath of PACKAGE_JSONS) {
    const raw = readFileSync(pkgPath, "utf8");
    const parsed = JSON.parse(raw);
    parsed.version = version;
    writeFileSync(pkgPath, `${JSON.stringify(parsed, null, 2)}\n`);
  }

  return { version, buildNumber: nextBuild };
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const args = process.argv.slice(2);
  const currentFlag = args.includes("--current");
  const write = args.includes("--write");
  const spec = args.find((a) => !a.startsWith("-"));
  try {
    const current = readCurrentVersion();
    if (currentFlag) {
      process.stdout.write(`${current}\n`);
    } else {
      const next = computeNextVersion(current, spec);
      if (write) bumpWorkspaceVersion(next);
      process.stdout.write(`${next}\n`);
    }
  } catch (err) {
    console.error(err instanceof Error ? err.message : String(err));
    process.exit(1);
  }
}

// Regenerates every app icon from the artwork in assets/. Run via
// `npm run generate:icons`, then commit the results.
//
// Works on any OS, but only macOS (with Xcode 26+) can regenerate icon.icns;
// elsewhere, the checked-in copy is kept.

import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), "..");
const icnsPath = join(repoRoot, "src-tauri", "icons", "icon.icns");

// Tauri compiles the .icon for macOS 26+ but discards the .icns that actool
// makes alongside it, which has the margin and shadow older versions expect.
function compileIcns(): Buffer {
  const outDir = mkdtempSync(join(tmpdir(), "mumbo-icons-"));
  try {
    execFileSync(
      "xcrun",
      [
        "actool",
        join(repoRoot, "assets", "macos_icon.icon"),
        ...["--compile", outDir],
        ...["--app-icon", "macos_icon"],
        ...["--platform", "macosx"],
        ...["--target-device", "mac"],
        ...["--minimum-deployment-target", "26.0"],
        ...["--output-partial-info-plist", join(outDir, "info.plist")],
      ],
      { stdio: "inherit" },
    );
    return readFileSync(join(outDir, "macos_icon.icns"));
  } finally {
    rmSync(outDir, { recursive: true, force: true });
  }
}

const isMac = process.platform === "darwin";
const icns = isMac ? compileIcns() : readFileSync(icnsPath);

// Run the CLI's JS entry point directly: npx is a .cmd file on Windows, which
// execFileSync can't launch without a shell.
execFileSync(
  process.execPath,
  [
    join(repoRoot, "node_modules", "@tauri-apps", "cli", "tauri.js"),
    "icon",
    join(repoRoot, "assets", "icon-manifest.json"),
  ],
  { cwd: repoRoot, stdio: "inherit" },
);

// `tauri icon` always writes its own icon.icns, without the macOS margin.
writeFileSync(icnsPath, icns);

if (!isMac) {
  console.warn("Kept the existing icon.icns; regenerating it requires macOS.");
}

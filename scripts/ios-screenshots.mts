// Takes screenshots of the iOS app with made-up data, in the Simulator. Run
// via `npm run ios:screenshots`, after `npm run ios:generate`.
//
// Saves each one in light mode, dark mode, and light mode in a phone frame.
//
// Pass --device to use another Simulator (a name or UDID), or --skip-build to
// reuse the last build.

import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import sharp from "sharp";
import { z } from "zod";

// Must match the cases in ios/Sources/Mocks/Screenshot.swift.
const screenshots = ["welcome", "recentServers", "conversation", "publicServers"] as const;

const bundleId = "com.citelao.mumbo";
const iosDir = join(dirname(fileURLToPath(import.meta.url)), "..", "ios");
const buildDir = join(iosDir, "build");
const outDir = join(iosDir, "screenshots");

const { values } = parseArgs({
    options: {
        // Its screenshots are a size the App Store accepts for every iPhone.
        device: { type: "string", default: "iPhone 17 Pro Max" },
        "skip-build": { type: "boolean", default: false },
    },
});

const Device = z.object({ udid: z.string(), name: z.string(), state: z.string() });
type Device = z.infer<typeof Device>;
const DeviceList = z.object({ devices: z.record(z.string(), z.array(Device)) });

function simctl(args: string[], env: Record<string, string> = {}): string {
    return execFileSync("xcrun", ["simctl", ...args], {
        encoding: "utf8",
        env: { ...process.env, ...env },
        stdio: "pipe", // it's chatty; if it fails, the error includes what it said
    });
}

function findDevice(nameOrUdid: string): Device {
    const list = DeviceList.parse(JSON.parse(simctl(["list", "devices", "available", "--json"])));
    const device = Object.values(list.devices)
        .flat()
        .find((d) => d.udid === nameOrUdid || d.name === nameOrUdid);
    if (!device) {
        throw new Error(`No Simulator called "${nameOrUdid}". See \`xcrun simctl list devices\`.`);
    }
    return device;
}

function build(device: Device): void {
    execFileSync(
        "xcodebuild",
        [
            ...["-project", join(iosDir, "Mumbo.xcodeproj")],
            ...["-scheme", "Mumbo"],
            ...["-destination", `id=${device.udid}`],
            ...["-derivedDataPath", buildDir],
            ...["-quiet", "build"],
        ],
        { stdio: "inherit" },
    );
}

type Appearance = "light" | "dark";

async function takeScreenshot(
    device: Device,
    name: (typeof screenshots)[number],
    appearance: Appearance,
): Promise<void> {
    // Prints "com.citelao.mumbo: 1234".
    const launched = simctl(["launch", "--terminate-running-process", device.udid, bundleId], {
        SIMCTL_CHILD_SCREENSHOT: name, // simctl passes this to the app as SCREENSHOT
    });
    const pid = z.coerce.number().int().positive().parse(launched.split(":")[1]);
    await sleep(2000); // or we could catch the launch screen

    const path = join(outDir, appearance, `${name}.png`);
    const capture = () => {
        simctl(["io", device.udid, "screenshot", path]);
        return readFileSync(path);
    };

    // Wait for animations to finish.
    let previous = capture();
    for (let attempt = 0; ; attempt++) {
        if (attempt === 10) throw new Error(`"${name}" never stopped moving`);
        await sleep(500);
        const current = capture();
        if (current.equals(previous)) break;
        previous = current;
    }
    process.kill(pid, 0); // throws if the app crashed, so we don't save the Home Screen
    // The App Store doesn't want transparency, and simctl always includes it.
    await sharp(previous).removeAlpha().keepIccProfile().toFile(path);
    console.log(path);

    if (appearance === "light") {
        const framedPath = join(outDir, "framed", `${name}.png`);
        // The same, but with the screen's rounded corners cut out.
        simctl(["io", device.udid, "screenshot", "--mask=alpha", framedPath]);
        await frame(readFileSync(framedPath), framedPath);
        console.log(framedPath);
    }
}

// How far down the middle of the camera cutout is, in points, by the screen's
// width in pixels. Simulator screenshots leave the cutout out.
const cutoutCenters: Record<number, number> = {
    1206: 32.5, // iPhone 17 Pro
    1260: 38, // iPhone Air
    1320: 32.5, // iPhone 17 Pro Max
};

async function frame(screenshot: Buffer, path: string): Promise<void> {
    const { width, height } = await sharp(screenshot).metadata();
    const cutoutCenter = cutoutCenters[width];
    if (cutoutCenter === undefined) {
        throw new Error(`Add the camera cutout for screens ${width} pixels wide to cutoutCenters`);
    }

    const pt = 3; // pixels in a point, on every iPhone in cutoutCenters
    const edge = 4 * pt; // the metal
    const bezel = 12 * pt; // the black border, including the metal
    const margin = 4 * pt; // room for the buttons
    const radius = 62 * pt + bezel;
    const x = margin + bezel;
    const outer = { width: width + 2 * x, height: height + 2 * bezel };
    const button = (left: number, top: number, length: number) =>
        `<rect x="${left}" y="${top * pt}" width="${margin * 2}" height="${length * pt}" rx="${pt * 2}" fill="#6e6e73"/>`;
    const svg = (content: string) =>
        Buffer.from(
            `<svg xmlns="http://www.w3.org/2000/svg" width="${outer.width}" height="${outer.height}">${content}</svg>`,
        );

    const body = svg(`
        ${button(0, 170, 32)}
        ${button(0, 230, 62)}
        ${button(0, 306, 62)}
        ${button(outer.width - margin * 2, 250, 100)}
        <rect x="${margin}" width="${outer.width - 2 * margin}" height="${outer.height}" rx="${radius}" fill="#8e8e93"/>
        <rect x="${margin + edge}" y="${edge}" width="${outer.width - 2 * (margin + edge)}"
            height="${outer.height - 2 * edge}" rx="${radius - edge}" fill="black"/>`);
    const cutout = { width: 125 * pt, height: 36 * pt };
    const camera = svg(`
        <rect x="${(outer.width - cutout.width) / 2}" y="${bezel + cutoutCenter * pt - cutout.height / 2}"
            width="${cutout.width}" height="${cutout.height}" rx="${cutout.height / 2}" fill="black"/>`);

    await sharp(body)
        .composite([{ input: screenshot, left: x, top: bezel }, { input: camera }])
        .toFile(path);
}

const device = findDevice(values.device);
const wasBooted = device.state === "Booted";
if (!values["skip-build"]) build(device);
rmSync(outDir, { recursive: true, force: true }); // or old ones would linger
for (const dir of ["light", "dark", "framed"]) mkdirSync(join(outDir, dir), { recursive: true });

simctl(["bootstatus", device.udid, "-b"]); // boots it if needed, and waits
const oldAppearance = simctl(["ui", device.udid, "appearance"]).trim();
try {
    simctl(["install", device.udid, join(buildDir, "Build/Products/Debug-iphonesimulator/Mumbo.app")]);
    // What Apple's own screenshots show.
    simctl([
        ...["status_bar", device.udid, "override"],
        ...["--time", "9:41"],
        ...["--batteryState", "discharging", "--batteryLevel", "100"],
        ...["--wifiBars", "3"],
        ...["--cellularMode", "active", "--cellularBars", "4"],
    ]);
    for (const appearance of ["light", "dark"] as const) {
        simctl(["ui", device.udid, "appearance", appearance]);
        for (const name of screenshots) await takeScreenshot(device, name, appearance);
    }
    simctl(["terminate", device.udid, bundleId]);
} finally {
    simctl(["status_bar", device.udid, "clear"]);
    simctl(["ui", device.udid, "appearance", oldAppearance]);
    if (!wasBooted) simctl(["shutdown", device.udid]);
}

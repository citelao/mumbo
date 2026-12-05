// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi, type Mock } from "vitest";
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { openUrl } from "@tauri-apps/plugin-opener";
import { MainPage } from "./MainPage";
import { emptyProtocolLog } from "../ProtocolViewer";
import type { Channel } from "../invoke/mumbleState";
import type { SelfState } from "../invoke";
// Real serde output; a Rust test asserts this file matches what Rust emits.
import sdkUsers from "../../fixtures/mumbo-sdk/users.json";
import channels from "../../fixtures/mumbo-sdk/channels.json";

// There's no Tauri runtime under vitest.
vi.mock("@tauri-apps/api/core", () => ({ invoke: vi.fn() }));
vi.mock("@tauri-apps/api/event", () => ({ listen: vi.fn() }));
vi.mock("@tauri-apps/plugin-opener", () => ({ openUrl: vi.fn() }));
// Capture the context menu instead of popping a native one.
type MenuEntry = { id: string; text: string; action: () => void; checked?: boolean; items?: MenuEntry[] };
const menu = vi.hoisted(() => ({ popup: vi.fn(), items: [] as MenuEntry[] }));
vi.mock("@tauri-apps/api/menu", () => ({
    Menu: { new: vi.fn(async (options: { items: typeof menu.items }) => { menu.items = options.items; return { popup: menu.popup }; }) },
    MenuItem: { new: vi.fn(async (options: unknown) => options) },
    CheckMenuItem: { new: vi.fn(async (options: unknown) => options) },
    Submenu: { new: vi.fn(async (options: unknown) => options) },
}));
const mockInvoke = vi.mocked(invoke);
const mockListen = vi.mocked(listen);

/** What the fake Rust side currently holds. */
let backend: { users: unknown[]; channels: unknown[]; chat: unknown[]; self: SelfState };
let sessionChanged: (() => void) | undefined;
let unlisten: Mock<() => void>;

beforeEach(() => {
    backend = { users: [], channels, chat: [], self: { mute: "Unmuted", deaf: "Undeafened" } };
    menu.popup.mockReset();
    menu.items = [];
    mockInvoke.mockReset();
    mockInvoke.mockImplementation(async (command) => {
        switch (command) {
            case "get_users": return backend.users;
            case "get_channels": return backend.channels;
            case "get_chat_messages": return backend.chat;
            case "get_self_state": return backend.self;
            case "set_volume_adjustment": return undefined;
            default: throw new Error(`unexpected command ${command}`);
        }
    });
    unlisten = vi.fn<() => void>();
    mockListen.mockReset();
    mockListen.mockImplementation(async (event, handler) => {
        expect(event).toBe("session-changed");
        sessionChanged = () => handler({ event, id: 0, payload: "UsersChanged" });
        return unlisten;
    });
});

afterEach(() => {
    cleanup();
    sessionChanged = undefined;
});

/** A chat message as Rust serializes it. */
function chat(content: string, actor: number | null = null, session: number[] = []) {
    return { type: "ChatTextMessage", timestamp: "2026-10-19T05:31:31Z", actor, session, content };
}

// Rust's get_users adds app-only settings to the SDK's users.
const users = sdkUsers.map((user) => ({ ...user, volume_adjustment_db: null as number | null }));
const alice = users[0];

/** Each line of the user list. */
function userLines(): string[] {
    const list = screen.getAllByRole("list")[0];
    // Users are nested under their channel's item, so skip the channels.
    return [...list.querySelectorAll("li")].map((li) => li.textContent ?? "").filter((text) => /^[●◯]/.test(text));
}

/** Matches a whole chat line, whose message content is rendered in its own element. */
function chatLine(pattern: RegExp) {
    return (_: string, element: Element | null) =>
        element?.tagName === "LI" && pattern.test(element.textContent ?? "");
}

function renderMainPage(
    onDisconnect = () => {},
    onSetSelfMute: (muted: boolean) => void = () => {},
    onSetChannel: (channel: Channel) => void = () => {},
    onSendUserMessage: (message: string, session: number[]) => void = () => {},
    onSetSelfDeaf: (deafened: boolean) => void = () => {},
) {
    return render(<MainPage protocolLog={emptyProtocolLog} onClearProtocolLog={() => {}} onSendMessage={async () => {}} onSendImage={async () => {}} onSetSelfMute={onSetSelfMute} onSetSelfDeaf={onSetSelfDeaf} onDisconnect={onDisconnect} onSetChannel={onSetChannel} onSendUserMessage={onSendUserMessage} />);
}

describe("MainPage", () => {
    it("shows the users and chat already on the server", async () => {
        backend = {
            ...backend,
            users,
            chat: [{ type: "ServerTextMessage", timestamp: "2026-10-19T05:31:31Z", content: "Welcome to the server!" }],
        };

        renderMainPage();

        expect(await screen.findByText(/Alice/)).toBeTruthy();
        expect(screen.getByText(/muted/)).toBeTruthy();
        expect(screen.getByText(/Welcome to the server!/)).toBeTruthy();
    });

    it("refreshes when the session changes", async () => {
        renderMainPage();
        await vi.waitFor(() => expect(sessionChanged).toBeDefined());
        expect(screen.queryByText(/Alice/)).toBeNull();

        backend = { ...backend, users, chat: [chat("hi")] };
        act(() => sessionChanged!());

        expect(await screen.findByText(/Alice/)).toBeTruthy();
        expect(screen.getByText(/hi$/)).toBeTruthy();
    });

    it("logs a failed refresh and recovers on the next change", async () => {
        const consoleError = vi.spyOn(console, "error").mockImplementation(() => {});
        backend.users = [{ unexpected: true }];   // fails the User schema

        renderMainPage();

        await vi.waitFor(() => expect(consoleError).toHaveBeenCalled());
        backend.users = users;
        act(() => sessionChanged!());
        expect(await screen.findByText(/Alice/)).toBeTruthy();
        consoleError.mockRestore();
    });

    it("marks only the users who are speaking", async () => {
        backend.users = [
            { ...alice, is_speaking: true },
            { ...alice, session: 8, name: "Bob", is_speaking: false },
        ];

        renderMainPage();

        await screen.findByText(/Bob/);
        expect(userLines()).toEqual([
            expect.stringMatching(/^● Alice/),
            expect.stringMatching(/^◯ Bob/),
        ]);
    });

    it("shows when someone starts and stops speaking", async () => {
        backend.users = [alice];
        renderMainPage();
        expect(await screen.findByText(/◯ Alice/)).toBeTruthy();

        backend.users = [{ ...alice, is_speaking: true }];
        act(() => sessionChanged!());
        expect(await screen.findByText(/● Alice/)).toBeTruthy();

        backend.users = [alice];
        act(() => sessionChanged!());
        expect(await screen.findByText(/◯ Alice/)).toBeTruthy();
    });

    it("keeps chat messages in the order they were sent", async () => {
        backend.chat = [chat("first"), chat("second"), chat("third")];

        renderMainPage();

        await screen.findByText(/third$/);
        const list = screen.getAllByRole("list").find((l) => l.tagName === "OL")!;
        expect([...list.querySelectorAll("li")].map((li) => li.textContent)).toEqual([
            expect.stringMatching(/first$/),
            expect.stringMatching(/second$/),
            expect.stringMatching(/third$/),
        ]);
    });

    it("shows who sent each chat message", async () => {
        const alice = users.find((u) => u.name === "Alice")!;
        backend = { ...backend, users, chat: [chat("hello", alice.session), chat("anyone?")] };

        renderMainPage();

        expect(await screen.findByText(chatLine(/Alice:\s*hello$/))).toBeTruthy();
        expect(screen.getByText(chatLine(/Unknown:\s*anyone\?$/))).toBeTruthy();
    });

    it("shows who a direct message was sent to", async () => {
        const bob = { ...alice, session: 8, name: "Bob" };
        backend = { ...backend, users: [alice, bob], chat: [chat("psst", bob.session, [alice.session])] };

        renderMainPage();

        expect(await screen.findByText(chatLine(/Bob to Alice:\s*psst$/))).toBeTruthy();
    });

    it("lists every recipient of a message sent to several users", async () => {
        const bob = { ...alice, session: 8, name: "Bob" };
        backend = { ...backend, users: [alice, bob], chat: [chat("psst", 99, [alice.session, bob.session])] };

        renderMainPage();

        expect(await screen.findByText(chatLine(/Unknown to Alice & Bob:\s*psst$/))).toBeTruthy();
    });

    it("shows an unknown recipient as Unknown", async () => {
        backend = { ...backend, users: [alice], chat: [chat("psst", alice.session, [999])] };

        renderMainPage();

        expect(await screen.findByText(chatLine(/Alice to Unknown:\s*psst$/))).toBeTruthy();
    });

    it("shows no recipient on a message to the whole channel", async () => {
        backend = { ...backend, users: [alice], chat: [chat("hello", alice.session)] };

        renderMainPage();

        const line = await screen.findByText(chatLine(/Alice:\s*hello$/));
        expect(line.textContent).not.toContain(" to ");
    });

    it("shows muted and deafened users, without muted for the deafened", async () => {
        backend.users = [
            { ...alice, self_mute: true, self_deaf: false },
            { ...alice, session: 8, name: "Bob", self_mute: false, mute: true, deaf: true },
            { ...alice, session: 9, name: "Carol", self_mute: false },
            // The SDK reports deafened users as muted too.
            { ...alice, session: 10, name: "Dave", self_mute: true, self_deaf: true },
        ];

        renderMainPage();

        await screen.findByText(/Dave/);
        expect(userLines()).toEqual([
            expect.stringMatching(/^◯ Alice\s+muted$/),
            expect.stringMatching(/^◯ Bob\s+deafened$/),
            expect.stringMatching(/^◯ Carol$/),
            expect.stringMatching(/^◯ Dave\s+deafened$/),
        ]);
    });

    // Our own line shows what we asked for, before the server confirms it.
    it.each<[string, SelfState, { self_mute: boolean; self_deaf: boolean }, RegExp]>([
        ["muting", { mute: "Muting", deaf: "Undeafened" }, { self_mute: false, self_deaf: false }, /^◯ Alice\s+muted$/],
        ["unmuting", { mute: "Unmuting", deaf: "Undeafened" }, { self_mute: true, self_deaf: false }, /^◯ Alice$/],
        ["deafening", { mute: "Muting", deaf: "Deafening" }, { self_mute: false, self_deaf: false }, /^◯ Alice\s+deafened$/],
        ["undeafening to unmuted", { mute: "Unmuting", deaf: "Undeafening" }, { self_mute: true, self_deaf: true }, /^◯ Alice$/],
        ["undeafening to muted", { mute: "Muted", deaf: "Undeafening" }, { self_mute: true, self_deaf: true }, /^◯ Alice\s+muted$/],
    ])("shows our own line while %s", async (_name, self, serverSays, line) => {
        backend.users = [{ ...alice, is_me: true, ...serverSays }];
        backend.self = self;

        renderMainPage();

        await vi.waitFor(() => expect(userLines()).toEqual([expect.stringMatching(line)]));
    });

    it("stops listening when it goes away", async () => {
        const { unmount } = renderMainPage();
        await vi.waitFor(() => expect(mockListen).toHaveBeenCalled());

        unmount();

        await vi.waitFor(() => expect(unlisten).toHaveBeenCalledOnce());
    });

    /** Sets what Rust reports for our own mute and deafen, and tells the page. */
    async function selfStateBecomes(self: SelfState) {
        await vi.waitFor(() => expect(sessionChanged).toBeDefined());
        backend.self = self;
        act(() => sessionChanged!());
    }

    it("toggles self mute", async () => {
        const onSetSelfMute = vi.fn();
        renderMainPage(() => {}, onSetSelfMute);

        await userEvent.click(await screen.findByRole("button", { name: "Mute" }));
        expect(onSetSelfMute).toHaveBeenLastCalledWith(true);
        await selfStateBecomes({ mute: "Muting", deaf: "Undeafened" });

        await userEvent.click(await screen.findByRole("button", { name: "Unmute" }));
        expect(onSetSelfMute).toHaveBeenLastCalledWith(false);
    });

    it("toggles self deafen", async () => {
        const onSetSelfDeaf = vi.fn();
        renderMainPage(() => {}, () => {}, () => {}, () => {}, onSetSelfDeaf);

        await userEvent.click(await screen.findByRole("button", { name: "Deafen" }));
        expect(onSetSelfDeaf).toHaveBeenLastCalledWith(true);
        await selfStateBecomes({ mute: "Muting", deaf: "Deafening" });

        await userEvent.click(await screen.findByRole("button", { name: "Undeafen" }));
        expect(onSetSelfDeaf).toHaveBeenLastCalledWith(false);
    });

    // Buttons show what we asked for, even before the server confirms it.
    it.each<[SelfState, string, string]>([
        [{ mute: "Unmuted", deaf: "Undeafened" }, "Mute", "Deafen"],
        [{ mute: "Muting", deaf: "Undeafened" }, "Unmute", "Deafen"],
        [{ mute: "Muted", deaf: "Undeafened" }, "Unmute", "Deafen"],
        [{ mute: "Unmuting", deaf: "Undeafened" }, "Mute", "Deafen"],
        // Deafening mutes too.
        [{ mute: "Muting", deaf: "Deafening" }, "Unmute", "Undeafen"],
        [{ mute: "Muted", deaf: "Deafened" }, "Unmute", "Undeafen"],
        // Unmuting while deafened undeafens too.
        [{ mute: "Unmuting", deaf: "Undeafening" }, "Mute", "Deafen"],
        // Undeafening returns to the mute from before deafening.
        [{ mute: "Muted", deaf: "Undeafening" }, "Unmute", "Deafen"],
        [{ mute: "Unmuting", deaf: "Undeafening" }, "Mute", "Deafen"],
    ])("for %o, offers to %s and %s", async (self, muteButton, deafButton) => {
        backend.self = self;

        renderMainPage();

        expect(await screen.findByRole("button", { name: muteButton })).toBeTruthy();
        expect(screen.getByRole("button", { name: deafButton })).toBeTruthy();
    });

    // Each session change starts a refresh. Thrashing the mute button starts
    // many at once, and one that started earlier must not finish last and
    // show its older state.
    it("shows the latest self state when refreshes finish out of order", async () => {
        const answer = mockInvoke.getMockImplementation()!;
        let releaseStale!: () => void;
        const staleHeld = new Promise<void>((resolve) => { releaseStale = resolve; });
        let calls = 0;
        mockInvoke.mockImplementation(async (command, args) => {
            if (command === "get_self_state") {
                calls++;
                // Snapshot now, as Rust would, then hold the first answer back.
                const self = backend.self;
                if (calls === 1) await staleHeld;
                return self;
            }
            return answer(command, args);
        });
        renderMainPage();

        // The first refresh read "Unmuted" and is still in flight when we mute.
        await vi.waitFor(() => expect(calls).toBe(1));
        await selfStateBecomes({ mute: "Muting", deaf: "Undeafened" });
        // Let any newer refresh finish first, so the stale one lands last.
        await act(() => new Promise((resolve) => setTimeout(resolve, 50)));

        await act(async () => releaseStale());

        // Once things settle, we're muted: the stale "Unmuted" answer must not win.
        await new Promise((resolve) => setTimeout(resolve, 50));
        expect(screen.getByRole("button", { name: "Unmute" })).toBeTruthy();
    });

    it("disconnects when asked", async () => {
        const user = userEvent.setup();
        const onDisconnect = vi.fn();
        renderMainPage(onDisconnect);

        await user.click(screen.getByRole("button", { name: "Disconnect" }));

        expect(onDisconnect).toHaveBeenCalledOnce();
    });

    it("opens chat links in the system browser instead of navigating", async () => {
        backend.chat = [chat('<a href="https://example.com/x">link</a>')];
        renderMainPage();
        const link = await screen.findByRole("link", { name: "link" });
        expect(link.getAttribute("target")).toBe("_blank");
        expect(link.getAttribute("rel")).toBe("noopener noreferrer");

        const notPrevented = fireEvent.click(link);

        expect(notPrevented).toBe(false);
        expect(openUrl).toHaveBeenCalledWith("https://example.com/x");
    });

    it("never opens non-web chat links", async () => {
        backend.chat = [chat('<a href="javascript:alert(1)">link</a>')];
        renderMainPage();
        const link = await screen.findByText("link");
        // DOMPurify drops disallowed schemes, leaving an inert anchor.
        expect(link.getAttribute("href")).toBeNull();

        fireEvent.click(link);

        expect(openUrl).not.toHaveBeenCalled();
    });
});

describe("MainPage channels", () => {
    const [root, lobby] = channels;
    const bob = { ...alice, session: 8, name: "Bob", channel_id: 0 };

    /** The users listed directly under a channel (not those of its subchannels). */
    async function channelUsers(name: string) {
        return (await screen.findByText(name)).closest("li")!.querySelector(":scope > ul")!;
    }

    it("shows each user under their own channel", async () => {
        backend.users = [alice, bob];

        renderMainPage();

        const inLobby = await channelUsers("Lobby");
        expect(inLobby.textContent).toContain("Alice");
        expect(inLobby.textContent).not.toContain("Bob");
        const inRoot = await channelUsers("Root");
        expect(inRoot.textContent).toContain("Bob");
        expect(inRoot.textContent).not.toContain("Alice");
    });

    it("shows where each channel sits in the tree", async () => {
        renderMainPage();

        expect(await screen.findByText("Root")).toBeTruthy();
        expect(screen.getByText("Lobby")).toBeTruthy();
    });

    it("joins a channel on double click", async () => {
        const user = userEvent.setup();
        const onSetChannel = vi.fn();
        renderMainPage(() => {}, () => {}, onSetChannel);

        await user.dblClick(await screen.findByText("Lobby"));

        expect(onSetChannel).toHaveBeenCalledExactlyOnceWith(lobby);
    });

    it("doesn't join a channel on a single click", async () => {
        const user = userEvent.setup();
        const onSetChannel = vi.fn();
        renderMainPage(() => {}, () => {}, onSetChannel);

        await user.click(await screen.findByText("Lobby"));

        expect(onSetChannel).not.toHaveBeenCalled();
    });

    it("offers to join a channel from its context menu", async () => {
        const onSetChannel = vi.fn();
        renderMainPage(() => {}, () => {}, onSetChannel);
        const label = await screen.findByText("Root");

        fireEvent.contextMenu(label, { clientX: 12, clientY: 34 });

        await vi.waitFor(() => expect(menu.popup).toHaveBeenCalledOnce());
        expect(menu.items.map((item) => item.text)).toEqual(["Join Root"]);
        expect(menu.popup).toHaveBeenCalledWith(expect.objectContaining({ x: 12, y: 34 }));
        expect(onSetChannel).not.toHaveBeenCalled();

        menu.items[0].action();

        expect(onSetChannel).toHaveBeenCalledExactlyOnceWith(root);
    });

    it("doesn't offer to join the channel we're already in", async () => {
        backend.users = [{ ...alice, is_me: true }];
        renderMainPage();
        const label = await screen.findByText("Lobby");

        fireEvent.contextMenu(label);

        await vi.waitFor(() => expect(menu.popup).toHaveBeenCalledOnce());
        expect(menu.items).toEqual([]);
    });

    it("suppresses the browser's own context menu", async () => {
        renderMainPage();
        const label = await screen.findByText("Root");

        const notPrevented = fireEvent.contextMenu(label);

        expect(notPrevented).toBe(false);
    });

    it("highlights the channel the current user is in", async () => {
        backend.users = [{ ...alice, is_me: true }, bob];

        renderMainPage();

        const mine = (await screen.findByText("Lobby")).closest("span[class*=channel]")!;
        const other = screen.getByText("Root").closest("span[class*=channel]")!;
        expect(mine.className).toContain("me-channel");
        expect(other.className).not.toContain("me-channel");
    });

    it("highlights only the current user", async () => {
        backend.users = [{ ...alice, is_me: true }, bob];

        renderMainPage();

        await screen.findByText(/Bob/);
        const lines = [...document.querySelectorAll("li")].filter((li) => /^[●◯]/.test(li.textContent ?? ""));
        const highlighted = lines.filter((li) => li.className.includes("me"));
        expect(highlighted).toHaveLength(1);
        expect(highlighted[0].textContent).toContain("Alice");
    });

    it("marks channels that need a password", async () => {
        renderMainPage();

        const lobbyLabel = (await screen.findByText("Lobby")).closest("span[class*=channel]")!;
        const rootLabel = screen.getByText("Root").closest("span[class*=channel]")!;
        expect(lobbyLabel.textContent).toContain("restricted");
        expect(rootLabel.textContent).not.toContain("restricted");
    });

    it("highlights no channel before we know who we are", async () => {
        backend.users = [alice];

        renderMainPage();

        await screen.findByText(/Alice/);
        expect(screen.getByText("Lobby").closest("span[class*=channel]")!.className).not.toContain("me-channel");
    });
});

describe("MainPage users", () => {
    it("sends a greeting on double click", async () => {
        const user = userEvent.setup();
        backend.users = [alice];
        const onSendUserMessage = vi.fn();
        renderMainPage(() => {}, () => {}, () => {}, onSendUserMessage);

        await user.dblClick(await screen.findByText(/Alice/));

        expect(onSendUserMessage).toHaveBeenCalledExactlyOnceWith("Hello Alice!", [alice.session]);
    });

    it("doesn't send anything on a single click", async () => {
        const user = userEvent.setup();
        backend.users = [alice];
        const onSendUserMessage = vi.fn();
        renderMainPage(() => {}, () => {}, () => {}, onSendUserMessage);

        await user.click(await screen.findByText(/Alice/));

        expect(onSendUserMessage).not.toHaveBeenCalled();
    });

    it("offers to annoy a user from their context menu", async () => {
        backend.users = [alice];
        const onSendUserMessage = vi.fn();
        renderMainPage(() => {}, () => {}, () => {}, onSendUserMessage);
        const label = await screen.findByText(/Alice/);

        fireEvent.contextMenu(label, { clientX: 5, clientY: 6 });

        await vi.waitFor(() => expect(menu.popup).toHaveBeenCalledOnce());
        expect(menu.items.map((item) => item.text)).toEqual(["annoy", "Volume adjust"]);
        expect(menu.popup).toHaveBeenCalledWith(expect.objectContaining({ x: 5, y: 6 }));
        expect(onSendUserMessage).not.toHaveBeenCalled();

        menu.items[0].action();

        expect(onSendUserMessage).toHaveBeenCalledExactlyOnceWith("Annoying you!", [alice.session]);
    });

    /** Opens a user's context menu and returns its volume submenu's items. */
    async function openVolumeMenu(name: RegExp): Promise<MenuEntry[]> {
        fireEvent.contextMenu(await screen.findByText(name));
        await vi.waitFor(() => expect(menu.popup).toHaveBeenCalledOnce());
        const volume = menu.items.find((item) => item.text.startsWith("Volume adjust"));
        return volume!.items!;
    }

    it("ticks 0 dB for a user whose volume was never adjusted", async () => {
        backend.users = [alice];
        renderMainPage();

        const items = await openVolumeMenu(/Alice/);

        expect(items.filter((item) => item.checked).map((item) => item.text.trim())).toEqual(["0dB"]);
    });

    it("ticks the volume a user was adjusted to", async () => {
        backend.users = [{ ...alice, volume_adjustment_db: -12 }];
        renderMainPage();

        const items = await openVolumeMenu(/Alice/);

        expect(items.filter((item) => item.checked).map((item) => item.text.trim())).toEqual(["-12dB"]);
        expect(menu.items.map((item) => item.text)).toContain("Volume adjust (-12dB)");
    });

    it("asks Rust to adjust a user's volume from their context menu", async () => {
        backend.users = [alice];
        renderMainPage();
        const items = await openVolumeMenu(/Alice/);

        items.find((item) => item.text.trim() === "-12dB")!.action();

        expect(mockInvoke).toHaveBeenCalledWith("set_volume_adjustment", { session: alice.session, volumeDb: -12 });
    });

    it("logs a failed volume adjustment", async () => {
        const consoleError = vi.spyOn(console, "error").mockImplementation(() => {});
        backend.users = [alice];
        renderMainPage();
        const items = await openVolumeMenu(/Alice/);
        const failure = new Error("No active connection");
        mockInvoke.mockRejectedValueOnce(failure);

        await items.find((item) => item.text.trim() === "-12dB")!.action();

        expect(consoleError).toHaveBeenCalledWith("Failed to adjust volume:", failure);
        consoleError.mockRestore();
    });

    it("suppresses the browser's own context menu on a user", async () => {
        backend.users = [alice];
        renderMainPage();
        const label = await screen.findByText(/Alice/);

        const notPrevented = fireEvent.contextMenu(label);

        expect(notPrevented).toBe(false);
    });
});

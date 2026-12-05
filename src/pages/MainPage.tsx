import { assembleChannelTree, TreeNode } from "../helpers/tree";
import { useEffect, useState } from "react";
import { listen } from "@tauri-apps/api/event";
import { openUrl } from "@tauri-apps/plugin-opener";
import { Channel, fetchChannels, fetchChatMessages, fetchUsers, TextMessage, type User } from "../invoke/mumbleState";
import { ProtocolViewer, type ProtocolLog } from "../ProtocolViewer";
import styles from "./MainPage.module.scss";
import type { Channel as MumbleChannel } from "../invoke/mumbleState";
import { CheckMenuItem, Menu, MenuItem, Submenu } from "@tauri-apps/api/menu";
import { LogicalPosition } from "@tauri-apps/api/dpi";
import { useEditor, EditorContent } from '@tiptap/react';
import { createChatExtensions, getMessageHtml, IMAGE_MIME_TYPES, isMessageEmpty, sendImageFile } from '../chatEditor';
import { getSelfState, setVolumeAdjustment } from "../invoke";

export interface MainPageProps {
    protocolLog: ProtocolLog;
    onClearProtocolLog: () => void;

    onDisconnect: () => void;
    onSendMessage: (message: string) => void;
    /** Sends an image, as a data URL, as a message of its own. */
    onSendImage: (image: string) => void;
    onSetSelfMute: (muted: boolean) => void;
    onSetSelfDeaf: (deafened: boolean) => void;
    onSetChannel: (channel: MumbleChannel) => void;
    onSendUserMessage: (message: string, session: number[]) => void;
}

// Chat content is server-supplied HTML. Without this, clicking a link would
// navigate the whole webview away from the app instead of opening a browser.
function openChatLink(e: React.MouseEvent) {
    const href = (e.target as HTMLElement).closest("a")?.getAttribute("href");
    if (href === undefined || href === null) return;
    e.preventDefault();
    if (/^(https?:\/\/|mailto:)/i.test(href)) {
        void openUrl(href);
    }
}

function dbAdjustmentToString(num: number) {
    if (num > 0) {
        return `+${num}dB`;
    } else {
        return `${num}dB`;
    }
}

export function MainPage(props: MainPageProps) {
    const [users, setUsers] = useState<User[]>([]);
    const [channels, setChannels] = useState<Channel[]>([]);
    const [chatMessages, setChatMessages] = useState<TextMessage[]>([]);
    const [selfMuted, setSelfMuted] = useState(false);
    const [selfDeafened, setSelfDeafened] = useState(false);
    const [isDraggingFile, setIsDraggingFile] = useState(false);

    // The whole page is a drop target for images, not just the editor.
    useEffect(() => {
        // dragenter/dragleave fire for every child crossed, so count them.
        let depth = 0;
        const onDragEnter = (event: DragEvent) => {
            if (!event.dataTransfer?.types.includes("Files")) return;
            depth++;
            setIsDraggingFile(true);
        };
        const onDragLeave = () => {
            depth = Math.max(0, depth - 1);
            if (depth === 0) setIsDraggingFile(false);
        };
        const onDrop = (event: DragEvent) => {
            depth = 0;
            setIsDraggingFile(false);
            // Drops on the editor never get here: its FileHandler sends them
            // and stops their propagation.
            const files = Array.from(event.dataTransfer?.files ?? []).filter((f) => IMAGE_MIME_TYPES.includes(f.type));
            if (files.length === 0) return;
            event.preventDefault();
            sendImageFile(files, props.onSendImage);
        };
        window.addEventListener("dragenter", onDragEnter);
        window.addEventListener("dragleave", onDragLeave);
        window.addEventListener("drop", onDrop);
        return () => {
            window.removeEventListener("dragenter", onDragEnter);
            window.removeEventListener("dragleave", onDragLeave);
            window.removeEventListener("drop", onDrop);
        };
    }, [props.onSendImage]);

    useEffect(() => {
        let stopped = false;
        const fetchAndShow = async () => {
            try {
                const users = await fetchUsers();
                const channels = await fetchChannels();
                const chatMessages = await fetchChatMessages();
                const selfState = await getSelfState();
                if (!stopped) {
                    setUsers(users);
                    setChannels(channels);
                    setChatMessages(chatMessages);
                    setSelfMuted(selfState.mute === "Muted" || selfState.mute === "Muting");
                    setSelfDeafened(selfState.deaf === "Deafened" || selfState.deaf === "Deafening");
                }
            } catch (error) {
                // Keep showing the last good state; the next session change retries.
                console.error("Failed to refresh session state:", error);
            }
        };

        // One refresh at a time, so an older one can't finish after a newer
        // one and show stale state. Changes during a refresh queue one more.
        let refreshing = false;
        let changedSinceRefresh = false;
        const refresh = async () => {
            if (refreshing) {
                changedSinceRefresh = true;
                return;
            }
            refreshing = true;
            do {
                changedSinceRefresh = false;
                await fetchAndShow();
            } while (changedSinceRefresh && !stopped);
            refreshing = false;
        };

        console.log("Fetching initial state...");
        refresh();

        const unlisten = listen<unknown>("session-changed", (event) => {
            console.log("Session changed event received:", event);

            // TODO: parse the event.
            refresh();
        });
        return () => {
            stopped = true;
            unlisten.then(stop => stop());
        };
    }, []);

    const onSetChannel = (channel: MumbleChannel) => {
        props.onSetChannel(channel);
    };

    const onSendUserMessage = (message: string, session: number[]) => {
        props.onSendUserMessage(message, session);
    };

    const createVolumeItem = async (user: User, num: number) => {
        const checked = (user.volume_adjustment_db ?? 0) === num;

        const checkMenuItem = await CheckMenuItem.new({
            id: `submenu-item-${num}`,
            text: `${dbAdjustmentToString(num).padStart(6, " ")}`,
            checked: checked,
            action: async () => {
                console.log(`Setting volume for user ${user.session} to ${num} dB`);
                try {
                    await setVolumeAdjustment(user.session, num);
                } catch (error) {
                    // Nothing changed, so the next refresh shows the old volume again.
                    console.error("Failed to adjust volume:", error);
                }
            }
        });
        return checkMenuItem;
    };

    const onUserContextMenu = async (
        user: User,
        event: React.MouseEvent
    ) => {
        event.preventDefault();

        const volumeAdjustTitle = (user.volume_adjustment_db ?? 0) === 0
            ? "Volume adjust"
            : `Volume adjust (${dbAdjustmentToString(user.volume_adjustment_db ?? 0)})`

        // TODO: real actions.
        const menu = await Menu.new({
            items: [
                await MenuItem.new({
                    id: "annoy",
                    text: "annoy",
                    action: () => {
                        console.log(`Annoying user ${user.name}`);
                        onSendUserMessage(`Annoying you!`, [user.session]);
                    }
                }),
                await Submenu.new({
                    id: "volume",
                    text: volumeAdjustTitle,
                    items: [
                        await createVolumeItem(user, -12),
                        await createVolumeItem(user, -2),
                        await createVolumeItem(user, -1),
                        await createVolumeItem(user, 0),
                        await createVolumeItem(user, 1),
                        await createVolumeItem(user, 2),
                        await createVolumeItem(user, 6),
                    ]
                })
            ]
        });
        void menu.popup(new LogicalPosition(event.clientX, event.clientY));
    };

    const renderUser = (user: User) => {
        const deafened = user.is_me ?
            selfDeafened || user.deaf
            : user.self_deaf || user.deaf;
        const muted = user.is_me ?
            selfMuted || user.mute
            : user.self_mute || user.mute;
        const deafened_text = deafened ? " deafened" : "";
        const muted_text = (muted && !deafened) ? " muted" : "";

        return (
            <li key={user.session}
                onContextMenu={(e) => onUserContextMenu(user, e)}
                onDoubleClick={() => onSendUserMessage(`Hello ${user.name}!`, [user.session])}
                className={[styles["user"], user.is_me ? styles["me"] : ""].join(" ")}>
                <span>
                    {user.is_speaking ? "● " : "◯ "}
                    {user.name}
                </span>
                <span>
                    {muted_text}
                    {deafened_text}
                </span>
            </li>
        );
    }

    const onChannelContextMenu = async (
        channel: MumbleChannel,
        is_current: boolean,
        event: React.MouseEvent) => {
        event.preventDefault();

        const joinItem = is_current ? null : await MenuItem.new({
            id: "join-channel",
            text: `Join ${channel.name}`,
            action: () => {
                onSetChannel(channel);
            }
        });

        const menu = await Menu.new({
            items: [
                ...(joinItem ? [joinItem] : [])
            ]
        });
        void menu.popup(new LogicalPosition(event.clientX, event.clientY));
    };

    const renderChannel = (channel: MumbleChannel, childChannels: MumbleChannel[]) => {
        const isMeChannel = channel.channel_id === users.find(u => u.is_me)?.channel_id;

        return (
            <li key={channel.channel_id}>
                <span className={[styles["channel"], isMeChannel ? styles["me-channel"] : ""].join(" ")}
                    onDoubleClick={() => onSetChannel(channel)}
                    onContextMenu={(e) => onChannelContextMenu(channel, isMeChannel, e)}>
                        <span>{channel.name}</span>
                        {/* <span>{channel.is_enter_restricted ? " 🔒" : ""}</span> */}
                        <span>{channel.is_enter_restricted ? " restricted" : ""}</span>
                </span>

                <ul>
                    {users.filter(u => u.channel_id === channel.channel_id).map(u => renderUser(u))}
                </ul>

                {childChannels.length > 0 && (
                    <ul>
                        {childChannels.map(child => renderChannel(child, channels.filter(c => c.parent === child.channel_id)))}
                    </ul>
                )}
            </li>
        );
    };

    const channelTree = channels.length > 0 ? assembleChannelTree(channels) : null;
    const renderChannelTree = (node: TreeNode<MumbleChannel>) => {
        return renderChannel(node.value, node.children.map(child => child.value));
    };

    const sendCurrentMessage = () => {
        if (!editor || isMessageEmpty(editor)) return;
        props.onSendMessage(getMessageHtml(editor));
        editor.commands.clearContent();
    };

    const editor = useEditor({
        extensions: createChatExtensions({
            onSend: () => sendCurrentMessage(),
            onSendImage: (image) => props.onSendImage(image),
        }),
        content: '',
    });

    const setMute = (muted: boolean) => {
        props.onSetSelfMute(muted);
    };

    const setDeaf = (deafened: boolean) => {
        props.onSetSelfDeaf(deafened);
    };

    return (
        <>
            <main className={[styles.container, "container"].join(" ")} data-drop-target={isDraggingFile || undefined}>
                <section className={styles["user-list"]}>
                    <section>
                        <ul>
                            {channelTree && renderChannelTree(channelTree)}
                        </ul>
                    </section>
                    <menu>
                        <button type="button" onClick={() => {
                            setMute(!selfMuted);
                        }}>
                            {selfMuted ? "Unmute" : "Mute"}
                        </button>

                        <button type="button" onClick={() => {
                            setDeaf(!selfDeafened);
                        }}>
                            {selfDeafened ? "Undeafen" : "Deafen"}
                        </button>

                        <button type="button" onClick={props.onDisconnect}>
                            Disconnect
                        </button>
                    </menu>
                </section>
                <section className={styles.chat}>
                    Chat

                    <ol onClick={openChatLink} onAuxClick={openChatLink}>
                        {chatMessages.map((message, index) => {
                            if (message.type === "ServerTextMessage") {
                                return (
                                    <li key={index}>
                                        <span className={styles.date}>[{new Date(message.timestamp).toLocaleTimeString()}]</span>
                                        <span className="content" dangerouslySetInnerHTML={{ __html: message.content }}></span>
                                    </li>
                                );
                            }

                            const user = users.find(u => u.session === message.actor);
                            const recipients = message.session.map(s => users.find(u => u.session === s));
                            const recipientsString = recipients.length === 0
                                ? ""
                                : ` to ${recipients.map(r => r ? r.name : "Unknown").join(" & ")}`
                            return (
                                <li key={index}>
                                    <span className={styles.date}>[{new Date(message.timestamp).toLocaleTimeString()}]</span>
                                    <span className={styles.user}>{user ? user.name : "Unknown"}{recipientsString}:</span>
                                    <span className="content" dangerouslySetInnerHTML={{ __html: message.content }}></span>
                                </li>
                            );
                        })}
                    </ol>
                    {/* <label>
                        Chat
                        <input type="text" placeholder="Message" onKeyUp={(e) => {
                            if (e.key === "Enter") {
                                e.currentTarget.form?.dispatchEvent(new Event("submit", { cancelable: true, bubbles: true }));
                            }
                        }} />
                    </label> */}

                    <EditorContent editor={editor} className={styles.editor} onKeyUp={(e) => {
                        if (e.key === "Enter" && !e.shiftKey) {
                            sendCurrentMessage();
                        }
                    }} />
                </section>
            </main>
            <ProtocolViewer log={props.protocolLog} onClear={props.onClearProtocolLog} />
        </>
    );
}
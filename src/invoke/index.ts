

import { Channel, invoke } from "@tauri-apps/api/core";
import { ServerToClientMessage } from "../protocol";
import type { Channel as MumbleChannel } from "./mumbleState";
import z from "zod";

export interface GetServerStatsParams {
    server: string;
    port: number;
}

const ServerStatsSchema = z.object({
    round_trip_time: z.number(),
    server_version_v2: z.number(),
    user_count: z.number(),
    max_user_count: z.number(),
    max_bandwidth_per_user: z.number(),
});
export type ServerStats = z.infer<typeof ServerStatsSchema>;

export async function getServerStats(params: GetServerStatsParams): Promise<ServerStats> {
    const raw = await invoke("get_server_stats", { ...params });
    return ServerStatsSchema.parse(raw);
}

export interface ConnectParams {
    name: string;
    server: string;
    port: number;
    password: string;
    channel: Channel<ServerToClientMessage>;
}

export function connect(params: ConnectParams): Promise<void> {
    return invoke("connect", { ... params });
}

export function disconnect(): Promise<void> {
    return invoke("disconnect");
}

export function sendChannelMessage(message: string): Promise<void> {
    return invoke("send_channel_message", { message });
}

/** Send an image, as a data URL, to the current channel as a message of its own. */
export function sendChannelImage(image: string): Promise<void> {
    return invoke("send_channel_image", { image });
}

/** Send a direct message to one or more users specified by their session IDs. */
export function sendUserMessage(message: string, session: number[]): Promise<void> {
    return invoke("send_user_message", { message, session });
}

export function setSelfMute(muted: boolean): Promise<void> {
    return invoke("set_self_mute", { muted });
}

const SelfMuteStatusSchema = z.enum(["Muted", "Muting", "Unmuted", "Unmuting"]);
export type SelfMuteStatus = z.infer<typeof SelfMuteStatusSchema>;

export function getSelfMute(): Promise<SelfMuteStatus> {
    return invoke("get_self_mute").then(SelfMuteStatusSchema.parse);
}

export function setSelfDeaf(deafened: boolean): Promise<void> {
    return invoke("set_self_deaf", { deafened });
}

const SelfDeafStatusSchema = z.enum(["Deafened", "Deafening", "Undeafened", "Undeafening"]);
export type SelfDeafStatus = z.infer<typeof SelfDeafStatusSchema>;

export function getSelfDeaf(): Promise<SelfDeafStatus> {
    return invoke("get_self_deaf").then(SelfDeafStatusSchema.parse);
}

function setChannelRaw(channel_id: number): Promise<void> {
    return invoke("set_channel", { channelId: channel_id });
}

export function setChannel(channel: MumbleChannel): Promise<void> {
    return setChannelRaw(channel.channel_id);
}

// export function setChannel(channel_id: number): Promise<void> {
//     return invoke("set_channel", { channelId: channel_id });
// }

/** Adjust the volume for a specific user session in decibels. */
export function setVolumeAdjustment(session: number, volume_db: number): Promise<void> {
    return invoke("set_volume_adjustment", { session, volumeDb: volume_db });
}
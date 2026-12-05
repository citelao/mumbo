import { invoke } from "@tauri-apps/api/core";
import { z } from "zod";
import DOMPurify from "dompurify";

// Mirrors `mumbo_sdk::state::User` as serialized by serde. Strict, so
// fields added or renamed on the Rust side fail parsing instead of passing
// through unnoticed.
export const SdkUser = z.strictObject({
  session: z.number().int().nonnegative(),
  name: z.string(),
  channel_id: z.number().int().nonnegative(),
  mute: z.boolean(),
  deaf: z.boolean(),
  suppress: z.boolean(),
  self_mute: z.boolean(),
  self_deaf: z.boolean(),
  priority_speaker: z.boolean(),
  recording: z.boolean(),
  comment: z.string().nullable(),
  // Bytes, which serde sends as an array of numbers.
  comment_hash: z.array(z.number().int().min(0).max(255)).nullable(),

  is_me: z.boolean(),
  is_speaking: z.boolean(),
});

// A user as the app's `get_users` sends it: the SDK's user plus local
// settings that only this app knows about.
export const User = SdkUser.extend({
  volume_adjustment_db: z.number().nullable(),
});

export type User = z.infer<typeof User>;

export async function fetchUsers(): Promise<User[]> {
  // `invoke` returns whatever Rust sent; parse rather than trust the cast.
  return z.array(User).parse(await invoke<unknown>("get_users"));
}

// Mirrors `mumbo_sdk::state::Channel` as serialized by serde.
export const Channel = z.strictObject({
  channel_id: z.number().int().nonnegative(),
  parent: z.number().int().nonnegative().nullable(),

  name: z.string(),
  description: z.string(),

  is_enter_restricted: z.boolean(),
  can_enter: z.boolean()
});

export type Channel = z.infer<typeof Channel>; 

export async function fetchChannels(): Promise<Channel[]> {
  return z.array(Channel).parse(await invoke<unknown>("get_channels"));
}

// Mirrors `mumbo_sdk::state::TextMessage` as serialized by serde: an
// internally tagged enum, with `Option` fields sent as `null` and `DateTime`s
// as RFC 3339 strings.
export const TextMessage = z.discriminatedUnion("type", [
  z.strictObject({
    type: z.literal("ChatTextMessage"),
    timestamp: z.iso.datetime({ offset: true }),
    actor: z.number().int().nonnegative().nullable(),
    session: z.array(z.number().int().nonnegative()),
    content: z.string(),
  }),
  z.strictObject({
    type: z.literal("ServerTextMessage"),
    timestamp: z.iso.datetime({ offset: true }),
    content: z.string(),
  }),
]);

export type TextMessage = z.infer<typeof TextMessage>;

// Chat links are opened by MainPage's click handler; `target`/`rel` are a
// safety net in case a click ever slips past it. The hook is global to
// DOMPurify, so it must be registered once, at module load.
DOMPurify.addHook("afterSanitizeAttributes", (node) => {
  if (node instanceof HTMLAnchorElement) {
    node.setAttribute("target", "_blank");
    node.setAttribute("rel", "noopener noreferrer");
  }
});

export async function fetchChatMessages(): Promise<TextMessage[]> {
  const textMessages = z.array(TextMessage).parse(await invoke<unknown>("get_chat_messages"));
  const sanitizedTextMessages = textMessages.map(msg => ({
    ...msg,
    content: DOMPurify.sanitize(msg.content),
  }));
  return sanitizedTextMessages;
}
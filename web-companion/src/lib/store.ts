import type { EncryptedEnvelope } from "@/types/vela";

const MAX_ENVELOPES_PER_CHANNEL = 25;
const TTL_SECONDS = 86_400; // 24 hours

// In-memory fallback for local dev when Upstash Redis env vars are not configured
const memoryStore = new Map<string, EncryptedEnvelope[]>();

interface UpstashListResponse {
  result?: string[];
}

function getUpstashConfig(): { url: string; token: string } | null {
  const url = process.env.UPSTASH_REDIS_REST_URL;
  const token = process.env.UPSTASH_REDIS_REST_TOKEN;
  if (!url || !token) return null;
  return { url: url.replace(/\/$/, ""), token };
}

export async function pushEncryptedEnvelope(
  channel: string,
  envelope: EncryptedEnvelope
): Promise<number> {
  const upstash = getUpstashConfig();
  const key = `vela:ch:${channel}`;

  if (!upstash) {
    const current = memoryStore.get(key) ?? [];
    const next = [envelope, ...current].slice(0, MAX_ENVELOPES_PER_CHANNEL);
    memoryStore.set(key, next);
    return next.length;
  }

  const serialized = JSON.stringify(envelope);
  const pipeline = [
    ["LPUSH", key, serialized],
    ["LTRIM", key, "0", String(MAX_ENVELOPES_PER_CHANNEL - 1)],
    ["EXPIRE", key, String(TTL_SECONDS)],
  ];

  await fetch(`${upstash.url}/pipeline`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${upstash.token}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(pipeline),
  });

  return MAX_ENVELOPES_PER_CHANNEL;
}

export async function readEncryptedEnvelopes(channel: string): Promise<EncryptedEnvelope[]> {
  const upstash = getUpstashConfig();
  const key = `vela:ch:${channel}`;

  if (!upstash) {
    return memoryStore.get(key) ?? [];
  }

  const response = await fetch(
    `${upstash.url}/lrange/${encodeURIComponent(key)}/0/${MAX_ENVELOPES_PER_CHANNEL - 1}`,
    {
      headers: { Authorization: `Bearer ${upstash.token}` },
      cache: "no-store",
    }
  );

  if (!response.ok) return [];
  const data = (await response.json()) as UpstashListResponse;
  const rawItems = data.result ?? [];

  const parsed: EncryptedEnvelope[] = [];
  for (const item of rawItems) {
    try {
      parsed.push(JSON.parse(item) as EncryptedEnvelope);
    } catch {
      // Skip malformed entry
    }
  }
  return parsed;
}

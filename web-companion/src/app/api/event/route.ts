import { NextRequest, NextResponse } from "next/server";
import { pushEncryptedEnvelope, readEncryptedEnvelopes } from "@/lib/store";
import type { EncryptedEnvelope } from "@/types/vela";

const CHANNEL_PATTERN = /^[a-zA-Z0-9_-]{8,64}$/;

function isValidChannel(channel: string | null): channel is string {
  return typeof channel === "string" && CHANNEL_PATTERN.test(channel);
}

export async function GET(request: NextRequest): Promise<NextResponse> {
  const channel = request.nextUrl.searchParams.get("channel");
  if (!isValidChannel(channel)) {
    return NextResponse.json({ error: "Invalid channel ID" }, { status: 400 });
  }

  const envelopes = await readEncryptedEnvelopes(channel);
  return NextResponse.json({ channel, envelopes });
}

export async function POST(request: NextRequest): Promise<NextResponse> {
  const channel = request.nextUrl.searchParams.get("channel");
  if (!isValidChannel(channel)) {
    return NextResponse.json({ error: "Invalid channel ID" }, { status: 400 });
  }

  let body: EncryptedEnvelope;
  try {
    body = (await request.json()) as EncryptedEnvelope;
  } catch {
    return NextResponse.json({ error: "Malformed JSON" }, { status: 400 });
  }

  if (body.alg !== "AES-256-GCM" || typeof body.ciphertext !== "string" || body.ciphertext.length < 24 || body.ciphertext.length > 32_768) {
    return NextResponse.json({ error: "Expected AES-256-GCM encrypted envelope" }, { status: 400 });
  }

  const stored = await pushEncryptedEnvelope(channel, {
    alg: body.alg,
    ciphertext: body.ciphertext,
    timestamp: body.timestamp ?? new Date().toISOString(),
  });

  return NextResponse.json({ ok: true, stored });
}

"use client";

import { useEffect, useState } from "react";
import { useParams } from "next/navigation";
import { fetchChannelEvents } from "@/lib/api/events.api";
import { decryptEnvelope } from "@/lib/crypto";
import type { DecryptedAgentEvent } from "@/types/vela";

function getBadgeStyle(status: DecryptedAgentEvent["status"]): string {
  switch (status) {
    case "done":
      return "bg-emerald-400/15 text-emerald-300";
    case "needs_attention":
      return "bg-amber-400/15 text-amber-300";
    case "error":
      return "bg-rose-400/15 text-rose-300";
    default:
      return "bg-sky-400/15 text-sky-300";
  }
}

function getSourceTint(adapterId: string): string {
  switch (adapterId) {
    case "claude-code":
      return "text-orange-400";
    case "codex":
      return "text-emerald-400";
    case "cursor":
      return "text-violet-400";
    default:
      return "text-sky-400";
  }
}

export default function ChannelDashboardPage(): React.ReactElement {
  const params = useParams<{ channel: string }>();
  const channel = params.channel;

  const [aesKey, setAesKey] = useState<string>("");
  const [events, setEvents] = useState<DecryptedAgentEvent[]>([]);
  const [isConnected, setIsConnected] = useState<boolean>(false);
  const [errorMessage, setErrorMessage] = useState<string | null>(null);

  // Extract #key=<base64> from URL fragment (never sent to server) and persist locally on phone
  useEffect(() => {
    const storageKey = `vela.key.${channel}`;
    const hash = window.location.hash;
    const match = hash.match(/key=([^&]+)/);
    if (match?.[1]) {
      const decoded = decodeURIComponent(match[1]);
      localStorage.setItem(storageKey, decoded);
      setAesKey(decoded);
      window.history.replaceState(null, "", window.location.pathname);
      return;
    }
    const saved = localStorage.getItem(storageKey);
    if (saved) {
      setAesKey(saved);
    } else {
      setErrorMessage("Missing decryption key — scan the 5G QR code from Vela on your Mac.");
    }
  }, [channel]);

  useEffect(() => {
    if (!channel || !aesKey) return;
    let isCancelled = false;

    async function poll(): Promise<void> {
      try {
        const res = await fetchChannelEvents(channel);
        const decryptedList: DecryptedAgentEvent[] = [];
        for (const env of res.envelopes) {
          const item = await decryptEnvelope(env, aesKey);
          if (item) decryptedList.push(item);
        }
        if (!isCancelled) {
          setEvents(decryptedList);
          setIsConnected(true);
          setErrorMessage(null);
        }
      } catch {
        if (!isCancelled) {
          setIsConnected(false);
        }
      }
    }

    void poll();
    const interval = window.setInterval(() => {
      void poll();
    }, 3000);

    return () => {
      isCancelled = true;
      window.clearInterval(interval);
    };
  }, [channel, aesKey]);

  return (
    <main className="mx-auto min-h-screen max-w-md px-4 py-6">
      <header className="mb-5 flex items-center justify-between">
        <div className="flex items-center gap-2.5">
          <span
            className={`h-2.5 w-2.5 rounded-full ${
              isConnected ? "bg-emerald-400 shadow-[0_0_10px_#34d399]" : "bg-amber-400"
            }`}
          />
          <h1 className="font-mono text-base font-medium text-white">Vela</h1>
        </div>
        <span className="rounded-full border border-emerald-400/25 bg-emerald-400/10 px-2.5 py-1 font-mono text-[10px] text-emerald-300">
          E2E AES-256
        </span>
      </header>

      {errorMessage && (
        <div className="mb-4 rounded-xl border border-amber-400/30 bg-amber-400/10 p-3 text-xs text-amber-200">
          {errorMessage}
        </div>
      )}

      <section className="space-y-2.5">
        {events.length === 0 ? (
          <div className="rounded-2xl border border-white/10 bg-white/[0.04] p-6 text-center">
            <p className="font-mono text-xs text-slate-300">Encrypted channel connected</p>
            <p className="mt-1 text-xs text-slate-500">
              Alerts from Claude Code, Antigravity, or Codex on your Mac will appear here live over 5G.
            </p>
          </div>
        ) : (
          events.map((event) => (
            <article
              key={event.id}
              className="rounded-2xl border border-white/10 bg-white/[0.04] p-3.5"
            >
              <div className="flex items-center justify-between gap-2">
                <span className={`font-mono text-[11px] font-medium ${getSourceTint(event.adapterId)}`}>
                  {event.sourceName}
                </span>
                <span className={`rounded-full px-2 py-0.5 font-mono text-[10px] ${getBadgeStyle(event.status)}`}>
                  {event.status}
                </span>
              </div>
              <h2 className="mt-1.5 text-sm font-medium text-white">{event.title}</h2>
              <p className="mt-1 text-xs leading-relaxed text-slate-400">{event.message}</p>
            </article>
          ))
        )}
      </section>
    </main>
  );
}

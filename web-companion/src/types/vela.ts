export interface EncryptedEnvelope {
  alg: string;
  ciphertext: string;
  timestamp: string;
}

export interface DecryptedAgentEvent {
  id: string;
  sessionId?: string;
  adapterId: string;
  sourceName: string;
  status: "idle" | "working" | "needs_attention" | "done" | "error";
  title: string;
  message: string;
  priority: "low" | "normal" | "urgent";
  timestamp: string;
  summarizedByAI?: boolean;
}

export interface ChannelEventsResponse {
  channel: string;
  envelopes: EncryptedEnvelope[];
}

export interface PostEventResponse {
  ok: boolean;
  stored: number;
}

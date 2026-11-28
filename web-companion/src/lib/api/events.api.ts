import { httpRequest } from "@/lib/api/http";
import type { ChannelEventsResponse } from "@/types/vela";

export async function fetchChannelEvents(channel: string): Promise<ChannelEventsResponse> {
  const encoded = encodeURIComponent(channel);
  return httpRequest<ChannelEventsResponse>(`/api/event?channel=${encoded}`);
}

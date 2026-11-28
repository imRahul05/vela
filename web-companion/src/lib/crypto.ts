import type { DecryptedAgentEvent, EncryptedEnvelope } from "@/types/vela";

function decodeBase64ToBytes(base64: string): Uint8Array<ArrayBuffer> {
  const normalized = base64.replace(/-/g, "+").replace(/_/g, "/");
  const binary = atob(normalized);
  const buffer = new ArrayBuffer(binary.length);
  const bytes = new Uint8Array(buffer);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

/**
 * Decrypts Apple CryptoKit `AES.GCM.SealedBox.combined` (`12-byte nonce || ciphertext || 16-byte tag`)
 * strictly inside the phone's browser using Web Crypto API. The AES key never touches the server.
 */
export async function decryptEnvelope(
  envelope: EncryptedEnvelope,
  base64Key: string
): Promise<DecryptedAgentEvent | null> {
  try {
    const rawKey = decodeBase64ToBytes(base64Key);
    if (rawKey.byteLength !== 32) return null;

    const combined = decodeBase64ToBytes(envelope.ciphertext);
    if (combined.byteLength < 29) return null;

    const nonce = combined.slice(0, 12);
    const ciphertextWithTag = combined.slice(12);

    const cryptoKey = await crypto.subtle.importKey(
      "raw",
      rawKey,
      { name: "AES-GCM" },
      false,
      ["decrypt"]
    );

    const plaintextBuffer = await crypto.subtle.decrypt(
      { name: "AES-GCM", iv: nonce },
      cryptoKey,
      ciphertextWithTag
    );

    const jsonText = new TextDecoder().decode(plaintextBuffer);
    return JSON.parse(jsonText) as DecryptedAgentEvent;
  } catch {
    return null;
  }
}

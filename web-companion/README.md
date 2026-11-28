# Vela Web Companion (Dynamic Multi-User, Zero-Knowledge)

Deploy **one** free Vercel instance and every Vela Mac user gets their own private, end-to-end encrypted (`AES-256-GCM`) 5G dashboard automatically—or users can self-host their own copy.

## Deploy to Vercel ($0)
1. Create a free Redis database at [Upstash](https://upstash.com) (500K commands/month free).
2. Deploy this folder to Vercel:
   ```bash
   cd web-companion
   npx vercel --prod
   ```
3. Add two environment variables in your Vercel project settings:
   * `UPSTASH_REDIS_REST_URL`
   * `UPSTASH_REDIS_REST_TOKEN`
4. Paste your deployed Vercel URL (e.g. `https://vela-sync.vercel.app`) into **Vela → Phone Companion → 5G Anywhere** and scan the generated 5G QR code on your phone!

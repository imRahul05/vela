export default function HomePage(): React.ReactElement {
  return (
    <main className="mx-auto flex min-h-screen max-w-md flex-col justify-center px-6 py-12">
      <div className="rounded-2xl border border-white/10 bg-white/[0.04] p-6">
        <div className="mb-4 flex items-center gap-2.5">
          <span className="h-2.5 w-2.5 rounded-full bg-sky-400 shadow-[0_0_10px_#38bdf8]" />
          <h1 className="font-mono text-lg font-medium tracking-tight text-white">Vela Cloud Sync</h1>
        </div>
        <p className="text-sm leading-relaxed text-slate-300">
          Zero-knowledge, end-to-end encrypted 5G companion for <strong className="text-white">Vela</strong> on macOS.
        </p>
        <ol className="mt-5 space-y-2.5 text-xs leading-relaxed text-slate-400">
          <li>1. Open <span className="text-slate-200">Vela</span> on your MacBook.</li>
          <li>2. Go to <span className="text-slate-200">Menubar ✦ → Phone Companion → 5G Anywhere</span>.</li>
          <li>3. Scan your private <span className="text-slate-200">5G Cloud QR Code</span> with your phone.</li>
        </ol>
        <div className="mt-6 rounded-xl border border-emerald-400/20 bg-emerald-400/10 p-3 text-xs text-emerald-200">
          Your AES-256 decryption key stays strictly inside your phone&apos;s URL <code className="font-mono">#fragment</code> and never reaches this server.
        </div>
      </div>
    </main>
  );
}

"use client";
import { useEffect, useState } from "react";
import { Loader2, MailCheck, RotateCw } from "lucide-react";

/** Enter the one-time code sent by e-mail, with a resend cooldown. */
export function CodeEntry({
  email,
  onVerify,
  onResend,
  busy,
  error,
}: {
  email: string;
  onVerify: (code: string) => void;
  onResend: () => Promise<string | null>;
  busy: boolean;
  error: string | null;
}) {
  const [code, setCode] = useState("");
  const [cooldown, setCooldown] = useState(60);
  const [info, setInfo] = useState<string | null>(null);

  useEffect(() => {
    if (cooldown <= 0) return;
    const t = setTimeout(() => setCooldown((c) => c - 1), 1000);
    return () => clearTimeout(t);
  }, [cooldown]);

  return (
    <form
      noValidate
      className="space-y-4"
      onSubmit={(e) => {
        e.preventDefault();
        if (/^\d{6,10}$/.test(code)) onVerify(code);
      }}
    >
      <div className="flex items-start gap-3 rounded-xl border border-zinc-300 bg-white p-3 text-sm">
        <MailCheck className="mt-0.5 h-5 w-5 shrink-0 text-emerald-700" aria-hidden />
        <p>
          We sent a verification code to <strong className="break-all">{email}</strong>. Enter it below. Check your spam folder if it hasn&apos;t arrived within a minute.
        </p>
      </div>
      <div>
        <label htmlFor="otp" className="label">Verification code</label>
        <input
          id="otp"
          inputMode="numeric"
          autoComplete="one-time-code"
          maxLength={10}
          className="input text-center font-mono text-2xl tracking-[0.5em]"
          value={code}
          onChange={(e) => setCode(e.target.value.replace(/\D/g, ""))}
          aria-invalid={!!error}
          aria-describedby={error ? "otp-err" : undefined}
          autoFocus
        />
        {error && <p id="otp-err" className="field-error !text-red-700" role="alert">{error}</p>}
        {info && <p className="help !text-zinc-700" role="status">{info}</p>}
      </div>
      <button className="btn btn-primary btn-lg w-full" disabled={busy || !/^\d{6,10}$/.test(code)}>
        {busy && <Loader2 className="h-5 w-5 animate-spin" aria-hidden />} Verify code
      </button>
      <button
        type="button"
        className="btn btn-ghost w-full"
        disabled={cooldown > 0 || busy}
        onClick={async () => {
          setInfo(null);
          const err = await onResend();
          setInfo(err ?? "A new code is on its way.");
          setCooldown(60);
        }}
      >
        <RotateCw className="h-4 w-4" aria-hidden /> {cooldown > 0 ? `Resend code in ${cooldown}s` : "Resend code"}
      </button>
    </form>
  );
}

"use client";
import { Suspense, useState } from "react";
import Link from "next/link";
import { useSearchParams } from "next/navigation";
import { CheckCircle2, ChevronLeft, Eye, EyeOff, Hourglass, Loader2 } from "lucide-react";
import { z } from "zod";
import { createClient } from "@/lib/supabase/client";
import { AuthFrame } from "@/components/auth/AuthFrame";
import { CodeEntry } from "@/components/auth/CodeEntry";

const Schema = z
  .object({
    full_name: z.string().trim().min(2, "Enter your full name").max(120),
    email: z.string().trim().toLowerCase().email("Enter a valid e-mail address"),
    phone: z.string().trim().max(32).optional(),
    job_title: z.string().trim().max(80).optional(),
    note: z.string().trim().max(500).optional(),
    password: z
      .string()
      .min(10, "Use at least 10 characters")
      .refine((p) => /[A-Z]/.test(p) && /[a-z]/.test(p) && /\d/.test(p), "Mix upper- and lower-case letters and a number"),
    confirm: z.string(),
  })
  .refine((v) => v.password === v.confirm, { path: ["confirm"], message: "Passwords do not match" });

function RegisterInner() {
  const params = useSearchParams();
  const initialEmail = params.get("email") ?? "";
  const [step, setStep] = useState<"form" | "code" | "done">(params.get("step") === "verify" && initialEmail ? "code" : "form");
  const [f, setF] = useState({ full_name: "", email: initialEmail, phone: "", job_title: "", note: "", password: "", confirm: "" });
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [formError, setFormError] = useState<string | null>(null);
  const [codeError, setCodeError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [show, setShow] = useState(false);
  const set = (k: keyof typeof f) => (e: React.ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) => setF((s) => ({ ...s, [k]: e.target.value }));

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setFormError(null);
    const parsed = Schema.safeParse(f);
    if (!parsed.success) {
      const fe = parsed.error.flatten().fieldErrors;
      setErrors(Object.fromEntries(Object.entries(fe).map(([k, v]) => [k, v?.[0] ?? ""])));
      return;
    }
    setErrors({});
    setBusy(true);
    const site = process.env.NEXT_PUBLIC_SITE_URL || window.location.origin;
    const { data, error } = await createClient().auth.signUp({
      email: parsed.data.email,
      password: parsed.data.password,
      options: {
        emailRedirectTo: `${site}/register?step=verify&email=${encodeURIComponent(parsed.data.email)}`,
        data: { full_name: parsed.data.full_name, phone: parsed.data.phone || null, job_title: parsed.data.job_title || null, note: parsed.data.note || null },
      },
    });
    setBusy(false);
    if (error) {
      return setFormError(
        /signups? not allowed|disabled/i.test(error.message)
          ? "Self-registration is turned off. Ask your administrator for an invitation."
          : /rate limit/i.test(error.message)
            ? "Too many attempts. Please wait a few minutes and try again."
            : error.message
      );
    }
    // Supabase hides whether an address exists: an empty identities list means it's already registered.
    if (data.user && (data.user.identities?.length ?? 0) === 0) {
      return setFormError("This e-mail is already registered. Sign in, or use “Forgot password?” on the sign-in page.");
    }
    setF((s) => ({ ...s, email: parsed.data.email }));
    setStep("code");
  }

  async function verify(code: string) {
    setBusy(true);
    setCodeError(null);
    const supabase = createClient();
    const { error } = await supabase.auth.verifyOtp({ email: f.email.trim().toLowerCase(), token: code, type: "signup" });
    if (error) {
      setBusy(false);
      return setCodeError(/expired|invalid/i.test(error.message) ? "That code is invalid or has expired. Request a new one." : error.message);
    }
    // Verified. The account now waits for an administrator, so don't keep a session around.
    await supabase.auth.signOut();
    setBusy(false);
    setStep("done");
  }

  async function resend() {
    const { error } = await createClient().auth.resend({ type: "signup", email: f.email.trim().toLowerCase() });
    return error ? (/rate limit/i.test(error.message) ? "Please wait before requesting another code." : error.message) : null;
  }

  if (step === "done") {
    return (
      <AuthFrame title="E-mail verified" subtitle="Your registration is now waiting for an administrator.">
        <div className="space-y-4 text-center" role="status">
          <div className="flex justify-center gap-3">
            <CheckCircle2 className="h-10 w-10 text-emerald-700" aria-hidden />
            <Hourglass className="h-10 w-10 text-amber-600" aria-hidden />
          </div>
          <p className="font-semibold">Thanks{f.full_name ? `, ${f.full_name.split(" ")[0]}` : ""}! An administrator will review your request, assign your role and projects, and approve your account.</p>
          <p className="text-sm text-zinc-700">You&apos;ll get an e-mail when you&apos;re approved. Then sign in with the password you just created.</p>
          <Link href="/login" className="btn btn-primary w-full">Back to sign in</Link>
        </div>
      </AuthFrame>
    );
  }

  if (step === "code") {
    return (
      <AuthFrame title="Check your e-mail" subtitle="Step 2 of 3 — verify your e-mail address">
        {!f.email ? (
          <p className="text-center text-sm">Missing e-mail address. <Link className="font-bold text-amber-800 underline" href="/register">Start again</Link></p>
        ) : (
          <CodeEntry email={f.email} onVerify={verify} onResend={resend} busy={busy} error={codeError} />
        )}
        <button type="button" onClick={() => setStep("form")} className="mt-4 flex w-full items-center justify-center gap-1 text-sm font-bold text-amber-800 hover:underline">
          <ChevronLeft className="h-4 w-4" aria-hidden /> Use a different e-mail
        </button>
      </AuthFrame>
    );
  }

  const field = (k: keyof typeof f, label: string, props: React.InputHTMLAttributes<HTMLInputElement> = {}, required = false) => (
    <div>
      <label htmlFor={`r-${k}`} className="label">{label}{required && <span className="text-red-700"> *</span>}</label>
      <input id={`r-${k}`} className="input" value={f[k]} onChange={set(k)} aria-invalid={!!errors[k]} aria-describedby={errors[k] ? `r-${k}-err` : undefined} {...props} />
      {errors[k] && <p id={`r-${k}-err`} className="field-error !text-red-700">{errors[k]}</p>}
    </div>
  );

  return (
    <AuthFrame title="Create your account" subtitle="Step 1 of 3 — register, verify your e-mail, then an administrator approves you.">
      {formError && <p className="mb-4 rounded-xl border border-red-300 bg-red-50 p-3 text-sm font-semibold text-red-900" role="alert">{formError}</p>}
      <form onSubmit={submit} noValidate className="space-y-3">
        {field("full_name", "Full name", { autoComplete: "name" }, true)}
        {field("email", "Work e-mail", { type: "email", autoComplete: "email", inputMode: "email" }, true)}
        <div className="grid grid-cols-2 gap-3">
          {field("phone", "Mobile phone", { type: "tel", autoComplete: "tel" })}
          {field("job_title", "Trade / job title", { placeholder: "e.g. Electrician" })}
        </div>
        <div>
          <label htmlFor="r-note" className="label">Which project or crew are you joining?</label>
          <textarea id="r-note" className="input min-h-[64px]" value={f.note} onChange={set("note")} placeholder="Helps your administrator assign you" maxLength={500} />
        </div>
        <div>
          <label htmlFor="r-password" className="label">Password <span className="text-red-700">*</span></label>
          <div className="relative">
            <input id="r-password" type={show ? "text" : "password"} autoComplete="new-password" className="input pr-14" value={f.password} onChange={set("password")} aria-invalid={!!errors.password} />
            <button type="button" onClick={() => setShow((v) => !v)} className="absolute inset-y-0 right-0 flex w-12 items-center justify-center text-zinc-600" aria-label={show ? "Hide password" : "Show password"}>
              {show ? <EyeOff className="h-5 w-5" /> : <Eye className="h-5 w-5" />}
            </button>
          </div>
          {errors.password && <p className="field-error !text-red-700">{errors.password}</p>}
        </div>
        {field("confirm", "Confirm password", { type: show ? "text" : "password", autoComplete: "new-password" }, true)}
        <button className="btn btn-primary btn-lg w-full" disabled={busy}>
          {busy && <Loader2 className="h-5 w-5 animate-spin" aria-hidden />} Send verification code
        </button>
      </form>
      <p className="mt-4 text-center text-sm text-zinc-700">
        Already have an account? <Link href="/login" className="font-bold text-amber-800 hover:underline">Sign in</Link>
        {" · "}
        <Link href={`/register?step=verify&email=${encodeURIComponent(f.email)}`} onClick={() => f.email && setStep("code")} className="font-bold text-amber-800 hover:underline">I have a code</Link>
      </p>
    </AuthFrame>
  );
}

export default function RegisterPage() {
  return (
    <Suspense>
      <RegisterInner />
    </Suspense>
  );
}
